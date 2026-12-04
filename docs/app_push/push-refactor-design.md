# APP 推送改造设计（定稿）：白名单注册/脱钩 + 推送受众扩展

> 文档用途：本次推送改造的**设计定稿**——所有决策已拍板（2026-12-03），本文给出可直接实施的完整设计。决策过程与备选方案对比见 `push-refactor-analysis.md`；接口字段级契约见 `push-api-spec.md`（契约 v2）。
> 基线：`app-push-design.md`（v1 整体设计，本文只写**增量与变更**，未提及的部分一律维持 v1 不变）。
> 状态：**设计定稿**。
> 一句话：**设备池 + 账号关联两级模型——`register`（白名单）匿名入池、`bind`（登录态，保持现状）账号关联、`unbind`/登出脱钩留池（广播照收）；推送受众扩为「按消息 / 按账号 / 按设备 / 全量广播」四种，共用一套发送编排，广播（广告/全局事件）带来源治理。**

---

## 1. 改造背景与需求

### 1.1 需求（2026-12-03）

| # | 需求 | 设计响应 |
|---|---|---|
| R1 | 绑定/解绑进白名单，存在无 token、不绑定用户的场景 | 接口三分（§2.2）：`register`/`unbind` 入白名单（永远匿名/永远脱钩），`bind` 保持登录态做账号关联；App 启动即注册设备 |
| R2 | 需要按设备 id 推送、广播推送给所有人（广告？全局事件） | 受众四模式（§2.3/§4）：新增 `BY_DEVICE`（按设备）与 `BROADCAST`（全量，业务可触发），与既有 BY_MESSAGE/BY_ACCOUNT 共用编排 |
| R3 | 解绑后还需要能收到消息（广播类） | 解绑 = **脱钩留池**（§3.4）：清账号归属、设备留在池内，广播/广告照收、账号定向消息停止 |

### 1.2 目标 / 非目标

**目标**
1. 未登录设备可注册入池（收广播/广告/设备级消息）；登录用户的定向推送不受影响、不产生串账号泄露。
2. 受众四模式统一，共用切片/限速/重试/任务/记录/幂等/补偿一套编排。
3. 广播有触发治理（来源白名单、频控、审计、二次确认）。
4. 对 v1 实现的改动收敛在"新增 register 端点 + unbind 语义改版 + 受众扩展"，`bind` 与登录链路零改动。

**非目标（本期不做）**
- 不引入极光 alias/tag；不用极光 `audience: all`（受众以中枢设备表为准）。
- 不做送达/点击回执；不做广告投放平台（设备级频控/计费/排期留给广告系统）。
- 不改消息中心（`HUB_MSG_*`）任何表结构；不提供心跳接口、不提供"设备出池"接口（停推 = 关系统通知权限）。

### 1.3 与 v1 设计的差异一览

| 维度 | v1 | 本改造 |
|---|---|---|
| 设备登记 | `bind` 登录后绑定（设备=账号附属） | `register` 匿名入池（启动即注册）+ `bind` 账号关联（登录后） |
| bind 鉴权 | 登录态 | **不变**（登录态，不进白名单） |
| unbind | 登录态；置 `STATUS=0`（出池，什么都收不到） | **白名单**；脱钩留池（清归属，广播照收，账号消息停） |
| 登出/机构踢人 | 置 `STATUS=0` | 脱钩留池（同 unbind 口径） |
| 受众 | BY_MESSAGE / BY_ACCOUNT | + **BY_DEVICE** / **BROADCAST** |
| 广播 | 仅运营后台入口 | + 业务触发（MQ / Feign），带来源白名单 + 频控治理 |
| 客户端过滤 | 单套（按本地用户过滤） | 两套（账号消息过滤 / 设备广播消息直展） |
| `STATUS=0` 产生 | 由解绑/登出/机构踢人产生 | 仅存量遗留、管理强停、长期不活跃自动出池（§5.2） |
| 新错误码 | 23560~23570 | + 23571 / 23572 / 23573 |

---

## 2. 总体设计

### 2.1 两级模型：设备池 + 账号关联

