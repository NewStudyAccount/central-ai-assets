# 极光推送业务逻辑改造分析：绑定/解绑白名单化 + 推送受众模型扩展

> 文档用途：本次改造的**分析稿**——梳理"绑定/解绑进白名单（允许无 token、不绑用户）"与"推送受众增加按设备/广播"两条需求对现有推送域的影响、方案取舍与风险，供评审定案后再进入任务拆解（对接 `push-dev-tasks.md`）。
> 编写日期：2026-12-03
> 状态：**已完成使命（分析稿）**——决策已全部拍板，可实施的完整设计见 **`push-refactor-design.md`（设计定稿）**；本文保留决策过程与备选方案对比（§14 为决策记录）。
> 一句话：**设备池 + 账号关联两级模型：`register`（新增，白名单）匿名入池、`bind`（**保持登录态，不进白名单**）账号关联、`unbind`/登出脱钩留池（广播照收）；推送受众从"按账号"扩为"按消息 / 按账号 / 按设备 / 全量广播"四种，其中按设备与广播是新增能力，广播（广告/全局事件）需单独做触发治理。**

---

## 1. 需求变更与目标

### 1.1 需求原文（2026-12-03）

| # | 需求 | 含义拆解 |
|---|---|---|
| R1 | 绑定接口、解绑接口需要进入白名单。因此绑定、解绑时会存在无 token、不绑定用户 | ① 免登录端点最终为两个：`register`（新增，匿名入池）、`unbind`（脱钩）入白名单；**`bind` 保持现状（登录态鉴权），不进白名单**（2026-12-03 最终定案）；② 匿名注册与账号关联分离到两个端点（register 永不写账号）；③ App 启动即注册推送 ID（不等登录），为"未登录也想触达"（广告/全局事件）铺路 |
| R2 | 推送消息逻辑可能需要变化。现有 BY_ACCOUNT / BY_MESSAGE 都推到指定用户；由于绑定时可以不指定用户，需要存在**按设备 id 推送**，或**广播推送给所有人**（广告？全局事件）。此点需专门设计 | ① 受众模型扩展：新增按设备（registrationId/设备标识）定向；② 新增全量广播的**业务触发**形态（区别于现有运营后台 `/admin/push/broadcast`）；③ 广告/全局事件是主要场景，需要治理与展示上的区分设计 |
| R3 | 解绑后还需要能收到消息，也就是那些广播的消息（2026-12-03 补充确认） | ① **解绑 = 账号脱钩，不是设备出池**——解绑/登出后设备留在池内继续收广播/广告/设备级消息；② 账号定向消息（BY_MESSAGE/BY_ACCOUNT）仍必须停止（解绑的本义）；③ 直接定案 §14 #2（解绑必须清空归属列）、#5（登出/解绑设备继续收广播），并改写 §4.5/§4.7/§10 的解绑断言 |

### 1.2 目标 / 非目标

**目标**
1. 未登录设备可完成推送注册（入池），可收广播/广告与设备级消息。
2. 登录用户的消息推送（BY_MESSAGE / BY_ACCOUNT）**不受影响**，且不因匿名化产生"串账号"泄露。
3. 推送受众四模式统一：`BY_MESSAGE` / `BY_ACCOUNT` / `BY_DEVICE` / `BROADCAST`，共用一套发送编排（切片、限速、重试、任务、记录、幂等、补偿）。
4. 广播（广告/全局事件）有明确的触发治理（谁可以发、多久发一次、如何确认）。
5. **解绑/登出 = 账号脱钩而非设备出池**：解绑后账号消息停止、广播/广告照常可达（R3）。

**非目标（本期不做）**
- 不引入极光 alias/tag 体系（受众仍以中枢设备表为准，见 §5.9）。
- 不做送达/点击回执（沿用现有口径）。
- 不做广告投放系统本身（频控/计费/排期等广告平台能力，仅留接口位）。
- 不改变消息中心（`HUB_MSG_*`）任何表结构。

---

## 2. 现状快照（代码级锚点）

| 环节 | 现状行为 | 代码/文档锚点 |
|---|---|---|
| 绑定 | `POST /api/push/device/bind` **要求登录态**；`LoginUserContext` 无账号即抛 `NOT_LOGGED_IN`(23163)；`ACCOUNT_ID/USER_ID/ORG_ID/APP_CODE/TOKEN_HASH` 全部服务端计算，客户端传值忽略；按 `REGISTRATION_ID` upsert（同账号刷新 / 换账号覆盖 / 失效复活） | `PushBindManager.bind`、`PushDeviceController`；`push-api-spec.md` A1 |
| 解绑 | `POST /api/push/device/unbind` 按 rid 置 `STATUS=0`；缺 rid 只记录不置 0；登出经 `LOGOUT` 事件按 rid 解绑；机构禁用经 `ORG_KICKED` 按 `ORG_ID` 批量解绑 | `PushBindManager.unbind`、`SessionInvalidListener`、`LoginManager.logout`；A2/A3、D2 |
| 网关 | 前台鉴权 `easy-gateway-auth`（`pmph_token` + check-token）；`pmph.gateway.auth.white-list` 命中即**跳过鉴权且不注入 userinfo**；后台过滤器另支持 `optional-auth-paths`（可选鉴权：无 token 放行、有 token 仍校验并注入身份） | `central-gateway/src/main/resources/application.yml`、`AdminCheckTokenAuthGlobalFilter` |
| 受众 | 两种 `pushMode`：`BY_MESSAGE`（messageId 回查收件人表，`USER_ID` 即 account_id）与 `BY_ACCOUNT`（事件自带 accountIds）；均"账号 → 设备表 `ACCOUNT_ID IN(...) AND STATUS=1`" | `MessageDeliveredEvent`、`PushSendManager.processDelivered/devicesByAccounts` |
| 广播 | 仅**运营后台**入口 `/admin/push/broadcast`；游标分批（1000/批）扫设备表、断点续发；不用极光 `audience: all` | `PushSendManager.broadcast`；`app-push-design.md` §3 |
| 设备表 | `HUB_PUSH_TD_DEVICE`：`ACCOUNT_ID` **DDL 已可空**；唯一键 `REGISTRATION_ID`；索引 ACCOUNT/TOKEN/ORG/ACTIVE 四组 | `script/sql/push-ddl.sql` |
| App 端 | 7 个绑定时机全部"登录后"；登出先 unbind 再 logout；收到推送按本地用户过滤（C4） | `push-app-change-note.md`、`push-app-worklist.md` |
| 契约状态 | `push-api-spec.md` 为**契约冻结稿**，A1~A3/B/C/D 已按该稿实现 | `push-api-spec.md` |

**关键结论**：数据层（`ACCOUNT_ID` 可空）天然支持"匿名设备"，本次改造集中在 **鉴权语义、绑定行为矩阵、受众解析、广播治理** 四块；DDL 只需微调注释与清理口径，不改结构。

---

## 3. 影响面总览

| 维度 | 影响 | 等级 |
|---|---|---|
| 网关 / 配置 | `white-list` 增**两条**路径（`register`/`unbind`）；`bind` 保持登录鉴权——**无需网关改造、无需 hub 自校验**；`push-config-guide.md` 现写死"不得加白名单"需部分反转（仅放行 register/unbind） | 中 |
| 绑定域（hub） | `PushBindManager` 去掉强制登录；新增匿名 upsert 规则与"归属防泄露"不变量 | **高** |
| 推送域（hub） | 受众解析扩四模式；`MessageDeliveredEvent` 扩字段；admin/internal 接口扩受众 | **高** |
| 广播治理 | 业务触发广播的入口、权限/来源白名单、频控、审计 | **高**（风控） |
| 解绑链路 | **语义改版（R3）**：A2/LOGOUT/ORG_KICKED 从"置 `STATUS=0`（出池）"改为"清空归属列（脱钩）+ 留池"；契约/测试断言随之改写 | **高** |
| App 端 | 新增"启动即匿名注册"时机；C4 过滤规则区分"账号消息 / 广播消息"；登出后广播仍来的预期与文案 | 中 |
| 外围（教育/商城） | BY_MESSAGE/BY_ACCOUNT **不改**；新增 BY_DEVICE/BROADCAST 可选用法 | 低 |
| 测试 | 新增匿名绑定、伪造归属、BY_DEVICE、广播治理、解绑/登出后广播可达等用例；解绑断言从 `STATUS=0` 改为"归属清空 + 留池" | 中 |
| 文档 | 12 份文档中 9 份需修订（§11） | 中 |

---

## 4. 改造点一：绑定/解绑进白名单

### 4.1 语义模型：设备池 + 账号关联（两级）

现状把两件事揉在一行里："设备在不在推送名单"（STATUS）与"设备属于谁"（ACCOUNT_ID）。匿名绑定把它们拆成两级：

```
设备池（HUB_PUSH_TD_DEVICE，一行 = 一台设备的一个 App 安装）
  ├─ STATUS=1：在池 —— 可收「设备级」推送（广播/广告、BY_DEVICE）
  │     · 入池：bind（匿名或带 token）
  │     · 出池：仅由清理机制（归档/长期不活跃）触发——解绑/登出【不】出池（R3）
  └─ ACCOUNT_ID 非空：账号关联 —— 可收「账号级」推送（BY_MESSAGE / BY_ACCOUNT）
        · 关联：带 token 的 bind（认领/覆盖）
        · 脱钩：解绑 / LOGOUT / ORG_KICKED（清空归属列，设备留池继续收广播）
```

| 推送形态 | 命中条件 | 匿名/脱钩设备是否可收 |
|---|---|---|
| BY_MESSAGE / BY_ACCOUNT（消息/账号定向） | `STATUS=1 AND ACCOUNT_ID IN (...)` | ❌ 不收（无归属） |
| BY_DEVICE（设备定向） | `STATUS=1 AND REGISTRATION_ID IN (...)` | ✅ |
| BROADCAST（广告/全局事件） | `STATUS=1` 全量（含匿名与脱钩设备） | ✅ |

**核心不变量（红线）**：
> `STATUS=1 AND ACCOUNT_ID=x` ⇔ "账号 x 当前登录在该设备"。
> 任何绑定规则都不得破坏这个不变量，否则就是"登出后仍收旧账号消息"的隐私泄露（§4.7 给出守恒规则）。

### 4.2 核心红线：用户归属只能来自可信身份

白名单化后最大的风险是**伪造归属**：如果无 token 的 bind 接受请求体里的 `accountId`，任何人都能把自有设备注册到他人账号下 → **窃取该用户的所有定向推送内容**（消息标题/正文都会推到攻击者设备）。这是绝对禁区。

因此规则收紧为：
1. **`ACCOUNT_ID/USER_ID/ORG_ID/APP_CODE/TOKEN_HASH` 永远服务端计算**（现口径不变，文档继续显式声明）。
2. **匿名入池一律走 `register`**：它永不接受、也永不写入任何账号字段（C 定案把这条红线收敛到单个端点，最易审计）。
3. 账号关联只发生在 `bind` 里，走**全站统一登录鉴权**（网关校验 `pmph_token` 并注入 userinfo，hub 从 `LoginUserContext` 取身份——与现状完全一致）。

### 4.3 鉴权落地方案（三案对比）

白名单（`pmph.gateway.auth.white-list`）命中后网关**完全跳过鉴权、不注入 userinfo**——即使客户端带了有效 token，`LoginUserContext` 也是空的。所以"白名单 + 带 token 时仍能可信关联账号"需要额外机制：