```
设备池（HUB_PUSH_TD_DEVICE，一行 = 一台设备的一个 App 安装，唯一键 REGISTRATION_ID）
  ├─ STATUS=1：在池 —— 可收「设备级」推送（广播/广告、BY_DEVICE）
  │     · 入池：register（匿名）或 bind（带归属）
  │     · 出池：仅清理机制触发（长期不活跃转 0 → 归档物删）；解绑/登出【不】出池
  └─ ACCOUNT_ID 非空：账号关联 —— 可收「账号级」推送（BY_MESSAGE / BY_ACCOUNT）
        · 关联：bind（认领/覆盖/刷新）
        · 脱钩：unbind / LOGOUT / ORG_KICKED（清归属列，设备留池）
```

| 推送形态 | 命中条件 | 匿名/脱钩设备 |
|---|---|---|
| BY_MESSAGE / BY_ACCOUNT | `STATUS=1 AND ACCOUNT_ID IN (...)` | ❌ |
| BY_DEVICE | `STATUS=1 AND REGISTRATION_ID IN (...)` | ✅ |
| BROADCAST | `STATUS=1` 全量（含匿名与脱钩） | ✅ |

**核心不变量（红线）**：`STATUS=1 AND ACCOUNT_ID=x` ⇔ "账号 x 当前登录在该设备"。`register` 永不写账号列、`bind` 永远用登录态身份、脱钩当场清归属，三条共同守恒。

### 2.2 端点三分与鉴权形态

```
白名单（免登录放行）：POST /api/push/device/register   匿名入池/刷新，永不写账号字段
                     POST /api/push/device/unbind     脱钩留池，按 rid 精确清归属
登录态（保持现状）  ：POST /api/push/device/bind       账号关联（LoginUserContext 取身份）
```

- 白名单配置：Nacos `pmph.gateway.auth.white-list` 增 `/api/push/device/register`、`/api/push/device/unbind`（Ant 模式含 `/**/` 前缀各一条）；**`bind` 与其余 `/api/push/**` 一律不加白名单**。
- `bind` 鉴权与身份获取与 v1 **一字不改**（网关校验 `pmph_token`、注入 userinfo，hub 从 `LoginUserContext` 取身份）；无登录态被网关拦截（401）。
- 设计收益：匿名只进"永不接触账号"的端点，账号只在登录态下写入——"伪造归属"无从下手，且不需要任何"可选鉴权/自校验"机制。

### 2.3 受众四模式

| pushMode | 目标解析 | 场景 | 触发入口 |
|---|---|---|---|
| `BY_MESSAGE`（不变） | messageId → 收件人表（`USER_ID` 即 account_id）→ 设备 | 消息中心主路 | MQ `central.message.delivered`（afterCommit） |
| `BY_ACCOUNT`（不变） | 事件自带 accountIds → 设备 | 外围直投、admin/internal 定向 | 同上 / `/admin/push/send` / `/internal/push/send-by-accounts` |
| `BY_DEVICE`（新） | registrationIds **或** deviceIds（两条同级维度）→ 校验在池 → 设备 | 设备激活回执、灰度、补推、排障 | MQ / `/admin/push/send`（扩参）/ `/internal/push/send-by-devices` |
| `BROADCAST`（新） | 全量 `STATUS=1`（含匿名与脱钩），游标分批 | **广告、全局事件** | 业务 MQ / `/internal/push/broadcast` / `/admin/push/broadcast`（运营） |

> 受众只决定"取目标"一步；切片（1000/批）、限速、重试、任务/记录、幂等、补偿四模式共用。

### 2.4 端到端链路（改造后）

```
┌────────── 消息产生层（中枢/教育/商城/广告系统）──────────┐
│  路径 A：入消息中心 → SENT → 事件 BY_MESSAGE            │
│  路径 B：直投 MQ（BY_ACCOUNT / BY_DEVICE / BROADCAST）  │
└──────────────────────┬──────────────────────────────────┘
                       ▼
     MQ: central.message.delivered（同一触发口，pushMode 分派）
                       ▼
┌────────── 推送编排层（hub，受众解析器）──────────────────┐
│  幂等(eventId) → 取目标(四模式) → 切片 1000/批 → 限速    │
│  → 重试(3) → 落 RECORD → 更新 TASK（PAYLOAD 快照可补偿） │
└──────────────────────┬──────────────────────────────────┘
                       ▼
        JPushClient → api.jpush.cn/v3/push（audience=registration_id）
                       ▼
              APNs / 厂商通道 → 设备（C4 两套规则展示）
```