| 方案 | 做法 | 优点 | 缺点 |
|---|---|---|---|
| A. 网关"可选鉴权" | 路径配置为 optional-auth：无 token → 放行且不注入身份；**有 token → 照常走 check-token 并注入 userinfo**。后台 `AdminCheckTokenAuthGlobalFilter.optional-auth-paths` 已是同款语义（自研实现） | 对 hub 透明，`LoginUserContext` 语义不变；一次校验、无额外跳数 | 依赖前台鉴权 SDK 是否支持 optional-auth（其配置面只有 `white-list`/`ignore-prefixes`，**未见该能力**），不支持则需在网关自写过滤器 |
| B. hub 侧自校验票据 | 网关整路径白名单；hub 若见 `pmph_token` 请求头，主动调 user 的 `POST /api/auth/check-token?token=`（Feign）换取身份 | 不依赖网关 SDK，今天就能做 | bind 多一跳校验（可按 tokenHash 做短 TTL 缓存）；鉴权逻辑散到业务代码 |
| **C. 拆两个接口（✅ 已定案）** | `POST /api/push/device/register`（白名单，**只做匿名入池，永不写账号**）+ `POST /api/push/device/bind`（**保持登录态**，专做账号关联）+ `unbind`（白名单，脱钩） | 语义最单一、攻击面最小：匿名与账号关联分属两个端点，`bind` 鉴权与现状一字不改；register 永不接触账号字段，红线最易审计 | 契约改动最大（A1 拆分）；App 要按"登录与否"调用不同端点 |

**定案（2026-12-03，§14 #1，两次收敛后的最终形态）：C 拆两个接口，且 `bind` 保持现状（登录态鉴权）不进白名单。** 白名单只放"永远匿名"的两个端点：

```
白名单（免登录）：POST /api/push/device/register   匿名入池，永不写账号
                 POST /api/push/device/unbind     脱钩留池
登录态（现状）  ：POST /api/push/device/bind       账号关联（LoginUserContext 取身份）
```

- **A/B 两案的"可选鉴权/自校验"机制整个不需要了**：`bind` 走全站统一登录鉴权，身份仍由网关注入的 `LoginUserContext` 提供——与 v1 实现一字不改，现有 upsert 逻辑（同账号刷新/异账号覆盖/失效复活）对匿名行的"认领"天然成立（`accountId.equals(null)` → 按换归属处理）。
- 这是三案组合中**实现成本最低、红线最易审计**的形态：register 永不接触账号字段（匿名只进匿名端点），bind 的身份永远来自可信登录态，"伪造归属"无从下手。
- 背景调查（2026-12-03）：前台鉴权 SDK `easy-gateway-auth-spring-boot-starter` 未见 optional-auth 能力——放弃 A、不引入 B 自校验的直接动因。
- **§4.2 的红线不变。**

### 4.4 bind / register 行为矩阵（改造后，C 定案）

两个端点"看身份、定动作"——`register` 永远匿名，`bind` 只在校验通过的票据下工作：

| 行状态 | `bind`（登录态，身份取自 `LoginUserContext`） | `register`（匿名） |
|---|---|---|
| rid 不存在 | 新增：STATUS=1、写入账号/机构/tokenHash，记 BIND_TIME | 新增**匿名行**：STATUS=1、账号列空，记 BIND_TIME |
| STATUS=1，且同账号 | 刷新 tokenHash/活跃时间/APP_VERSION/ORG_*，置 1（现状） | 只刷新 LAST_ACTIVE_TIME / APP_VERSION，**不动账号列**（防冷启动竞态误清在线用户的归属） |
| STATUS=1，且不同账号 | **覆盖归属**（换账号登录，现状） | 同上：只刷新活跃/版本，不动账号 |
| STATUS=1，匿名/脱钩行 | 写入当前账号（匿名 → 认领） | 刷新活跃/版本 |
| STATUS=0（历史遗留/管理强停） | **复活 + 归属=当前账号** | **复活 + 清空账号列**（转纯匿名，防旧账号残留）——守恒关键 |
| 无登录态 | 网关拦截（401），请求到不了 hub（现状行为） | 不适用（register 不看票据） |

> 注（R3）：改造后**解绑/登出不再产生 `STATUS=0`**（只脱钩、留池），`STATUS=0` 行仅来自存量数据与未来的管理强停，矩阵末行是它们的恢复路径。

守恒论证：泄露场景 = "STATUS=1 且挂着旧账号的行被收归到已登出设备"。R3 之后解绑/登出**当场清空归属列**，正常路径不存在残留；矩阵里唯一能把 `STATUS=0` 变 `1` 的 `register` 路径**同时清空归属**（兜历史遗留）；`bind` 的复活归属=**当前验证过的账号**；STATUS=1 行的 `register` 调用不碰归属（防冷启动竞态误清）。唯一残留归属场景仍是"旧 App 登出不传 rid → LOGOUT 无法定位设备"的存量情况，与现状一致，由 C4 过滤兜底（见 `push-app-change-note.md` C3/C4）。

> ~~微决策（§14 #2）：解绑时账号列"清空"还是"保留作诊断"~~ **已定案（R3，2026-12-03）：解绑即清空归属列。** 理由：① R3 要求解绑后设备留池继续收广播，而账号定向的命中条件是 `STATUS=1 AND ACCOUNT_ID IN(...)`——若保留账号列，解绑后账号消息**仍会命中**，与解绑语义矛盾；② 防泄露更直接。"曾属于谁"的排障信息由解绑日志/审计承载，不再靠行内残留。

### 4.5 unbind 行为（改造后，R3 语义）

| 项 | 现状 | 改造后 |
|---|---|---|
| 鉴权 | 登录态 | 白名单（可匿名调用） |
| 行为 | 按 rid 置 `STATUS=0`（出池，什么都收不到） | **按 rid 脱钩**：清空 `ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH` + 记 `UNBIND_TIME`，**`STATUS` 保持 1**——解绑后设备留池，**广播/广告/设备级消息照收**，账号定向消息停止（R3）。仍是精确操作：rid 缺失只记录、绝不批量脱钩 |
| 对匿名行调用 | — | no-op（本就无归属；只刷新日志），不会因此出池 |
| 用户想彻底停推 | 解绑即可 | **系统通知权限关闭**（客户端侧）即可；服务端不提供"出池"接口（非目标） |
| 风险 | 误调仅影响自己设备 | **任何人凭 rid 可解绑任意设备**（使其收不到账号定向消息；广播不受影响，比出池语义伤害小）。rid 视为"能力凭证"处理，见 §4.6 防护 |
| 与 LOGOUT 关系 | LOGOUT 事件按 rid 解绑（置 0） | LOGOUT 事件按 rid **脱钩**（同上口径）；是"服务端可信来源"的脱钩（带 accountId 供审计） |

### 4.6 安全分析与防护（白名单化新增风险）

| 风险 | 评级 | 描述 | 防护 |
|---|---|---|---|
| 伪造归属 | **高** | 无 token 时若信任 body accountId → 窃取他人推送 | §4.2 红线：匿名只建匿名行；身份永远服务端计算 |
| 恶意解绑 | 中 | 知道（或截获）rid 即可反复解绑他人设备（脱钩后收不到账号定向消息；广播不受影响，R3 语义下伤害收窄） | ① rid 高熵不可枚举、日志脱敏（已有 mask）；② **限流**：按 IP + rid 维度（如 10 次/分钟），超限报 23571（新码）；③ 解绑量突增告警；④ 重新登录 bind 即可恢复关联，伤害可恢复 |
| 抢绑骚扰 | 中 | 攻击者带**自己的** token 绑**他人的** rid → 给受害者设备推自己账号的定向消息（钓鱼/骚扰） | 现状已存在（rid 本就是客户端传的），白名单不放大；缓解：bind 时校验 `deviceId` 与存量行一致（弱信号，仅告警不拦截）、限流、审计。彻底根治需 SDK 侧 rid 所有权证明，**本期不做** |
| 广播滥用 | **高** | 业务触发广播被滥用/误触发 → 全量打扰不可撤回 | §5.6 治理：来源白名单、频次限额、二次确认、审计 |
| 推送量/费用暴涨 | 中 | 匿名入池后广播覆盖"全量安装"，极光推送量（配额/费用）显著上升 | 广播前 preview 展示预估设备数；容量评估（§13） |
| 信息泄露（响应侧） | 低 | 匿名 bind 响应不得回显账号归属等信息 | 响应 `data=null` 维持 |

### 4.7 解绑链路三入口的语义变化（统一为"脱钩留池"）

| 入口 | 触发 | 改造后语义 |
|---|---|---|
| A2 `/api/push/device/unbind` | App 主动（登出前/关闭推送/卸载前） | 按 rid **脱钩**（清空归属列 + 记 `UNBIND_TIME`），`STATUS` 保持 1（留池收广播）；可匿名调 |
| LOGOUT 事件 | 登出接口投递 | 按 rid **脱钩**（同上）；服务端确知"该账号已从此设备登出"，是最权威的脱钩时机，**必须清空归属**（防旧账号消息） |
| ORG_KICKED 事件 | 机构禁用 | 按 `ORG_ID AND STATUS=1` 批量**脱钩**（清空归属列；匿名行无 ORG_ID 不受影响）；设备留池 |

App 端顺序约定（先 unbind 再 logout）**降级为推荐**（白名单后 unbind 不再依赖登录态，随时可调；但登出带 rid 的 LOGOUT 事件仍是服务端兜底，老版本维持原顺序）；LOGOUT 缺 rid **只记录、绝不批量脱钩**（不按 tokenHash/accountId 批量清归属）的红线**不变**。

### 4.8 数据模型与清理口径

- **DDL 结构不变**：`ACCOUNT_ID` 等身份列本就可空（`script/sql/push-ddl.sql`），只需更新列注释（"匿名设备为空"）。
- 可选：加冗余列 `BIND_TYPE NUMBER(1)`（0=匿名 / 1=用户）便于查询统计；也可用 `ACCOUNT_ID IS NULL` 派生，**推荐先派生、不加列**（少一处状态同步）。
- 索引不变。`IDX_PUSH_DEVICE_ACCOUNT` 天然不命中匿名行；广播扫 `STATUS=1` 继续走 `IDX_PUSH_DEVICE_ACTIVE`。
- **归档口径**（`PushDeviceArchiveJob`）：现口径"解绑超 365 天物删 + 绑定超 180 天从未推通进疑似清单"。R3 后解绑不再置 `STATUS=0`，物删判据相应改为"**脱钩（`ACCOUNT_ID IS NULL`）且 `UNBIND_TIME`/`LAST_ACTIVE_TIME` 超 365 天**"（存量 `STATUS=0` 行维持原判据一并清理）；疑似清单逻辑不变（`LAST_PUSH_SUCCESS_TIME` 为空的判据对匿名/脱钩设备同样成立）。可选增强：匿名/脱钩且长期不活跃（如 180 天）转 `STATUS=0` 出池，保持广播池干净——列为待决策（§14 #8）。
- **规模预期**：设备表从"登录用户设备"扩为"全量安装设备"，行数可能翻数倍；对定向推送无影响（按账号反查），对广播扫描/归档有线性影响（沿用游标，可接受）。

---

## 5. 改造点二：推送受众模型（专门设计）

### 5.1 四种受众模式

把"发给谁"从散落的分支收敛为**受众解析器（Audience Resolver）**一个概念，`pushMode` 扩为四值：

| pushMode | 目标解析 | 典型场景 | 触发入口 | 匿名设备 |
|---|---|---|---|---|
| `BY_MESSAGE`（现状） | messageId → 收件人表（`USER_ID` 即 account_id）→ 设备（`ACCOUNT_ID IN + STATUS=1`） | 消息中心主路（站内信+推送） | MQ `central.message.delivered`（afterCommit） | ❌ |
| `BY_ACCOUNT`（现状） | 事件自带 accountIds → 设备 | 外围直投（教育/商城）、admin/internal 定向 | 同上 / `/admin/push/send` / `/internal/push/send-by-accounts` | ❌ |
| `BY_DEVICE`（**新增**） | 事件自带 registrationIds **或** deviceIds（两条同级维度，服务端换算）→ 设备（`STATUS=1`） | 设备级定向：补推、灰度测试、设备激活提醒、单设备排障 | MQ（新模式）/ `/admin/push/send`（扩参）/ `/internal/push/send-by-devices`（新增） | ✅ |
| `BROADCAST`（**新增形态**） | 全量 `STATUS=1`（含匿名），游标分批 | **广告、全局事件**（升级公告、活动、运维通知） | 业务 MQ（新模式）/ `/internal/push/broadcast`（新增）/ `/admin/push/broadcast`（现状，运营） | ✅ |

> 设计原则：**受众只决定"取目标"一步**，之后的切片（1000/批）、限速、重试、任务/记录、幂等、补偿全部四模式共用（`PushSendManager.executeFullSend` 内核不动）。