---

## 3. 绑定域详细设计

### 3.1 `register`：匿名入池（新增）

- 请求体：`registrationId`(必填≤128) / `platform`(必填) / `deviceId`(可选≤128) / `appVersion`(可选≤32)。**不接收** accountId/appCode/tokenHash（传了也忽略）。
- 行为（按 `REGISTRATION_ID` upsert，幂等）：

| 行状态 | 动作 |
|---|---|
| rid 不存在 | 新增匿名行：`STATUS=1`、账号列空、记 `BIND_TIME`/`LAST_ACTIVE_TIME` |
| `STATUS=1`（含已有归属） | 只刷新 `LAST_ACTIVE_TIME`/`APP_VERSION`/`DEVICE_ID`/`PLATFORM`，**不动账号列**（防冷启动竞态误清在线用户归属） |
| `STATUS=0`（存量遗留/管理强停） | 复活 `STATUS=1` + **清空账号列**（转纯匿名，防旧账号残留） |

- 响应 `data=null`；不回显任何归属信息。调用时机：App 启动拿到 rid 后（无需登录）、rid 变更后。

### 3.2 `bind`：账号关联（保持现状）

- 鉴权/身份：登录态，`LoginUserContext` → `accountId/userId/orgId/appCode` + `TOKEN_HASH=sha256(pmph_token)`，全部服务端计算（v1 不变）。
- 行为（v1 的 upsert 逻辑天然覆盖新场景，**代码零改动**）：

| 行状态 | 动作 |
|---|---|
| rid 不存在 | 新增：`STATUS=1`、写入账号/机构/tokenHash，记 `BIND_TIME` |
| 同账号 | 刷新 `TOKEN_HASH/LAST_ACTIVE_TIME/APP_VERSION/ORG_*`，置 1 |
| 不同账号 | **覆盖归属**（含 `ORG_*`），仍 1 行 |
| 匿名/脱钩行（账号列空） | **认领**：写入当前账号（现逻辑中 `accountChanged=true` 分支天然成立） |
| `STATUS=0` | 复活 + 归属=当前账号 |

- 调用时机：登录成功后的 7 个时机不变；**register 不能替代 bind**（App 端两条时序硬约束见 §4.7）。

### 3.3 `unbind`：脱钩留池（语义改版）

- 鉴权：**白名单**（可匿名调用）。请求体 `registrationId`（业务必填）。
- 行为：按 rid 精确**脱钩**——清空 `ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH` + 记 `UNBIND_TIME`，**`STATUS` 保持 1**。
- 效果：账号定向消息停止；**广播/广告/设备级消息照收**（R3）。对匿名/脱钩行为 no-op。
- 红线：rid 缺失**只记录、绝不批量脱钩**（不按 tokenHash/accountId 批量清归属）。
- 用户想彻底停推：关系统通知权限（客户端侧），服务端无"出池"接口。

### 3.4 会话失效链路（LOGOUT / ORG_KICKED，统一脱钩留池）

| 事件 | 定位方式 | 动作 |
|---|---|---|
| `LOGOUT`（登出，body 带 rid） | 按 `REGISTRATION_ID` | 脱钩（同 §3.3，**必须清归属**——服务端确知该账号已登出）；缺 rid 只记录 |
| `ORG_KICKED`（机构禁用/删除） | 按 `ORG_ID AND STATUS=1` | 批量脱钩（清归属列；匿名行无 `ORG_ID` 不受影响）；设备留池 |

App 端"先 unbind 再 logout"**降级为推荐顺序**（unbind 白名单化后不依赖登录态，随时可调；登出带 rid 的 LOGOUT 事件是服务端兜底；老版本维持原顺序）。

### 3.5 不变量守恒