### 5.2 事件契约扩展（D1 `central.message.delivered`）

在 `MessageDeliveredEvent` 上扩展（向后兼容：老字段不动，新字段可选）：

| 字段 | 说明 | 适用 |
|---|---|---|
| `pushMode` | 增加枚举值 `BY_DEVICE` / `BROADCAST` | — |
| `registrationIds` | 目标设备 rid 列表（建议 ≤1000/批；超出拆事件） | BY_DEVICE |
| `deviceIds` | 客户端设备标识列表（服务端换算为 rid 后同上） | BY_DEVICE（与 `registrationIds` 二选一必填，两条同级维度） |
| （无目标字段） | BROADCAST 不带目标 = 全量有效设备 | BROADCAST |
| `audienceFilter`（可选） | 广播圈选过滤：`platform` / `appVersion`（灰度）/ `minAppVersion` | BROADCAST/BY_DEVICE |

推断规则更新：`pushMode` 空时——`registrationIds` 非空→BY_DEVICE；`accountIds` 非空→BY_ACCOUNT；`messageId` 非空→BY_MESSAGE；否则→BROADCAST（**要求生产端显式传 `pushMode`，推断只作兼容**）。

### 5.3 编排层改造点（`PushSendManager`）

```
processDelivered(event)
  └─ switch (pushMode)
       BY_MESSAGE  → devicesByMessageRecipients(messageId)     [不动]
       BY_ACCOUNT  → devicesByAccounts(accountIds)             [不动]
       BY_DEVICE   → devicesByIds(registrationIds, deviceIds)  [新增]
       BROADCAST   → broadcastFromEvent(event)                 [新增：复用 broadcast 游标内核]
```

- `devicesByIds`：按 `REGISTRATION_ID IN (...) AND STATUS=1` 过滤（**默认校验在池**，口径与其他模式一致、且天然挡住已解绑设备；不在池的 rid 记日志剔除）。若出现"未入池也要推"的真实场景，再加 `strict=false` 旁路（§14 #4）。
- `broadcastFromEvent`：把现 `broadcast()` 的游标循环抽为可复用方法（"事件触发"与"后台触发"共用，差异仅在任务来源/操作人/消息留痕），**不写第二套发送循环**。
- 任务/记录：`TASK_TYPE` 维持 `EVENT`/`BROADCAST` 两值——BY_DEVICE 记 `EVENT`，BROADCAST 记 `BROADCAST`；`PAYLOAD` 快照四模式通用（补偿重投 `PushTaskCompensateJob` 不改）。
- 幂等：三层（eventId / sourceSystem+messageId+accountId / taskId+batchNo）中"发送级"幂等键对 BY_DEVICE/BROADCAST 改为 `taskId+batchNo`（sendno 复用机制已在），事件级 eventId 不变。

### 5.4 BY_DEVICE 细节

- **受众语义**：按设备推 = "这台设备应该看到"（与登录谁无关），如：灰度包测试、设备激活/注册成功回执、定向补推、排障验证。**不承载用户隐私消息**（用户消息必须走账号模式）——这是使用纪律，写入对外文档。
- **rid vs deviceId（2026-12-03 更新）**：**两条同级目标维度，均完整支持，不做首选**——`registrationIds`（推送通道原生、免换算）与 `deviceIds`（客户端设备标识，`DEVICE_ID IN` → rid 换算，同 `deviceId` 多 rid 全命中）二选一必填，外围后续确认常用哪条；同时传按 `registrationIds`。
- **上限**：单事件 ≤1000 个目标（一批），超出由调用方拆分或走 BROADCAST/账号模式；admin/internal 入口沿用统一的 1000 切片。
- **B3 扩参**：`/admin/push/send` 增加可选 `registrationIds`（与 `accountIds` 二选一必填），复用同一接口避免接口爆炸；internal 新增 `/internal/push/send-by-devices`（Feign 模型同步增加）。

### 5.5 BROADCAST（广告/全局事件）设计

**两种触发形态，一套执行内核：**

| 形态 | 入口 | 留痕 | 确认机制 |
|---|---|---|---|
| 运营广播（现状） | `POST /admin/push/broadcast`（B2） | 内部建消息记录（无收件人）+ TASK(BROADCAST) + RECORD | 权限 `push:broadcast` + 前端二次确认（展示 preview 预估数） |
| **业务广播（新增）** | MQ `pushMode=BROADCAST`（广告/全局事件系统投递）/ `/internal/push/broadcast` | 同上（消息记录 `sourceSystem` = 来源系统） | 来源白名单 + 频次限额 + 审计（见 §5.6） |

**行为语义（两形态一致）**：
- 纯推送：不展开收件人、不写 `HUB_MSG_TR_MESSAGE_USER`（沿用现有"写扩散"结论，`app-push-design.md` §3.3）。
- 游标分批 1000/批 + `CURSOR_ID` 断点续发（`PushSendManager.broadcast` 内核不动）；目标 = `STATUS=1` 全量（**含匿名与脱钩设备——R3：解绑/登出后仍在此列，广播照达**；这正是本次改造让"未登录、已登出也能收到广告/全局事件"成立的部分）。
- 不用极光 `audience: all`（维持 §3.2 结论：受众以设备表为准，数量可对账、可续发、可排除已解绑）。
- `audienceFilter`（可选）：按 `platform` / `appVersion` 圈选（灰度发布、单端公告）。

### 5.6 广播治理与风控（广告/全局事件必须配套）

| 机制 | 设计 |
|---|---|
| 来源准入 | `BROADCAST` 事件只接受**配置白名单**的 `sourceSystem`（如 `HUB`/`ADS`/`MALL`/`EDU`），配置在 Nacos（如 `central.push.broadcast.allowed-sources`）；MQ 消费端校验，越权报新错误码 23572 |
| 频次限额 | 按来源限频（如每来源每小时 ≤N 次、每日 ≤M 次，N/M 配置化）；超限进死信 + 告警，**不静默丢弃** |
| 运营广播 | 维持权限点独立（`push:broadcast`）+ 二次确认 + preview 展示预估设备数 |
| 审计 | 每次广播记操作人/来源/eventId/预估与实际设备数（TASK/RECORD 已承载，补来源字段到 PAYLOAD 快照） |
| 内容 | 广告/全局事件内容审核不在本域（如需，接入现有内容安全检测，与消息中心口径一致） |
| 可撤回 | 不支持（推送不可撤回），靠 preview + 确认把风险前置；定时广播（若未来需要）先入 PENDING 再触发 |