泄露场景 = "挂着旧账号的行被已登出设备收归"。三条规则杜绝：
1. unbind/LOGOUT/ORG_KICKED **当场清空归属**（正常路径无残留）；
2. `register` 复活 `STATUS=0` 行时**清空归属**（兜存量遗留）；
3. `register` 对 `STATUS=1` 行**不动归属**（防竞态误清）。
唯一残留场景：旧 App 登出不传 rid（LOGOUT 无法定位）——存量问题，由客户端 C4 过滤兜底（v1 口径不变）。

### 3.6 限流与审计

- `register`/`unbind` 按 IP + rid 维度限流（默认 10 次/分钟，配置化），超限报 **23571**。
- 解绑/脱钩量突增告警；rid 日志脱敏（前 6 后 4，沿用 mask）；脱钩记 `UNBIND_TIME` + 审计日志（"曾属于谁"由日志承载，行内不留）。

---

## 4. 推送受众详细设计

### 4.1 受众解析器（`PushSendManager`）

```
processDelivered(event)
  └─ switch (pushMode)
       BY_MESSAGE  → devicesByMessageRecipients(messageId)      [不动]
       BY_ACCOUNT  → devicesByAccounts(accountIds)              [不动]
       BY_DEVICE   → devicesByIds(registrationIds, deviceIds)   [新增]
       BROADCAST   → broadcastFromEvent(event)                  [新增：复用游标内核]
```

- `devicesByIds`：**两条同级目标维度**（外围后续确认常用哪条，两条都必须支持）——① `registrationIds`：`REGISTRATION_ID IN (...)`；② `deviceIds`：`DEVICE_ID IN (...)` 服务端换算为 rid（同 deviceId 多 rid 全命中）。两维度结果统一按 `STATUS=1` **校验在池**，不在池的 rid 剔除并记日志。同时传两维度时按 `registrationIds` 口径（优先级 `registrationIds` > `deviceIds`）。
- `broadcastFromEvent`：与 `/admin/push/broadcast` 共用游标内核（1000/批 + `CURSOR_ID` 断点续发，不写第二套发送循环）。
- 任务/记录：`TASK_TYPE` 仍 `EVENT`/`BROADCAST` 两值（BY_DEVICE 记 EVENT）；`PAYLOAD` 存事件快照，四模式通用。

### 4.2 BY_DEVICE 细节

- 语义 = "这台设备应该看到"（与登录谁无关）；**禁止承载用户隐私内容**（用户消息必须走账号模式）——使用纪律，写入对外文档。
- **目标维度两条，同级支持**（外围接入方后续确认走哪条）：
  | 维度 | 入参 | 说明 |
  |---|---|---|
  | 一 | `registrationIds` | 极光注册 ID，推送通道原生、免换算 |
  | 二 | `deviceIds` | 客户端设备标识（Android ID / IDFV / 鸿蒙 ODID），服务端经设备表换算为 rid（同 deviceId 多 rid 全命中） |
  二选一必填；同时传按 `registrationIds`。两维度都经在池校验（`STATUS=1`）。
- 单事件目标 ≤1000（一批），超出拆事件；`audienceFilter` 可按 `platform`/`appVersion`/`minAppVersion` 圈选。
- 入口：MQ `pushMode=BY_DEVICE`；`/admin/push/send` 扩参 `registrationIds`/`deviceIds`（与 `accountIds` 三选一必填）；`/internal/push/send-by-devices`（Feign）。

### 4.3 BROADCAST（广告/全局事件）

**两种触发形态，一套执行内核**（纯推送：不入收件人表、无站内信；内部建消息记录留痕 + TASK(BROADCAST) + RECORD）：

| 形态 | 入口 | 确认机制 |
|---|---|---|
| 运营广播 | `POST /admin/push/broadcast`（v1 不变） | 权限 `push:broadcast` + 二次确认（preview 展示预估设备数） |
| 业务广播 | MQ `pushMode=BROADCAST` / `POST /internal/push/broadcast` | 来源白名单 + 频控 + 审计（§4.4） |

- 目标 = 全量 `STATUS=1`（**含匿名与脱钩设备**）；不用极光 `audience: all`。
- **治理（业务广播必备）**：
  1. `sourceSystem` 须在 Nacos 广播来源白名单 `central.push.broadcast.allowed-sources`（如 `HUB`/`ADS`/`MALL`/`EDU`），越权进死信、报 **23572**；
  2. 按来源频次限额（每小时/每日，配置化；**设计取定：来源级频控在推送域做，设备级频控留给广告系统**），超限进死信 + 告警、报 **23573**，不静默丢弃；
  3. 每次广播留痕：操作人/来源/eventId/预估与实际设备数。

### 4.4 事件契约（D1 扩展，向后兼容）

| 字段 | 说明 | 适用 |
|---|---|---|
| `pushMode` | +`BY_DEVICE`/`BROADCAST`；生产端必须显式传（空时按字段推断仅作兼容：registrationIds/deviceIds→BY_DEVICE→accountIds→BY_ACCOUNT→messageId→BY_MESSAGE→否则 BROADCAST） | 通用 |
| `registrationIds` | 目标 rid 列表（≤1000） | BY_DEVICE（维度一） |
| `deviceIds` | 客户端设备标识列表（服务端换算为 rid） | BY_DEVICE（维度二，与维度一二选一必填） |
| `audienceFilter` | `platform`/`appVersion`/`minAppVersion` | BROADCAST/BY_DEVICE（可选） |

**BY_DEVICE 示例**：

```json
{
  "eventId": "9c8b7a6d-...",
  "pushMode": "BY_DEVICE",
  "registrationIds": ["1817aadc1a84e2f0f5a", "2b3c4d5e6f7a8b9c0d1e"],
  "sourceSystem": "MALL",
  "msgType": "1",
  "bizType": "DEVICE_ACTIVATED",
  "title": "设备激活成功",
  "content": "您的设备已成功激活。",
  "sendMethod": 1,
  "actualSendTime": "2026-12-03 10:00:00",
  "extParam": { "route": "/pages/device/detail" }
}
```

> BY_DEVICE 目标维度二选一（两条同级，外围后续确认常用哪条）：示例按维度一 `registrationIds`；按维度二定向改传 `deviceIds`（如 `"deviceIds": ["a1b2c3d4e5f6"]`，其余字段相同，不要同时传）。

**BROADCAST 示例**：

```json
{
  "eventId": "7f6e5d4c-...",
  "pushMode": "BROADCAST",
  "sourceSystem": "ADS",
  "msgType": "1",
  "bizType": "ACTIVITY",
  "title": "年终活动开启",
  "content": "全场活动今晚 20:00 开抢……",
  "sendMethod": 1,
  "actualSendTime": "2026-12-03 10:00:00",
  "extParam": { "route": "/pages/activity/index" },
  "audienceFilter": { "minAppVersion": "1.2.0" }
}
```

### 4.5 幂等 / 补偿（结论：不动）

| 层 | 键 | 说明 |
|---|---|---|
| 事件消费 | `eventId`（Redis setnx，TTL 24h） | 四模式通用 |
| 发送批次 | `sendno=hash(taskId,batchNo)`、RECORD `taskId+batchNo` 唯一 | 四模式通用 |
| 补偿重投 | `PushTaskCompensateJob` 从 `PAYLOAD` 重建事件 | 四模式通用（BROADCAST 重投走同一游标内核，`CURSOR_ID` 保证不重推） |

### 4.6 客户端展示（C4 两套规则）

| 类别 | 判别（extras） | 客户端行为 |
|---|---|---|
| 账号消息 | 带 `userId`/`messageId`，无 `audience` | 按本地登录用户过滤：无用户/不符 → 静默丢弃 + `push_discard_mismatch` 埋点（v1 C4 不变） |
| 设备/广播消息 | `audience=device\|broadcast` | **不过滤直接展示**（登录与否）；建议独立通知渠道 |
| 点击跳转 | `extParam`（route/bizId） | 不变 |

服务端统一下发 `audience` 标记（extras ≤1KB）。**解绑/登出后广播仍达并展示是预期行为**（产品文案与自测断言按此口径）。

### 4.7 App 端时序硬约束