### 5.7 客户端展示与 C4 过滤（必须同步改约定）

匿名设备 + 广播使"收到的推送不再总是发给当前用户的"，`push-app-change-note.md` C4 的过滤规则需要升级为**按消息类别区分**：

| 消息类别 | 判别（extras） | 客户端行为 |
|---|---|---|
| 账号消息（BY_MESSAGE/BY_ACCOUNT） | extras 带 `messageId`/账号语义（如 `uid`/`accountId`） | **按本地登录用户过滤**（现 C4 不变）：uid 与本地不符 → 丢弃并上报 `push_discard_mismatch` |
| 设备/广播消息（BY_DEVICE/BROADCAST） | extras 标记 `audience=device|broadcast`（新增） | **不过滤直接展示**（登录与否都展示）；建议走独立通知渠道/分类，与账号消息视觉区分 |
| 点击跳转 | `extParam`（route/bizId） | 不变 |

> 反向不变式：服务端**不会**把账号消息推到无归属设备（§4.1 命中条件），所以 C4 对账号消息只是"解绑滞后/换号残留"的兜底；对广播/设备消息则是正常展示。这一条要写进 App 端契约（`push-app-change-note.md` 修订）。
>
> **R3 的展示约定**：解绑/登出后广播/广告**持续到达且应正常展示**（设备留池），账号消息停止——App 的"登出后通知栏"预期、产品文案与自测断言都要按此改写（原口径"登出后通知栏消息不再来"作废，改为"账号消息不再来、广播仍来"）。这也是 §5.6 里"广播走独立通知渠道"建议的动因：让用户能单独关掉营销类通知而不影响账号消息。

### 5.8 幂等 / 补偿 / 任务记录（结论：基本不动）

| 环节 | 影响 |
|---|---|
| 事件消费幂等（eventId） | 不变，四模式通用 |
| 发送幂等（sendno=hash(taskId,batchNo)） | 不变 |
| 补偿重投（`PushTaskCompensateJob` 从 PAYLOAD 重建事件） | 不变（PAYLOAD 是事件快照，四模式通用；BROADCAST 事件重投走同一游标内核，`CURSOR_ID` 保证不重复推） |
| TASK/RECORD 表 | 不改结构；`TASK_TYPE` 枚举两值够用；RECORD 的 `batchNo` 唯一约束不变 |

### 5.9 极光能力映射（维持既有决策）

- 受众仍用 `audience: {registration_id: [...]}`；不引入 alias/tag（绑定关系只存中枢一处的硬约束，`app-push-design.md` §1.2）。
- 广播仍不用 `audience: all`（§5.5）。
- 平台参数维持 `platform: "all"`（单极光应用覆盖双端）；`audienceFilter` 需要单端时按 PLATFORM 查表后仍以 rid 列表推送。

---

## 6. 接口契约变更清单（对 `push-api-spec.md` 的差异）

| # | 接口 | 变更 |
|---|---|---|
| A1a（新） | `POST /api/push/device/register` | **白名单**；匿名入池/刷新：按 rid upsert 设备信息（`deviceId/platform/appVersion/LAST_ACTIVE_TIME`、复活规则见 §4.4），**永不接受也永不写入账号字段**；响应 `data=null` |
| A1b | `POST /api/push/device/bind` | 鉴权：**登录态（保持现状，不进白名单）**；语义收窄为**账号关联**：认领/覆盖/刷新归属（现有 upsert 逻辑天然覆盖匿名行认领，几乎零改动）；请求体不变（仍拒绝 accountId/appCode/tokenHash） |
| A2 | `/api/push/device/unbind` | 鉴权：登录态 → 白名单；**行为改版（R3）**：精确脱钩（清空归属列 + 记 `UNBIND_TIME`），`STATUS` 保持 1，解绑后广播照收、账号消息停止；缺 rid 仍只记录；新增限流与审计要求 |
| A3 | `/api/app/auth/logout` | 不变（LOGOUT 事件消费端改为"脱钩留池"，属 D2 消费端行为） |
| B2/B1 | broadcast/preview | 不变；preview 的 total 口径变为"含匿名设备"（文档标注） |
| B3 | `/admin/push/send` | `accountIds` 改为"与 `registrationIds` 二选一必填"；内部按受众分流 |
| C1 | `/internal/push/send-by-accounts` | 不变 |
| C2（新） | `/internal/push/send-by-devices` | 按设备定向（rids / deviceIds） |
| C3（新） | `/internal/push/broadcast` | 业务触发广播（来源白名单 + 频控） |
| D1 | `central.message.delivered` | `pushMode` +2 枚举；新增 `registrationIds`/`deviceIds`/`audienceFilter` 字段 |
| D2 | `central.push.session.invalid` | 契约不变；消费端语义**改版（R3）**：LOGOUT/ORG_KICKED 由"置 `STATUS=0`"改为"清空归属列（脱钩）+ 留池" |
| 错误码 | 23571~23573（新） | `PUSH_BIND_RATE_LIMITED`（绑定/解绑限流）、`PUSH_BROADCAST_SOURCE_FORBIDDEN`（来源无广播权限）、`PUSH_BROADCAST_RATE_LIMITED`（广播频控） |

> 契约兼容性：**A1b（bind）对老 App 完全向后兼容**（登录后带 token 调 bind，行为与现状一致）；`register` 是新增端点，老 App 不调（只是登录前收不到广播，无碍）；D1 新字段可选；B3 入参放宽向后兼容。属**加法 + 语义改版（A2/R3）**，无破坏性接口变更。

---

## 7. App 端影响

| 项 | 内容 | 对应改造 |
|---|---|---|
| 新增时机⑧ | **App 启动拿到 rid 后即可匿名注册**（无需登录）：调 `register` → 设备入池，可收广播/广告 | `push-app-worklist.md` 绑定时机矩阵 +1 行 |
| 登录后 | 照旧带 token 调 `bind` 关联账号（7 时机不变） | 不变 |
| 登出 | 先 `unbind` 再 `logout`（带 rid）——白名单后顺序降级为**推荐**（unbind 不再依赖登录态），LOGOUT 带 rid 仍是服务端兜底 | `push-app-change-note.md` C2 措辞微调 |
| 登出/解绑后预期 | **账号消息停止、广播/广告照收**（R3）；产品文案、通知渠道区分、自测断言按此改写 | `push-app-change-note.md`/`push-app-worklist.md` 预期改写 |
| C4 过滤 | 升级为"账号消息过滤、广播消息直展"两套规则（§5.7），extras 需识别 `audience` 标记 | `push-app-change-note.md` C4 修订 |
| 展示策略 | 建议广播/广告走独立通知渠道（channel），与账号消息区分（可静音/可关） | 建议项 |
| 兼容性 | 旧版 App 无时机⑧：登录前收不到广播，其余不变；**不阻塞发版** | — |

---

## 8. 外围（教育 / 商城）影响

- `BY_MESSAGE`（路径 A）与 `BY_ACCOUNT`（路径 B）**契约不变**，`edu-message-integration.md` / `mall-message-integration.md` 无需改动业务对接。
- 新增可选能力（各加一节"设备级/广播推送用法"即可）：需要"设备级触达"（如商城设备激活回执）用 `BY_DEVICE`；需要"全量公告"用 `BROADCAST`（须在来源白名单内）。
- 明确使用纪律：**用户隐私内容禁止走 BY_DEVICE/BROADCAST**（会推到不属于该用户的设备）。

---

## 9. 兼容性与迁移

| 对象 | 影响 | 处理 |
|---|---|---|
| 存量设备行 | 全部是有账号的 STATUS=1/0 行 | 无需数据迁移；新规则从上线起生效 |
| 老版本 App | 只在登录后带 token bind；不传 rid 登出 | 行为与现状一致（收不到匿名入池前的广播，无碍） |
| 灰度策略 | 新版 App（时机⑧ + C4 两套规则）建议先行；后端先上（对老 App 无感），App 再发版 | 后端先行安全 |
| 配置迁移 | Nacos `pmph.gateway.auth.white-list` **整表覆盖**注意事项（丢失代码默认值需补齐，`application.yml` 已有警示）；新增 broadcast 来源白名单/频控配置 | 配置清单见 `push-config-guide.md` 修订 |
| 回滚 | 后端回滚 = 白名单摘除两条路径 + 代码回退；匿名行留在表里无害（无归属不收账号消息） | 风险低 |

---

## 10. 测试验证影响（对 `push-test-verification.md` 增补）

| 用例 | 断言 |
|---|---|
| 匿名绑定 | 无 token bind 成功；行 `ACCOUNT_ID IS NULL`、STATUS=1 |
| 伪造归属 | 无 token 且 body 传 accountId → **仍落匿名行**（accountId 被忽略） |
| 解绑脱钩留池（R3） | 解绑后：行 `ACCOUNT_ID IS NULL`、`UNBIND_TIME` 有值、**`STATUS` 仍 1**；账号定向推送**收不到**、**广播仍收到** |
| 登出脱钩（R3） | 登出（LOGOUT 带 rid）后同上：账号消息停、广播照收；**同账号另一台设备不受影响** |
| 匿名复活防泄露 | 存量 `STATUS=0` 行 → 无 token bind 复活 → 行为匿名（账号列空），旧账号 BY_ACCOUNT 推送**收不到** |
| 在线不误清 | 登录态下行已有归属，App 以无 token 重复 bind（模拟冷启动竞态）→ 归属不变 |
| BY_DEVICE | 指定 rid 推送命中（含匿名/脱钩设备）；不在池 rid 被剔除并记日志 |
| BROADCAST（MQ） | 白名单来源触发 → 全量 `STATUS=1`（含匿名**与脱钩设备**）收到；非白名单来源 → 死信 + 23572 |
| 广播频控 | 同来源超频 → 死信 + 告警 |
| 解绑限流 | 同 IP/rid 超频解绑 → 23571 |
| 回归 | 原 §3~§5 用例全量回归（解绑/登出/机构禁用三处断言按 R3 改写后） |

> 注意 `push-test-verification.md` 中三处断言要按 R3 改写：§3.1 用例 7/8（解绑后 `STATUS=0` → 改为"归属清空 + 留池 + 广播仍达"）、§5.2（登出解绑/机构禁用后 `STATUS=0` → 同上）、`push-local-selftest-guide.md` 第 3 节用例 8（"再发推送收不到" → 改为"账号消息收不到、广播仍收到"）。

---

## 11. 文档修订清单

| 文档 | 修订内容 |
|---|---|
| `push-api-spec.md` | §0/§1.2 鉴权列、A1/A2/B3/C 组/D1 契约、错误码（**契约升版：加法变更说明**） |
| `app-push-design.md` | §4（绑定语义：设备池+归属两级、行为矩阵）、§3/§5（受众四模式、广播两形态）、§6（解绑/脱钩）、§8.1（列注释/归档）、§13.3 安全、§14 待决策更新 |
| `push-dev-tasks.md` | 新增二期任务（§12 的 R 系列） |
| `push-config-guide.md` | **部分反转**"`/api/push/**` 不得加白名单"红线（改为"`register`/`unbind` 白名单、`bind` 及其余 `/api/push/**` 保持登录鉴权"）、Nacos 配置项（white-list 两条、broadcast 来源白名单、频控参数） |
| `push-app-change-note.md` | 时机⑧（启动匿名注册）、C4 两套过滤规则、"登出后"预期改写 |
| `push-app-worklist.md` | 绑定时机矩阵 +1、C4 任务描述更新 |
| `push-app-integration-guide.md` | §2 绑定流程加匿名注册、§4 过滤规则更新 |
| `push-test-verification.md` | §10 的增补用例、§5.2 断言改写 |
| `push-local-selftest-guide.md` | curl 用例加"无 token 匿名 bind / BY_DEVICE / 广播" |
| `edu/mall-message-integration.md` | 各加一节"设备级/广播推送用法 + 使用纪律" |
| `push-peripheral-worklist.md` | 广播入口从"仅后台"扩为"后台+业务触发"，治理要求入清单 |