1. **登录成功后必须再调一次 `bind`**——register 不能替代（只注册不绑定 = 永远收不到账号定向消息）；
2. **登录回调禁止同步读 rid**——rid 异步获取，pendingBind + 延迟 3s/8s/15s 补调兜底。

---

## 5. 数据模型

### 5.1 `HUB_PUSH_TD_DEVICE`（结构不变，语义扩展）

- DDL **不改**（`ACCOUNT_ID` 等身份列本就可空）；列注释更新："账号列为空 = 匿名/脱钩设备"。
- **设计取定：不加 `BIND_TYPE` 列**，匿名/脱钩由 `ACCOUNT_ID IS NULL` 派生（少一处状态同步）。
- 索引不变：`UK_PUSH_DEVICE_REGID` / `IDX_PUSH_DEVICE_ACCOUNT`（匿名行天然不命中）/ `IDX_PUSH_DEVICE_TOKEN` / `IDX_PUSH_DEVICE_ORG` / `IDX_PUSH_DEVICE_ACTIVE`（广播扫描）。

### 5.2 生命周期与清理口径（改版）

| 环节 | 口径 |
|---|---|
| 出池（置 `STATUS=0`） | **设计取定**：匿名/脱钩（`ACCOUNT_ID IS NULL`）且 `LAST_ACTIVE_TIME` 超 **180 天**（参数化）转 `STATUS=0`；存量 `STATUS=0` 不变 |
| 归档物删 | `STATUS=0` 且（`UNBIND_TIME` 或 `LAST_ACTIVE_TIME`）超 **365 天**（存量判据不变，新增脱钩行判据） |
| 疑似清单 | 不变：`STATUS=1` 且绑定超 180 天且 `LAST_PUSH_SUCCESS_TIME IS NULL`（只进清单不改状态） |

### 5.3 规模预期

设备表从"登录用户设备"扩为"全量安装设备"，行数可能翻数倍；定向推送不受影响，广播扫描/归档线性增长（游标分页可接受）；广播量/极光配额费用上升，靠 preview 预估 + 频控 + `audienceFilter` 圈选控制。

---

## 6. 接口设计（摘要；字段级契约以 `push-api-spec.md` v2 为准）

| # | 接口 | 鉴权 | 变化 |
|---|---|---|---|
| A1a | `POST /api/push/device/register` | 白名单 | **新增**：匿名入池 |
| A1b | `POST /api/push/device/bind` | 登录态（不变） | 语义收窄为账号关联（实现零改动） |
| A2 | `POST /api/push/device/unbind` | 白名单 | **语义改版**：脱钩留池 |
| A3 | `POST /api/app/auth/logout` | 登录态（不变） | LOGOUT 消费端改脱钩留池 |
| B1~B6 | admin 接口 | 后台权限（不变） | B3 扩 `registrationIds`/`deviceIds`（与 `accountIds` 三选一） |
| C1 | `/internal/push/send-by-accounts` | 内网（不变） | — |
| C2 | `/internal/push/send-by-devices` | 内网 | **新增** |
| C3 | `/internal/push/broadcast` | 内网 | **新增**（来源白名单 + 频控） |
| D1 | `central.message.delivered` | MQ | +2 枚举、+3 字段 |
| D2 | `central.push.session.invalid` | MQ | 消费端语义改脱钩留池 |

**错误码**（23560~23573）：新增 `23571 PUSH_BIND_RATE_LIMITED`、`23572 PUSH_BROADCAST_SOURCE_FORBIDDEN`、`23573 PUSH_BROADCAST_RATE_LIMITED`。

---

## 7. 安全设计

| 红线/风险 | 设计响应 |
|---|---|
| **伪造归属**（红线） | 身份永远服务端计算；`register` 永不接受/写入账号字段；`bind` 走登录态。请求体 accountId/appCode/tokenHash 一律忽略 |
| 恶意解绑（推送骚扰） | rid 高熵不可枚举、日志脱敏；限流 23571；解绑量告警；重新登录 bind 即可恢复（伤害可恢复）；R3 语义下广播不受影响，伤害收窄 |
| 抢绑骚扰 | v1 已存在、不放大；弱信号 deviceId 一致性告警；根治需 SDK 侧所有权证明（非目标） |
| 广播滥用 | 来源白名单 23572 + 频控 23573 + 审计 + 运营二次确认 |
| 信息泄露 | register/unbind 响应 `data=null` 不回显归属；admin 设备查询脱敏 |

---

## 8. 兼容性与迁移

| 对象 | 影响 | 处理 |
|---|---|---|
| 存量设备行 | 均为有账号行 | 无需迁移；新规则上线起生效 |
| 老版本 App | 不调 register（登录前收不到广播）；bind 行为不变；登出不传 rid → 脱钩滞后 | 均可接受、**不阻塞发版**；C4 过滤 + 下次 bind 修正 |
| 发布顺序 | 后端先行（对老 App 无感）→ App 发版（时机⑧ + C4 两套规则） | 后端先行安全 |
| 配置迁移 | Nacos `pmph.gateway.auth.white-list` **整表覆盖**需补齐原有条目 + 新增 2 条；新增广播来源白名单/频控/出池天数配置 | 见 `push-config-guide.md` 修订 |
| 回滚 | 摘除 2 条白名单 + 代码回退；匿名行留表无害（无归属不收账号消息） | 风险低 |

---

## 9. 非功能

- **可靠性**：极光不可用降级记账（v1）；广播断点续发；补偿重投四模式通用。
- **可观测性**：任务/记录表 + `[PUSH-ALARM]` 告警（7002/1011/23572/23573）；解绑/脱钩量突增告警；广播审计留痕。
- **容量**：广播 QPS 限速（`central.push.jpush.qps-limit`）沿用；设备表增长见 §5.3。

---

## 10. 实施拆分

| 阶段 | 内容 | 依赖 |
|---|---|---|
| **P1 绑定域** | 白名单 2 条配置；新增 `register` 端点；`unbind`/LOGOUT/ORG_KICKED 脱钩语义；限流/审计；归档/出池口径 | 无，可开工 |
| **P2 受众模型** | `MessageDeliveredEvent` 扩展；受众解析器（BY_DEVICE + broadcast 内核抽取）；B3 扩参；C2/C3 | 无，可与 P1 并行 |
| **P3 广播治理** | 来源白名单、频控、审计、23572/23573、告警 | P2 |
| **P4 App 配合与文档** | 时机⑧、C4 两套规则、内部文档（`app-push-design.md` 等）同步、测试补充 | P1~P3 契约冻结 |

> 对外契约（`push-api-spec.md` v2、App/商城/教育文档）**已按定稿升版完成**（2026-12-03）；内部实施/测试文档随 P1~P3 同步。

## 11. 测试要点（详见 §12 文档清单中的测试文档修订）

1. register 匿名入池 / 伪造归属被忽略 / 复活清归属；bind 认领、换号覆盖、竞态不误清。
2. unbind 脱钩留池：账号消息停、**广播仍达**；LOGOUT/ORG_KICKED 同口径；缺 rid 只记录。
3. BY_DEVICE 在池命中/不在池剔除；BROADCAST 含匿名与脱钩设备、来源白名单 23572、频控 23573。
4. C4 两套过滤（含 `audience` 直展）；老 App 回归（BY_MESSAGE/BY_ACCOUNT/补偿/归档）。

---

## 附：与文档体系的关系

| 文档 | 关系 |
|---|---|
| `push-refactor-analysis.md` | 改造分析与决策记录（过程文档；备选方案对比、决策依据） |
| `push-api-spec.md` | **契约 v2**（字段级规范，与本文 §6 一一对应） |
| `app-push-design.md` | v1 整体设计；未被本文提及的部分继续有效 |
| `push-app-change-note.md` / `push-app-worklist.md` / `push-app-integration-guide.md` | App 端契约/清单/实现指南（已升版） |
| `mall/edu-message-integration.md` | 外围接入（已升版，含 BY_DEVICE/BROADCAST 用法） |
| `push-dev-tasks.md` / `push-config-guide.md` / `push-test-verification.md` / `push-local-selftest-guide.md` / `push-peripheral-worklist.md` | 内部实施/配置/测试文档，随 P1~P3 按本文修订 |