> **升版状态（2026-12-03）**：对外交付文档已按定案全部完成升版——`push-api-spec.md`（契约 v2）、`push-app-change-note.md`（v1.1）、`push-app-worklist.md`（v1.1）、`push-app-integration-guide.md`（v1.1）、`mall-message-integration.md`（v0.3）、`edu-message-integration.md`（v1.1）。其余（`app-push-design.md`、`push-dev-tasks.md`、`push-config-guide.md`、`push-test-verification.md`、`push-local-selftest-guide.md`、`push-peripheral-worklist.md`）属内部设计/实施/测试文档，随 P1~P3 实施同步修订。

---

## 12. 实施拆分建议（评审通过后展开为任务）

| 阶段 | 内容 | 依赖 |
|---|---|---|
| **P1 鉴权与绑定域** | 白名单配置（`register`/`unbind` 两条路径）；新增 `register` 端点；`bind` 保持现状（仅确认匿名行认领语义，零改动）；`unbind` 脱钩语义；限流/审计；归档口径微调 | §14 #1/#2 已定，可开工 |
| **P2 受众模型** | `MessageDeliveredEvent` 扩展；`PushSendManager` 受众解析器（BY_DEVICE + broadcast 内核抽取）；B3 扩参、C2/C3 新接口 | 无（§14 #3/#4 已定），可与 P1 并行 |
| **P3 广播治理** | 来源白名单、频控、审计、23572/23573 错误码、告警 | P2 |
| **P4 App 配合与文档** | 时机⑧、C4 两套规则、文档修订、测试补充 | P1~P3 契约冻结 |

> P1 与 P2 可并行开发；P3 依赖 P2 的广播入口；对外契约（接口/MQ）在 P2 结束时统一升版冻结。

---

## 13. 风险清单

| # | 风险 | 等级 | 缓解 |
|---|---|---|---|
| 1 | ~~前台鉴权 SDK 不支持 optional-auth~~ ~~check-token 自校验可用性~~ **已消除**（bind 保持登录态，不需要任何可选鉴权/自校验机制） | — | 无需处理 |
| 2 | 伪造归属实现失误（误信 body accountId） | **高** | 红线写入代码注释 + 专项测试用例（§10） |
| 3 | 广播误触发/滥用，全量打扰不可撤回 | **高** | §5.6 治理四件套；运维广播维持二次确认 |
| 4 | 匿名入池后广播量/极光费用上涨 | 中 | preview 评估、容量测算、频控；必要时 `audienceFilter` 分端/灰度 |
| 5 | 登出/解绑后广播仍达引发用户投诉（"我退了怎么还收"） | 中 | **R3 已确认为需求预期**；缓解集中在体验侧：App 端通知渠道区分（账号消息/广播分渠道）、隐私文案说明、广播频控 |
| 6 | 恶意解绑 DoS | 中 | 限流 + 告警 + 可复活 |
| 7 | 冷启动竞态误清归属 | 低 | §4.4 矩阵"STATUS=1 匿名调用不动归属" |
| 8 | 设备表规模增长（全量安装） | 低 | 游标分页沿用；归档口径扩展 |

---

## 14. 决策记录与待决策项

| # | 问题 | 选项 | 结论 |
|---|---|---|---|
| 1 | 白名单下"带 token 时可信关联账号"的实现 | A 网关 optional-auth / B hub 自校验 check-token / C 拆 register+bind 两接口 | **已定案（2026-12-03，两次收敛）：C 拆两接口，且 `bind` 保持登录态不进白名单**——白名单只放 `register`（匿名入池）与 `unbind`（脱钩）；`bind` 鉴权/身份获取与现状一字不改（A/B 的可选鉴权机制不需要了） |
| 2 | 解绑时账号列处理 | a 保留作诊断 / b 解绑即清空 | **已定案（R3）：b 解绑即清空归属列**——留池继续收广播时，保留账号列会让账号消息仍命中，语义矛盾 |
| 3 | BROADCAST 的业务触发通道 | a 仅 MQ 事件 / b 仅 internal Feign / c 两者 | **已定案（2026-12-03）：c 两者**——MQ 异步为主（广告/全局事件系统投递），Feign 供同步预检/小规模触发 |
| 4 | BY_DEVICE 是否校验"在池" | a 校验 `STATUS=1`（默认剔除）/ b 直推极光 | **已定案（2026-12-03）：a 校验在池**（口径统一、可对账；不在池 rid 剔除并记日志） |
| 5 | 登出/解绑设备是否应继续收广播/广告 | a 是 / b 否（出池） | **已定案（R3）：a 是**——解绑=脱钩留池，广播照收 |
| 6 | 广告频控归属 | a 推送域做简单频控 / b 交给广告系统 | 待定：**a** 本期做最小频控（来源级），设备级频控留给广告系统 |
| 7 | `BIND_TYPE` 冗余列 | a 加列 / b `ACCOUNT_ID IS NULL` 派生 | 待定：**b** |
| 8 | 匿名/脱钩设备长期不活跃是否自动出池（置 `STATUS=0`） | a 不出池（只靠归档物删）/ b 超 N 天转 `STATUS=0`（广播池更干净） | 待定：倾向 **b**（如 180 天，参数配置化），影响广播量与极光费用 |

---

## 附：与其他文档的关系

| 文档 | 关系 |
|---|---|
| `app-push-design.md` | 现行整体设计；本分析是其 §3/§4/§5/§6 的**改造增量** |
| `push-api-spec.md` | 契约冻结稿；本分析 §6 是对其的差异清单，评审后升版 |
| `push-dev-tasks.md` | 一期任务清单；本分析 §12 是二期拆分草案 |
| `push-app-change-note.md` / `push-app-worklist.md` | App 端契约与清单；本分析 §7 是其增量 |
| `edu/mall-message-integration.md` | 外围接入；本分析 §8 说明其影响面（基本不变） |
