# APP 消息推送后端设计方案（极光 JPush）

> ⚠️ **【v2 改造横幅】2026-12-03 v2 改造已定稿并实施**：本文 **§3（广播入口）、§4（绑定）、§5（受众/事件载荷）、§6（解绑语义）、§8.1（STATUS 语义/清理口径）** 已被 `push-refactor-design.md` 取代；**其余章节继续有效**。旧文中的『解绑/登出/踢人 = 置 `STATUS=0`』『受众两模式』『绑定只能登录态经 `bind` 完成（无匿名入口）』等表述**一律以 v2 为准**（v2：`register`/`unbind` 进网关白名单、`bind` 保持登录态零改动，解绑/登出 = 脱钩留池，受众扩为四模式，广播可业务触发并带来源治理）。另：文首元信息表「实施状态」等为 2026-11-30 v1 时点描述，一并以 v2 为准——改造（P1~P3）代码已实施落地。v2 设计定稿见 `push-refactor-design.md`，字段级契约见 `push-api-spec.md`（契约 v2），决策记录见 `push-refactor-analysis.md`。

### v2 变更对照表（v1 → v2）

| 主题 | v1 结论 | v2 现行 | 详见 |
|---|---|---|---|
| 绑定入口 | 仅 `bind`（登录态绑定推送 id 与用户 id） | `register`（白名单，匿名入池、永不写账号）+ `bind`（登录态保持现状零改动，账号关联） | `push-refactor-design.md` §2.2/§3.1~3.2 |
| 解绑语义 | 按 rid 置 `STATUS=0`（出池，什么都收不到） | 脱钩留池：清 `ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH` + 记 `UNBIND_TIME`，`STATUS` 保持 1（广播照收、账号消息停）；LOGOUT/ORG_KICKED 同口径，缺 rid 只记录红线不变 | `push-refactor-design.md` §3.3~3.4 |
| 受众模式 | 两模式：BY_MESSAGE / BY_ACCOUNT | 四模式：+ BY_DEVICE（registrationIds 或 deviceIds 二选一，同级、均在池校验）+ BROADCAST（全量 `STATUS=1`，含匿名/脱钩） | `push-refactor-design.md` §2.3/§4 |
| 广播触发 | 仅运营后台 `/admin/push/broadcast` | + 业务触发（MQ `pushMode=BROADCAST` / `/internal/push/broadcast`），带来源白名单（23572）、按来源频控 6/小时 20/日（23573 进死信+告警）、审计；admin `/admin/push/broadcast` 现状不变 | `push-refactor-design.md` §4.3~4.4 |
| `STATUS=0` 来源 | 由解绑/登出/机构踢人产生 | 解绑/登出/踢人不再产生；仅存量遗留、管理强停、匿名/脱钩 180 天不活跃自动出池 | `push-refactor-design.md` §1.3/§5.2 |
| 客户端过滤（C4） | 单套：按本地登录用户过滤 | 两套：账号消息过滤 / 设备广播消息（extras `audience=device` 或 `broadcast`）不过滤直展 | `push-refactor-design.md` §4.6 |
| 生命周期口径 | 物删 = `STATUS=0` 且 `UNBIND_TIME` 超 365 天 | 出池 = 匿名/脱钩且 180 天不活跃；物删 = `STATUS=0` 且（`UNBIND_TIME` 超 365 天 或 `UNBIND_TIME` 空且 `LAST_ACTIVE_TIME` 超 365 天） | `push-refactor-design.md` §5.2 |
| 新错误码 | 23560~23570 | + 23571 `PUSH_BIND_RATE_LIMITED`（register/unbind 限流 10 次/60s）/ 23572 `PUSH_BROADCAST_SOURCE_FORBIDDEN` / 23573 `PUSH_BROADCAST_RATE_LIMITED` | `push-refactor-design.md` §6 |

| 项 | 内容 |
|---|---|
| 文档状态 | 草稿 / 待评审 |
| 编写日期 | 2026-11-30 |
| 分支 | feature_1130_push |
| 涉及服务 | central-service-hub（主）、central-service-user（仅发会话失效MQ事件）、新建 `central-thirdparty-push` |
| 实施状态 | **未实施**。本文档仅为设计，不代表任何代码已落地 |
| 决策依据 | 极光 REST API v3（仅 push 基础接口）；README 分层与依赖红线；现有消息中心投递链路 |
| 已定前提 | ① 三域共用**一个** App（iOS/Android 同属一个极光应用、一套 `appKey`）；② **不采购极光 VIP**，`/v3/devices/status/`、`/v3/status/message` 一律不用；③ 会话失效**走 MQ**（不用 Feign 直调） |
| 关联文档 | `mall-message-integration.md`（商城接入对接稿）、`push-app-change-note.md`（APP 端接口契约）、`push-app-worklist.md`（APP 三端改造清单）、`push-peripheral-worklist.md`（外围系统改造清单） |

> **本版结构**：全文按你提出的需求编号组织（需求 1、2.1、2.2、2.3），每条需求下固定六段——需求原文 → 结论 → 方案流程 → 数据变化 → 陷阱 → 验收要点。技术细节（表结构、接口、极光限制）挂在对应需求章节内，不再另立"技术章节"。

**怎么读**

| 你的目的 | 先看 |
|---|---|
| 判断"能不能做、怎么做" | §1 需求对照 → 对应需求章节 |
| 评审技术方案 | §2 落位、§8 数据模型、§15 改动点 |
| 排期与分工 | §15 实施拆分 + §14 待决策 |
| 跟商城谈对接 | 直接看 `mall-message-integration.md` |
| 核实"文档说的是不是真的" | 附录 A 事实核对清单（32 条，逐条带代码位置） |

---

## 1. 需求与实现对照

### 1.1 一页看完：你的四条需求 → 落成了什么

| 编号 | 需求原文 | 结论（一句话） | 与原始设想的差异 | 详见 |
|---|---|---|---|---|
| 需求 1 | 所有用户的广播 | 建"后台广播入口 → 设备表游标分批推送"的链路（纯推送，不展开收件人） | 实现方式必须换：**不能用极光 `audience: all`**（10 次/天）；**也不走消息中心展开收件人**（纯写扩散） | §3 |
| 需求 2.1 | 登录成功后，在后台绑定客户端的推送 id 和用户 id | **登录成功后由客户端主动调绑定接口**；绑定主体是 `accountId`，不是 `userId`（v2 修订：绑定拆为 `register` 匿名入池 + `bind` 账号关联，App 启动即 `register`，见 `push-refactor-design.md` §2.2） | **有修正**：服务端在登录那一刻拿不到推送 id | §4 |
| 需求 2.2 | 业务场景根据用户 id 反查推送 id，进行业务推送 | 触发点收在"消息置 SENT"的三处 + 外围直接发 MQ，`afterCommit`/外围投递事件；收件人表 `USER_ID` 即 account_id，可直接反查设备 | **有修正**：推送侧不读消息表；收件人表 `USER_ID` 即 account_id（无换算，见 §5.4 更正）；支持外围直接发 MQ | §5 |
| 需求 2.3 | 退出登录或者登录过期，解绑推送关系 | 两层主动防线：登出即解绑（L1）+ 会话失效事件（L2）；第三层退化为**行数治理**，不判失效；解绑按 `registrationId` 定位，`tokenHash` 只作辅助（v2 修订：解绑/登出 = 脱钩留池，清归属但 `STATUS` 不置 0，广播照收，见 `push-refactor-design.md` §3.3） | **部分可行**：token 过期在服务端不产生任何事件，且本期无 VIP 设备信号，过期/卸载**不做清理** | §6 |

补充确认项（你已明确的四条前提）：

| 项 | 结论 | 落在 |
|---|---|---|
| 厂商 | 极光推送（JPush）REST API v3 | §11 |
| 消息来源 | 中枢、教育、商城三域，**统一由中枢推送** | §2.3、§7 |
| 触发方式 | 推送**不读消息表**，在消息进入中枢（置 SENT）时异步处理 | §5.1 |
| 商城 | 尚未对接，另出对外对接文档 | `mall-message-integration.md` |

### 1.2 三条贯穿全局的硬约束

这三条不是风格偏好，违反任一条都会在线上以"用户收到错的通知"或"永远补不回来"的形式暴露：

1. **推送侧不读 `HUB_MSG_TF_MESSAGE` 来"发现"待推送的消息。** 触发完全由"消息投递"这一刻的事件驱动。理由见 §5.1。
2. **事件必须在事务提交后（`afterCommit`）发出。** 否则事务回滚了、通知已经推出去了，用户点进去 404。
3. **推送失败不回滚消息投递，也不回写 `SEND_STATUS`。** 消息已发送成功，推送只是通道之一；回写会污染运营列表的筛选口径（§8.3）。

### 1.3 范围与非目标

**做**：服务端 → APP 设备的通知通道；三域统一接入；广播与定向；推送 id 与账号的绑定/解绑；发送过程可追溯。

**不做**：推送模板可视化、A/B 测试、极光"定时/文件推送"高级接口、iOS 证书与 Android 厂商通道配置（客户端与控制台工作，后端只透传参数）、送达/点击回执统计（P2）、用户级免打扰偏好（P2）。

> 定时能力沿用消息中心，不在推送侧重复实现——这也是"只为发送状态分支"能成立的前提（§7.2）。

---

## 2. 落位：这套东西放在哪

### 2.1 模块落位

| 位置 | 职责 | 理由 |
|---|---|---|
| **新建 `central-thirdparty-push`** | 极光客户端、鉴权、请求组装、响应与错误码解析、异常转换、密钥配置 | 与 `central-thirdparty-sso` / `-tencentcloud` / `-yidun` 同构；密钥不进业务模块 |
| **`central-service-hub`** | 投递事件发布、推送编排（Manager）、设备表与记录表、异步发送、定时归档与疑似清单、三类入口 | 消息中心与推送同属一个服务，事件进程内产生、进程内消费，无需跨服务依赖；已有 `@Scheduled`、异步线程池、幂等表 |
| `central-service-hub` 的 `enums` / `dto` / `vo` | 推送枚举、对外 DTO、结果 VO | README 4.1 必备包 |
| `central-thirdparty/central-internal-hub` | `PushFeignClient` + Req/Resp，供其他业务服务主动推送 | 下游调上游，方向合法 |
| `central-service-user` | **仅发会话失效 MQ 事件** | 见 2.2：硬加依赖即违反红线 9 |
| `central-gateway` | **零代码改动**（路由在 Nacos） | 红线 4/11 |

### 2.2 为什么 `central-service-user` 只发事件、不调 hub

这是全篇最容易写错的一处依赖方向。`central-service-user` 的 pom **没有** `central-internal-hub` 依赖，加上它等于"基础服务反向依赖业务服务"，正面撞 README 红线 9。

所以需求 2.3 的登出/过期分支，user 服务只做一件事：**投一条"这个会话失效了"的 MQ 事件**。解绑动作在 hub 完成——它才持有设备表。

```
central-service-user                    central-service-hub
  LoginManager 失效分支                     listener: SessionInvalidListener
        │                                        │
        └── MQ: central.push.session.invalid ────►└── 按 registrationId 解绑
                                                    （tokenHash 仅辅助收窄）
```

#### 为什么这件事必须走 MQ，而不是 Feign 直调（已定）

这不是"MQ 更时髦"，而是**三条路里只有一条不踩红线**：

| 方案 | 卡在哪 |
|---|---|
| user 服务 Feign 调 hub | 需要 `central-internal-hub` 依赖 → 基础服务反向依赖业务服务，撞红线 9 |
| user 发 HTTP 直调 hub | 同上；且要新建共享请求/响应 jar 才不重复定义 DTO，撞红线 14（不新建共享 DTO jar） |
| **user 投 MQ、hub 消费** | ✅ 只加 `spring-boot-starter-amqp`（已在 pom 里）与一个枚举，零新增依赖 |

仓库里已有完整先例，照抄即可，不需要新造机制：生产端 `AccountDeletedMqPublisherConfig` + `AccountDeletedMqSender`（只声明交换机、`afterCommit` 投递、`PERSISTENT`、失败只记日志），消费端 `OrgSessionKickMqConfig` + `OrgSessionKickListener`（`MANUAL` ack、`prefetch=1`）。

**代价是"最终一致"**：登出成功后解绑最多滞后一个消费周期（正常 < 1 秒）。这个滞后可接受——用户已经登出，客户端也已按 §4 的约定不再展示收到的东西；真正必须即时的是"不影响登出本身"，所以 MQ 投递失败**绝不能回滚登出**（照 `AccountDeletedMqSender` 的失败处理）。

### 2.3 三域职责边界：消息统一由中枢推送

**结论：三域都不自己对接极光，全部由中枢推。** 这是职责边界，不是实现偏好。

| 域 | 是否自己推送 | 该做什么 | 不该做什么 |
|---|---|---|---|
| 中枢（后台运营） | ❌ | 创建消息、进入投递链路 | — |
| 教育 | ❌ | 保证消息经 OpenAPI 进入中枢 | 不再自建推送通道；若已有，需评估下线 |
| 商城 | ❌ | 同上，接入即推送 | 不接极光 SDK、不维护推送 id、不感知推送结果 |

这条边界带来三个好处，也各自对应一条必须守住的约束：

1. **推送 id 与账号的绑定关系只存在于中枢一处。** 若某域自己也绑一份，同一个用户在两套系统里的"设备是否有效"会不一致，解绑时必然遗漏一方。约束：任何外部系统都不得直接读写设备绑定表。
2. **发送记录、幂等、失败重试只有一套。** 约束：失败重试与告警由中枢承担，调用方只对"投递是否成功"负责。
3. **推送内容口径统一。** 推送取消息的 `title` / `content`，各域写入时的措辞直接决定通知栏质量。约束：标题长度、正文上限必须写进入接文档（商城正文 500 字上限即由此而来）。

> 待与教育方确认的唯一事项：教育侧现在是否还有独立推送通道在跑？若有，"中枢已推 + 教育再推"会造成同一事件双通知，必须择一。

### 2.4 现状：只有拉取，没有推送

| 现状 | 位置 | 性质 |
|---|---|---|
| 站内消息主表 | `HUB_MSG_TF_MESSAGE` | 内容存储，被动拉取 |
| 消息接收人表 | `HUB_MSG_TR_MESSAGE_USER` | 收件人展开结果（按机构/资源/用户） |
| 消息范围表 | `HUB_MSG_TR_MESSAGE_ORG_ROLE` / `_ORG_SCOPE` / `_RESOURCE_SCOPE` | 发送范围定义 |
| 消息幂等表 | `HUB_MSG_IDEMPOTENT` | 已有幂等基础设施 |
| 定时投递 | `hub/job/ScheduledMessageJob`（`0/30 * * * * ?`）→ `MessageProcessManager.processDueMessages` | 到期置 SENT |
| 发送编排 | `MessageSendManager`（撤回）、`CreateMessageManager`（创建）、`ManipulateMessageManager`（事务落库） | 已有主链路 |
| App 提醒列表 | `central-bff-app/.../ApiMessageReminderController`（`/api/message/reminder/list`） | 前端拉取 |

结论：**系统只做到"消息存下来等用户来看"，缺一条"服务端主动把通知推到设备"的通道。**

> 本节的每条判断都能在代码里指到具体位置，完整清单见 **附录 A**（32 条）。评审时建议抽 5 条验证，比通读全文有效。

---

## 3. 需求 1：所有用户的广播

### 3.1 需求原文与拆解

> **需求 1：所有用户的广播。**

"所有用户"在推送域里有三种理解，必须先分清，否则实现出来一定对不上运营的预期：

| 理解 | 对应范围 | 本方案取哪个 |
|---|---|---|
| 极光侧所有设备 | `audience: all` | ❌ 不用 |
| 中枢绑定表里的所有有效设备 | `HUB_PUSH_TD_DEVICE.STATUS = 1` | ✅ 用这个 |
| 全部注册账号（含未装 App） | 无法推送 | ❌ 做不到，只能站内信 |

### 3.2 为什么不能用极光 `audience: "all"`

| 原因 | 后果 |
|---|---|
| 官方限制 **10 次/天**，超限返回 `2008` | 运营一天做两场活动就用掉 20% 额度，且失败是硬失败 |
| `all` 的受众是极光侧全部设备，含**已解绑、已卸载、已换账号**的 | 推送量与"我们的有效设备"对不齐，无法解释"为什么推给了不该推的人" |
| 无法按平台/版本/机构灰度 | 想只推 Android 或只推某版本，做不到 |
| 无法统计到人 | 任务记录只能记一个 `msg_id`，运营问"推给多少人"答不上来 |

### 3.3 方案：后台直接触发，游标分批推送

广播有**独立入口**（`/admin/push/broadcast`，不经消息中心、不经 MQ 事件），但**发送器与定向推送完全共用**——只是"确定推送目标"的方式不同（广播直接扫设备表，定向从收件人表反查，见 §5）。

```
运营后台调 POST /admin/push/broadcast
        │  （确认页先显示"预计影响 N 台"，二次确认后执行）
        ▼
内部建一条消息记录（仅内容追溯，不展开收件人）+ 建推送任务 TASK(TASK_TYPE=BROADCAST)
        │
        ▼
推送编排：与定向推送共用同一套发送器（切片、限速、重试、记录）
        │ 唯一区别：不按 messageId 查收件人，而是直接扫描设备表
        ▼
keyset 分页扫 HUB_PUSH_TD_DEVICE（STATUS=1）
        WHERE ID > CURSOR_ID  ORDER BY ID  FETCH FIRST 1000 ROWS ONLY
        │
        ├─ 每批发送后：UPDATE TASK SET CURSOR_ID = 本批最大 DEVICE.ID
        │
        ▼
极光 /v3/push（1000 设备/批，限速）
```

**广播与定向共用同一套发送器**（切片、限速、重试、记录），只是"确定推送目标"的方式不同：定向从收件人表反查设备（§5），广播直接扫设备表。**不要写两套发送循环**——那意味着两套限速、两套重试、两套统计口径。

> **一个必须写清的前提**：广播默认圈人 = 全部有效设备（`STATUS=1`），直接扫设备表。若要做"只推某平台/某版本"的过滤，可直接加在 `DEVICE` 表的 `APP_CODE`/`PLATFORM` 条件上；但要做"只推某机构/某角色"的过滤，就必须先圈出"人"（回 `HUB_MSG_TR_MESSAGE_USER` 或账号表按人反查设备）——那已属于定向推送的范畴，走 §5 的收件人链路，不再走广播。

> **广播已定为纯推送**：不经过消息中心"展开收件人"的链路——否则会为 10 万设备写 10 万行收件人、推送侧却从不去读它们，纯属写扩散。运营"发通知给所有人"直接调 `/admin/push/broadcast`，内部仅创建一条消息记录保证内容可追溯（**不展开收件人、不写 `HUB_MSG_TR_MESSAGE_USER`**）。若还希望这条通知出现在用户消息列表里，那是"全量站内信"诉求，需消息中心支持"全量"范围类型，本期不实现（见 §14 #6）。

### 3.4 为什么用游标而不是 `OFFSET` 深分页

| 方式 | 问题 |
|---|---|
| `OFFSET 90000 FETCH 1000` | 越翻越慢：数据库要先扫过前 9 万行再丢弃，广播到尾部时单页耗时是首屏的几十倍 |
| `WHERE ID > CURSOR_ID` | 走主键索引定位，每页耗时恒定；断点天然可持久化 |

`CURSOR_ID` 同时是**断点续发**的载体：服务重启后从 `TASK.CURSOR_ID` 继续，不会重头推一遍。这是广播场景唯一可靠的"幂等 + 续发"手段。

### 3.5 数据变化

一次 10 万设备广播，各表的变化量：

| 表 | 行数变化 | 字段变化 |
|---|---|---|
| `HUB_MSG_TF_MESSAGE` | +1 行（内容追溯快照） | `SEND_STATUS` → `SENT`（仅作追溯锚点；收件规模由 `TASK.TOTAL_COUNT` 承载） |
| `HUB_MSG_TR_MESSAGE_USER` | **0 行**（广播不展开收件人） | — |
| `HUB_PUSH_TF_PUSH_TASK` | +1 行 | `CURSOR_ID` 递增 100 次；`SUCCESS_COUNT` 累加 |
| `HUB_PUSH_TF_PUSH_RECORD` | **+100 行**（每批一行） | 只插不改 |

> 广播的写入大头是推送记录表（100 行），**不产生收件人行**——这正是"广播纯推送、不展开收件人"的直接收益：否则 10 万行收件人写进去却从不被推送侧读取，纯属写扩散。同时"推送记录按设备逐条落库"仍不可取——那会把 100 行放大成 10 万行，既不解决问题，又让一张本可以很小的表放大 1000 倍。

### 3.6 验收要点

- [ ] 广播不调用 `audience: all`，代码中不出现该常量
- [ ] 广播**不写 `HUB_MSG_TR_MESSAGE_USER`**（不展开收件人），收件人表无新增行
- [ ] 中断（重启/发布）后能从 `CURSOR_ID` 续发，不重头推
- [ ] 同一设备在广播中只被推一次（游标单调递增 + 唯一键）
- [ ] 发送速率可配（`qpsLimit`），不出现连续 429/限流错误
- [ ] 运营能看到"总数 / 成功 / 失败 / 批次"四项统计

---

## 4. 需求 2.1：绑定推送 id 与用户 id

### 4.1 需求原文与一处必要修正

> **需求 2.1：登录成功后，在后台绑定客户端的推送 id 和用户 id。**

**结论：语义保留，但触发位置从"登录成功那一刻"移到"客户端拿到推送 id 之后主动调接口"。**

三个理由，任一成立都足以否决原写法：

1. **服务端在登录完成时拿不到推送 id。** `registrationId` 是客户端极光 SDK 初始化后的回调产物，登录请求里根本没有它。
2. **登录成功 ≠ 推送可用。** 通知权限可能被用户拒绝、厂商通道可能未就绪。此时绑定成功但永远推不到，反而制造"绑了却收不到"的假象。
3. **`LoginManager` 有 8 条登录路径**（SSO、手机号、一键、微信、QQ、支付宝、激活、绑定补齐）。逐条插桩必漏改——这正是后面反复强调"三处统一调用"的同一个教训。

正确形态：**登录成功后由客户端主动调 `POST /api/push/device/bind`**。语义等价（都是"登录后建立关系"），工程上干净且可重试。

### 4.2 绑定流程

```
1. APP 启动 / 登录成功 → 极光 SDK 初始化取得 registrationId
   （前提：已获通知权限；初始化失败则本次不绑定）
2. APP 调 POST /api/push/device/bind
3. Gateway 鉴权注入 userinfo
4. hub 从 LoginUserContext 取 accountId / appId → 映射 appCode
5. 计算 tokenHash（pmph_token 的 SHA-256）
6. 按 REGISTRATION_ID upsert：
   · 不存在        → 新增
   · 同账号        → 刷新 tokenHash / lastActiveTime / appVersion / ORG_ID / ORG_CODE，置 STATUS = 1
   · 不同账号      → 覆盖归属（换账号登录同一设备），连同 ORG_ID / ORG_CODE 一并覆盖，置 STATUS = 1
7. 返回结果；客户端记录"已绑定"标记

> **刷新机构的必要性**：`/select-login-org` 切换机构后重绑，若 upsert 不同步刷新 `ORG_ID`/`ORG_CODE`，设备表里仍是旧机构——§6.3 机构踢人按 `WHERE ORG_ID=?` 批量解绑时会错位（原机构禁用不解绑、新机构禁用被误解除）。因此 upsert 必须把机构列纳入刷新，且**不可**因"同账号"就跳过。
```

**第 6 步的"置 STATUS = 1"是硬要求**：若该设备此前被解绑（或历史误判）置为失效，重新 bind 必须能复活。否则一次误判就是**永久失联且用户无感知**——这条比任何清理都重要（见 §6.6）。

### 4.3 设备表 `HUB_PUSH_TD_DEVICE`

| 字段 | 类型 | 说明 |
|---|---|---|
| `ID` | NUMBER(19) | 主键，`IdGenerator` 生成 |
| `ACCOUNT_ID` | NUMBER(19) | **绑定主体**，App 账号 ID（不是 `userId`，见 §4.4） |
| `USER_ID` | NUMBER(19) | 系统用户 ID，冗余便于排查 |
| `ORG_ID` / `ORG_CODE` | NUMBER(19) / VARCHAR2(32) | 冗余，**硬用途是"机构禁用时按机构批量解绑"**（§6.3 的 `ORG_KICKED`）；按机构定向是次要用途 |
| `REGISTRATION_ID` | VARCHAR2(128) | 极光注册 ID，**唯一键** |
| `DEVICE_ID` | VARCHAR2(128) | 客户端设备标识 |
| `PLATFORM` | VARCHAR2(16) | `android` / `ios` / `harmony` |
| `APP_CODE` | VARCHAR2(32) | 应用编码，由 `UserInfoDTO.appId` 映射，**不取客户端入参**。**本期三域共用一个 App（一套 appKey，iOS/Android 同一极光应用）**，此列只作来源标识与未来扩展，**不参与推送分组** |
| `APP_VERSION` | VARCHAR2(32) | 客户端版本，便于灰度 |
| `TOKEN_HASH` | VARCHAR2(64) | 绑定时 `pmph_token` 的 SHA-256，用于会话失效精确解绑；**不存明文** |
| `STATUS` | NUMBER(1) | 1 有效 / 0 失效 |
| `BIND_TIME` / `UNBIND_TIME` | DATE | 绑定、解绑时间 |
| `LAST_ACTIVE_TIME` | DATE | **天精度**的"最近一次**客户端**信号"时间。只由 bind upsert 写（登录、冷启动、换票成功都会调 bind）。**不承载秒级心跳**，也不由推送回写——推送成功另记 `LAST_PUSH_SUCCESS_TIME`（见下） |
| `LAST_PUSH_SUCCESS_TIME` | DATE | **天精度**的"最近一次**服务端确认推通**"时间。只由推送消费在批次成功时按天条件回写；从未成功则为 `NULL`。**用途只有一个**：回答"这台设备是死了，还是我们从来没给它推成功过"——这两个失败的处置完全不同（§6.6） |
| 审计字段 | — | `CREATE_TIME/UPDATE_TIME/CREATE_ID/UPDATE_ID/CREATE_NAME/UPDATE_NAME/DELETED`，沿用 `CentralMetaObjectHandler` 自动填充。**注意没有 `CREATE_BY`/`UPDATE_BY`**——若按这两个名字建列，自动填充填不进去 |

索引：

| 索引名 | 字段 | 用途 |
|---|---|---|
| `UK_PUSH_DEVICE_REGID` | `REGISTRATION_ID` 唯一 | 一设备一条绑定，换账号即覆盖 |
| `IDX_PUSH_DEVICE_ACCOUNT` | `ACCOUNT_ID, STATUS` | 定向反查 |
| `IDX_PUSH_DEVICE_TOKEN` | `TOKEN_HASH` | 登出解绑时收窄候选（**hash 可空，故此索引允许大部分为 NULL**） |
| `IDX_PUSH_DEVICE_ORG` | `ORG_ID, STATUS` | **机构踢人时按机构批量解绑**（§6.3 的 `ORG_KICKED`）；没有它会退化成全表扫描 |
| `IDX_PUSH_DEVICE_ACTIVE` | `STATUS, LAST_ACTIVE_TIME` | 广播扫描（按 `STATUS` 取有效集）+ 三态标签的时间段筛选 |

**为什么唯一键是 `REGISTRATION_ID`，不是 `(ACCOUNT_ID, REGISTRATION_ID)`**：registrationId 是"设备 + 应用"维度，一台设备同一时刻只应属于一个账号。复合唯一键会让换账号登录留下两条绑定，同一条通知推两遍。

> 该索引能建在 `LAST_ACTIVE_TIME` 上的前提是**这列每天最多变一次**。若换成秒级心跳，每次 UPDATE 都要删除并重插索引项，百万设备就是每天百万次索引搬迁——详见 §6.6。
>
> `VALID` 的派生条件用的是 `GREATEST(LAST_ACTIVE_TIME, NVL(LAST_PUSH_SUCCESS_TIME, BIND_TIME))`，**走不了上面的索引**。这可以接受：该派生只在报表与疑似清单里用（默认不参与推送），10 万行全表扫描在秒级。**若将来"广播剔除"变成常态**，再补 `(STATUS, LAST_PUSH_SUCCESS_TIME)` 复合索引，而不是现在提前加。

### 4.4 身份来源：三个字段全部服务端计算

| 字段 | 来源 | 客户端能传吗 |
|---|---|---|
| `ACCOUNT_ID` | `LoginUserContext` → `UserInfoDTO.accountId` | ❌ 传了也忽略 |
| `APP_CODE` | `UserInfoDTO.appId` → 映射 appCode | ❌ |
| `TOKEN_HASH` | 从请求头 `pmph_token` 现算 SHA-256 | ❌ |

`UserInfoDTO` 同时含 `accountId`（App 账号）与 `userId`（后台用户），两者不是一回事。**绑定主体取 `accountId`**，因为 App 登录态给的就是它。这个区别会直接决定需求 2.2 能不能反查到设备（见 §5.4）。

### 4.5 三种边界情况

| 场景 | 处理 | 为什么 |
|---|---|---|
| 同一账号多台设备 | 多行，各推各的 | 手机和平板都该收到；不能按账号去重 |
| 同一设备换账号登录 | 覆盖该行归属，不新增 | 否则一条通知推两遍；且旧账号会收到不属于他的消息 |
| 设备已 `STATUS=0` 后重新登录 | bind 时置回 1 | 误置失效后唯一的恢复路径 |

### 4.6 验收要点

- [ ] 客户端传的 `accountId` / `appCode` 被忽略，服务端取值生效
- [ ] 同设备连续两次换账号登录，表里只有 1 行
- [ ] 同账号两台设备，表里 2 行，推送各发一次
- [ ] `STATUS=0` 的设备重新 bind 后变回 1
- [ ] 通知权限被拒时客户端不调绑定（或调了也不报错，只是收不到）

---

## 5. 需求 2.2：按用户反查推送 id 并推送

### 5.1 触发原则：不读表，投递即触发

> **需求 2.2：业务场景根据用户 id 反查推送 id，进行业务推送。**
>
> 你补充的约束：**消息都存 `HUB_MSG_TF_MESSAGE`，但推送不应该去读表，应该在消息推送到中枢时异步处理。**

这条约束是对的，而且代码能证明它对——`ManipulateMessageManager.doOdysseyCreateMessage` 在**同一个 `@Transactional` 方法里**就干完了三件事：落主表、展开收件人、置 `SEND_STATUS = SENT`。也就是说**消息一入库就已经"对接收人可见"**。这时候不同步发事件，之后就只能靠扫表补救。

若改成"读表驱动"，会连坐四个问题：

| 若"读表驱动" | 后果 |
|---|---|
| 需要新增 `PUSH_STATUS` 标记列 | 消息中心表被推送逻辑污染；教育/商城接入方看到这字段会问"这是什么" |
| 需要扫全表找未推送 | 数据量增长后成本线性上升，还要专门调索引 |
| 时序倒挂 | 消息已 SENT 但推送延迟，用户先看到站内信再收到通知 |
| 撤回/删除处理复杂 | 已推记录与表状态不一致，需额外对账任务 |

事件驱动天然解决以上全部：触发即时、无需标记列、无扫表。

**边界澄清（避免"不读表"执行过头）**：不读消息表 ≠ 不需要收件人。推送必须知道"发给谁"。

| 动作 | 是否允许 | 说明 |
|---|---|---|
| 扫 `HUB_MSG_TF_MESSAGE` 找"待推送" | **禁止** | 本方案的触发源 |
| 按 `messageId` 查 `HUB_MSG_TR_MESSAGE_USER` 取收件人 | **允许** | 消费已展开结果，与消息列表接口同一数据源，不是"发现待推送" |
| 回读 `HUB_MSG_TF_MESSAGE` 取标题正文 | 禁止 | 事件已带快照 |

### 5.2 三个触发点，不多不少

全仓只有三处会把消息置为 `SENT`，所以触发点就是三个：

| # | 位置 | 条件 | 覆盖场景 |
|---|---|---|---|
| T1 | `ManipulateMessageManager.doOdysseyCreateMessage` | `ifAlreadySend == true` | 教育/第三方导入主路径 |
| T2 | `ManipulateMessageManager.doSubmitDraftForAudit` | `ifAlreadySend == true` | 后台运营发送主路径 |
| T3 | `ScheduledMessageService.processSingleMessage` | **`updated == true`** | 定时消息到期 |

两个必须守住的细节：

- **T3 必须以 `updated` 为条件。** 乐观锁就是防并发重复发送的，更新失败还发推送，等于把防重机制绕过。
- **定时消息的触发点在"到期置 SENT"，不在创建时。** 创建时只是 `PENDING`，用户还没到该看到它的时候。

```
                  ┌───────────────────────────┐
 后台创建草稿 ───► │ doSubmitDraftForAudit      │──┐
                  │ ifAlreadySend ? SENT       │  │
                  └───────────────────────────┘  │
                  ┌───────────────────────────┐  │  三处同调
 教育 OpenAPI ───► │ doOdysseyCreateMessage     │──┤  同一个方法
                  │ ifAlreadySend ? SENT       │  │
                  └───────────────────────────┘  │
                  ┌───────────────────────────┐  │
 定时 Job 到期 ──► │ processSingleMessage       │──┘
                  │ updated ? PENDING → SENT   │
                  └───────────────────────────┘
                                               ▼
                                 PushDeliveryPublisher
                                 （afterCommit 投递 MQ）
                                               ▼
                                 central.message.delivered
```

**不要用 Spring 本地 `@Async` 替代 MQ**：进程重启即丢事件，而消息已是 `SENT`，那条推送**永远补不回来**。这是事件驱动方案最容易图省事的地方。

### 5.3 端到端主流程

两条触发路径汇入同一 MQ、同一推送编排，区别只在事件载荷（`BY_MESSAGE` 带 messageId / `BY_ACCOUNT` 带 accountIds）：

```
┌──────────────────── 消息产生层（中枢/教育/商城） ────────────────────┐
│                                                                    │
│   路径 A：调接口入消息中心          路径 B：直接发 MQ（不入消息表）     │
└───────────────┬─────────────────────────────┬──────────────────────┘
                ▼                             │
┌────────── 消息中心（hub，现有能力） ─────────┐│
│  1. 参数校验 / 内容安全检测（事务外）         ││
│  2. 落主表 HUB_MSG_TF_MESSAGE              ││
│  3. 展开收件人 HUB_MSG_TR_MESSAGE_USER       ││
│  4. 置 sendStatus = SENT / PENDING          ││
│                        └─ 定时 Job 到期转 SENT│
└───────────────────────┬─────────────────────┘│
                        │ 事务提交后（afterCommit）│
                        ▼                       ▼
        ┌────────────────────────────────────────────┐
        │ MQ: central.message.delivered（同一触发口）   │
        │  · 路径 A：BY_MESSAGE（messageId+内容快照）   │
        │  · 路径 B：BY_ACCOUNT（accountIds+内容快照）   │
        └───────────────────────┬────────────────────┘
                                ▼
┌────────── 推送编排层（hub push，按 pushMode 分支） ──────────┐
│  1. 消费幂等（eventId）                                     │
│  2. 取目标：                                              │
│     · BY_MESSAGE → 按 messageId 分页读收件人（USER_ID 即 account_id）│
│     · BY_ACCOUNT → 事件自带 accountIds                     │
│  3. 反查设备（account_id → REGISTRATION_ID）                 │
│  4. 切片（1000/批）+ 限速调用 + 失败重试                     │
│  5. 落记录 + 更新任务统计（任务存 PAYLOAD 供补偿重投）        │
└───────────────────────┬───────────────────────────────────┘
                        ▼
┌────── 通道层（central-thirdparty-push） ──────────┐
│  JPushClient → https://api.jpush.cn/v3/push       │
│  Authorization: Basic base64(appKey:masterSecret) │
└───────────────────────┬───────────────────────────┘
                        ▼
          APNs（iOS）/ 厂商通道（Android） → APP 设备
```

> 两条路径**共用**消费幂等、设备反查、切片、限速、重试、落记录、统计与补偿——只有"取目标"一步不同。
> 广播（`/admin/push/broadcast`）不经此 MQ，见 §3.3。

### 5.4 反查链路：九步，第 4 步最容易漏

```
1. 业务侧产生消息 → 消息中心落库置 SENT → afterCommit 发事件
2. 幂等校验（eventId）
3. 解析收件人：按 messageId 分页读 HUB_MSG_TR_MESSAGE_USER，每页 ≤500
   （500 是既有批量惯例；>1000 的 IN 列表已由全局拦截器 OracleInListSplitInnerInterceptor 自动拆分，不靠分页规避 ORA-01795）
   → 得到账号集合（该表 `USER_ID` 列**实际存的是 account_id**，见下方更正）
4. （无需换算）`USER_ID` 即 account_id，直接作为 `ACCOUNT_ID` 反查设备（不再经 `HUB_USR_TF_ACCOUNT`）
5. 反查设备：ACCOUNT_ID IN (...) AND STATUS = 1
   · **不叠加"有效期"条件**：定向推送的目标就是这些具体的人，按 180 天窗口过滤
     会把长期没收到消息的用户永久摘掉（§6.6）。`VALID` 派生只用于报表与清单
   · 无设备 → 任务置 SUCCESS（total=0），不算失败
   · 本期三域共用一个 App = 一套 appKey，且 iOS/Android 同属该应用，
     **既不按 APP_CODE 分组，也不按 PLATFORM 分组**，一批可混装两端 rid
   · 请求体 `platform` 固定传 "all"（同应用覆盖双端）；
     若某次只想推一端（如仅 Android 的运营测试），才按 PLATFORM 过滤
     （若未来拆成多个 App，必须在此先按 APP_CODE 分组、各组用对应 appKey 推送，
       否则混批必然返回 7002——那是我们自己造成的"配置错"）
6. 按 1000 条/批切片（极光 registration_id 上限）
7. 调三方层 → 极光 /v3/push
8. 落 RECORD（成功计数 + msg_id）；返回 7002 / 1011 的批次 → 记 PART_INVALID + 错误码 + 告警，
   **不自动把设备置 STATUS=0**（7002 = rid 不属于该 appKey，属配置错；1011 = 目标不存在或超 255 天不活跃，见 §6.6）
   · 不要试图从响应里找"哪几个 rid 无效"：极光只返回 sendno / msg_id，无效目标被静默剔除
9. 更新 TASK 统计
```

**更正（2026-12-02）：`HUB_MSG_TR_MESSAGE_USER.USER_ID` 列实际存的是 account_id。**
早先假设"收件人表落 `USER_ID`、与 `ACCOUNT_ID` 不等价、须经 `HUB_USR_TF_ACCOUNT` 换算"是错的。实际落地中收件人表该列直接就是账号 ID，因此第 4 步**无需换算**，`USER_ID` 取值可直接作为 `ACCOUNT_ID` 反查设备表。三张表的关系是：

| 环节 | 取值 | 依据 |
|---|---|---|
| 收件人表 `HUB_MSG_TR_MESSAGE_USER` | `USER_ID`（**即 account_id**） | 消息中心展开收件人时落的就是账号 ID |
| 设备表 `HUB_PUSH_TD_DEVICE` | `ACCOUNT_ID`（App 登录账号） | 绑定接口从 `UserInfoDTO.accountId` 取 |

所以反查链路是 `HUB_MSG_TR_MESSAGE_USER.USER_ID → 设备表 ACCOUNT_ID`，**直接命中**，不经账号表。原"USER_ID ≠ ACCOUNT_ID 的换算"表述作废（含 §9.1、附录 A #25 等处的同源表述）。实现去掉了 `HUB_USR_TF_ACCOUNT` 依赖与 hub 对 user-dao 的 MapperScan。

### 5.5 需求 2.2 的四种用法

"业务场景根据用户 id 推送"有多种可能的调用形态，本方案都留了口子：

| 形态 | 触发方式 | 适用 | 状态 |
|---|---|---|---|
| 业务把消息**交给中枢消息中心** | 调 OpenAPI / 后台创建 → 置 SENT → 事件（`BY_MESSAGE`） | 有站内信诉求的所有场景（教育、商城、运营） | ✅ 主路 |
| 业务**直接发 MQ 推**（不入消息表） | 外围直接投递 MQ 事件（`BY_ACCOUNT`，自带 accountIds + 内容快照） | 不落站内信、绕开消息表的异步直推（教育、商城） | ✅ 新增（2026-12-02） |
| 业务服务**直接调 hub 推** | `PushFeignClient` → `/internal/push/send-by-accounts` | 只想推一条通知、不落站内信（同步） | ✅ 预留（需内网隔离） |
| 运营后台手工推 | `/admin/push/send` | 临时通知 | ✅ 预留 |

> 主路之所以是主路：只有它同时满足"消息可追溯 + 推送可追溯 + 幂等只有一套"。其余是补充手段，不是替代。
> **新增的"直接发 MQ"** 与主路共用同一事件（`central.message.delivered`）、同一消费链路；区别只在事件载荷：主路带 `messageId`（回查收件人表），直接发 MQ 带 `accountIds`（自带目标，不回查、不入消息表）。

### 5.6 事件载荷

事件承载**两种触发方式**（`pushMode` 区分）：`BY_MESSAGE`（消息触达，主路）与 `BY_ACCOUNT`（外围直接发 MQ，自带账号清单）。

| 字段 | 说明 | 适用模式 |
|---|---|---|
| `eventId` | 事件唯一 ID，消费端幂等 | 通用 |
| `pushMode` | `BY_MESSAGE` / `BY_ACCOUNT`（空则按字段推断） | 通用 |
| `messageId` | 消息主键，用于解析收件人（无消息行为 null） | BY_MESSAGE |
| `sendScopeType` | 范围类型（机构/资源/用户） | BY_MESSAGE |
| `recipientCount` | 收件人**计数**，不传清单 | BY_MESSAGE |
| `accountIds` | 目标账号 ID 列表（直接给定，不回查收件人表） | BY_ACCOUNT |
| `idempotentKey` | 调用方幂等键（可选） | BY_ACCOUNT |
| `sourceSystem` | 来源（`appCode` 字符串，见 §7.4） | 通用 |
| `msgType` / `bizType` | 消息类型 / 业务类型 | 通用 |
| `title` / `content` | 内容快照（正文截断至推送上限） | 通用 |
| `sendMethod` | 发送方式 | 通用 |
| `actualSendTime` | 实际触发时间 | 通用 |
| `extParam` | 跳转参数（`route` / `bizId`） | 通用 |

**BY_MESSAGE 载荷大小与受众规模无关**：一条 10 万收件人的定向消息，事件仍是 1 条、字段不变（收件人只带 `recipientCount` 计数）。这是"事件只带指针"换来的。**BY_ACCOUNT 自带账号清单**，大小随目标数增长，建议控制在 ≤2KB（账号过多时建议走主路或分批）。（广播不经此事件，见 §3.3。）

#### 两种 MQ 消息格式案例

> 消息体为 JSON，字段名即上表键名。`messageId`/`accountIds` 为数值型，但 JSON 中传**数字或字符串均可**（消费端兼容两种；hub 自身序列化长整型时输出字符串）。

**案例一：`BY_MESSAGE`（主路 —— 入消息中心后 afterCommit 投递）**

```json
{
  "eventId": "a1b2c3d4-e5f6-7890-abcd-ef1234567890",
  "pushMode": "BY_MESSAGE",
  "messageId": "1023456789012345678",
  "sendScopeType": 1,
  "recipientCount": 320,
  "sourceSystem": "HUB",
  "msgType": "1",
  "bizType": "ACTIVITY",
  "title": "系统升级维护通知",
  "content": "系统将于今晚 22:00-23:00 升级维护，期间服务暂停，敬请谅解…",
  "sendMethod": 1,
  "actualSendTime": "2026-12-02 14:00:00",
  "extParam": { "route": "/pages/message/detail", "bizId": "1023456789012345678" }
}
```

说明：**无 `accountIds`**——收件人由消费端按 `messageId` 回查 `HUB_MSG_TR_MESSAGE_USER`（其 `USER_ID` 即 account_id）。`recipientCount` 只是计数，不带清单。`messageId` 同时是点击跳转指针（`extParam.bizId` 可与之一致）。

**案例二：`BY_ACCOUNT`（外围直接发 MQ —— 不入消息表）**

```json
{
  "eventId": "f0e1d2c3-b4a5-6789-0abc-def123456789",
  "pushMode": "BY_ACCOUNT",
  "accountIds": ["202600000000000001", "202600000000000002", "202600000000000003"],
  "idempotentKey": "edu-homework-20261202-001",
  "sourceSystem": "EDU",
  "msgType": "1",
  "bizType": "HOMEWORK",
  "title": "新作业提醒",
  "content": "您有一份新作业《第5单元测试》，请于明日前完成…",
  "sendMethod": 1,
  "actualSendTime": "2026-12-02 14:05:00",
  "extParam": { "route": "/pages/homework/detail", "bizId": "hw-8899" }
}
```

说明：**无 `messageId`、无 `sendScopeType`/`recipientCount`**——目标账号由 `accountIds` 直接给定，消费端直接反查设备、不回查收件人表、不写 `HUB_MSG_TF_MESSAGE`。`idempotentKey` 可选，供外围侧去重（消费端幂等仍以 `eventId` 为准）。投递到交换机 `central.message.delivered.exchange`、路由键 `central.message.delivered`。

两案例的**共同必填**：`eventId`、`title`、`content`、`msgType`。其余按模式取舍。

### 5.7 幂等：三层，且各管一段

| 层 | 键 | 落点 | 防什么 |
|---|---|---|---|
| 事件消费 | `eventId` | Redis `setnx`（TTL 24h）或 `HUB_MSG_IDEMPOTENT` | MQ 重投 |
| 推送发送 | `sourceSystem + messageId + accountId` | 同左 | "MQ 重投 + 手工补推"双推 |
| 广播批次 | `taskId + batchNo` | `HUB_PUSH_TF_PUSH_RECORD` 唯一约束 | 续发时重复推同一批 |

MQ 是至少一次投递。没有幂等的推送系统等于定时炸弹：同一条通知推两遍，用户第一次觉得是提醒，第三次就去关通知了。

**边界说明（易误解）**：三层幂等键都基于 `messageId`，只能防"**同一条消息**被重复推送"。它防不住"**同一个业务事件**在中枢产生了两条消息"——后者是上游重复调用开放接口导致的（待决策 #9）。两者必须分开治。

### 5.8 定时消息完整链路（状态流转 + 推送链路两张图）

本节两张图细化 §5.3 主流程中「定时 Job 到期转 SENT」一段：图一是定时消息独有的调度与状态流转，图二是置 `SENT` 之后与「立即发送」完全共用的推送链路。

**图一：定时消息状态流转（创建 → 到期 → 置 SENT）**

```mermaid
flowchart TD
    A["创建/接收消息<br/>后台创建 / OpenAPI outsiderCreate"] --> B{"sendMethod ?"}
    B -->|"1 立即发送"| C["置 SEND_STATUS = SENT（2）<br/>记 actualSendTime、收件人数"]
    B -->|"2 定时发送"| D["置 SEND_STATUS = PENDING（1）<br/>记 scheduledTime<br/>★ 此时不推送"]
    D --> E["ScheduledMessageJob<br/>@Scheduled 每 30 秒 + Redisson 分布式锁"]
    E --> F["MessageProcessManager.processDueMessages<br/>扫 SEND_METHOD=2 AND SEND_STATUS=PENDING<br/>AND SCHEDULED_TIME ≤ now（每批 500 条）"]
    F --> G["ScheduledMessageService.processSingleMessage<br/>独立事务"]
    G --> H{"乐观锁抢占<br/>UPDATE ... WHERE ID=? AND SEND_STATUS=PENDING"}
    H -->|"updated = true 抢到"| I["置 SEND_STATUS = SENT（2）<br/>记 actualSendTime、收件人数"]
    H -->|"updated = false 并发已被处理"| J["跳过，不重复发送"]
    I --> K["进入推送链路（图二）"]
    C --> K
```

**图二：置 SENT 后的推送链路（与立即发送共用）**

```mermaid
flowchart TD
    A["置 SENT 事务提交后（afterCommit）<br/>PushDeliveryPublisher 投事件"] --> B["MQ: central.message.delivered<br/>exchange: central.message.delivered.exchange"]
    B --> C["MessageDeliveredListener 消费<br/>按 eventId 幂等去重（Redis setnx，TTL 24h）"]
    C --> D["PushSendManager 取目标<br/>按 messageId 分页读收件人<br/>HUB_MSG_TR_MESSAGE_USER.USER_ID 即 account_id"]
    D --> E["反查设备<br/>HUB_PUSH_TD_DEVICE：ACCOUNT_ID IN (...) AND STATUS = 1"]
    E --> F["切片 1000/批 → 限速 → 失败重试（3 次）"]
    F --> G["JPushClient → POST api.jpush.cn/v3/push<br/>Authorization: Basic base64(appKey:masterSecret)"]
    G --> H["APNs（iOS）/ 厂商通道（Android）"]
    H --> I["用户手机通知栏<br/>点击按 messageId / extParam 跳转"]
    F --> J["落 HUB_PUSH_TF_PUSH_RECORD（按批）<br/>更新 HUB_PUSH_TF_PUSH_TASK 统计（存 PAYLOAD 供补偿重投）"]
```

> 要点：定时消息**创建时不推、到期置 SENT 才推**；乐观锁保证同一消息不会被并发重复发送；推送链路与立即发送完全复用（含 `BY_MESSAGE` 事件、幂等、设备反查、切片、重试、补偿），两者只有"何时置 SENT"不同。定时精度由 30 秒轮询决定，实际发送与 `scheduledTime` 偏差一般 ≤1 分钟。

### 5.9 验收要点

- [ ] 三个触发点都调同一个 `publishAfterCommit`，没有第四处
- [ ] 事务回滚时**没有**事件发出（构造一个抛异常的用例验证）
- [ ] 定时消息在"到期置 SENT"时才推，创建时不推
- [ ] 乐观锁失败的并发场景下，只有抢到的那次发推送
- [ ] `USER_ID` 与 `ACCOUNT_ID` 不同的测试数据能正确命中设备
- [ ] MQ 重投同一事件，设备只收到一次

---

## 6. 需求 2.3：退出登录与登录过期的解绑

### 6.1 需求原文与三层防线

> **需求 2.3：退出登录或者登录过期，解绑推送关系。**

"退出登录"和"登录过期"在服务端是两件完全不同的事：前者有明确事件（用户点了退出），后者**没有任何事件**。所以解绑必须分层，不能指望一个钩子包打天下：

| 层 | 触发 | 覆盖 | 可靠性 | 做法 |
|---|---|---|---|---|
| **L1 客户端主动** | 用户点退出 | 正常登出 | 最高 | APP 调 `POST /api/push/device/unbind`，带 registrationId |
| **L2 服务端事件** | 登出、机构禁用（**不含被动校验失败与 token 过期**） | 弱网下 unbind 未发出、机构停用/删除 | 中 | 两类事件两个键：`LOGOUT` 按 `registrationId`、`ORG_KICKED` 按 `ORG_ID` 批量（见 §6.3） |
| **L3 行数治理** | 定时 | 不解绑，只清"已解绑超期"的行 + 出疑似清单 + 算三态标签 | — | **不判失效、不改 `STATUS`**（不采购 VIP，拿不到设备信号，见 §6.6） |

必须先认清这条能力边界：**真正的解绑来源只有 L1 和 L2**。L3 已经不算一条解绑防线——它不产生任何 `STATUS=0`。因此"强杀、卸载、token 过期"这几类在服务端**确实解不掉**，只能靠客户端按 uid 过滤（C4）+ 厂商 255 天不活跃兜住。这不是设计偷懒，是没有厂商设备信号时的唯一正确取舍（§6.6 给了四条理由）。

### 6.2 L1：客户端主动解绑

```
用户点"退出登录"
   → APP 先调 POST /api/push/device/unbind（带当前 registrationId）
   → 再调登出接口清会话
```

顺序很重要：**先解绑再登出**。反过来的话 token 已失效，解绑请求会被网关拦掉，只能等 L2 补救（L3 不会替你清）。

接口入参 `registrationId` **必填**（客户端在 bind 成功时缓存）。若确实取不到，服务端**只记录、不置 `STATUS=0`**——**不得**退回按 `tokenHash` 或 `accountId` 批量置 0（理由见 §6.3：`is-share` 下同账号多设备共用同一 token）。（v2：改脱钩留池——按 rid 清归属列、`STATUS` 保持 1；缺 rid 只记录的红线不变）

### 6.3 L2：会话失效事件

user 服务在会话失效分支投一条 MQ，hub 消费后解绑。规格沿用现有 `MqBizEnum` 的派生规则：

| 项 | 值 |
|---|---|
| 枚举 | `PUSH_SESSION_INVALID("central.push.session.invalid")` |
| 交换机 / 队列 / 路由键 | `central.push.session.invalid.exchange` / `.queue` / `central.push.session.invalid` |
| 生产者 | `central-service-user` |
| 消费者 | `central-service-hub` 新增 listener |
| 消息体 | **分两类事件，载荷不同**（见下表），不共用同一个结构 |
| 去重 | 按 `eventId` 幂等 |

事件分两类，因为**它们的解绑键根本不是同一个东西**：

| 事件 | 触发点 | 载荷 | 解绑键 |
|---|---|---|---|
| `LOGOUT` | `LoginManager.logout()` | `accountId`、`registrationId`（**必有**，APP 登出请求传入）、`tokenHash`（可空，user 侧用 `StpUtil.getTokenValue()` 现算） | `WHERE REGISTRATION_ID = ?` |
| `ORG_KICKED` | `OrgDisabledSessionManager.kick()` 结束时 | `orgId`、`orgCode`、`deleted`、`eventId` | `WHERE ORG_ID = ? AND STATUS = 1` |

**为什么踢人不带 rid**：`OrgSessionKickListener` 收到的消息体里**只有 `orgId` / `orgCode` / `deleted`**，没有任何账号、token 或设备标识；真正"被踢的是谁"是在 `OrgDisabledSessionManager.kick()` 内部按 `orgId` 查账号、再按 `userId` 遍历会话才得到的。让 user 侧把这批 token 逐个展开成消息，等于把一次"按机构全断"拆成几百上千条 MQ——既没必要，也没收益。

**为什么按 `ORG_ID` 批量置 0 不算"一把删"**（v2：批量置 0 改为批量脱钩留池，清归属列、`STATUS` 保持 1）：机构被禁用/删除时，该机构下**所有账号**都不该再收消息，这是业务语义本身，不是猜测。设备表冗余 `ORG_ID` 的硬用途就在这里——它让 hub 不必访问账号表（hub 虽依赖 `central-common-user-dao`，但仓库内只有 javadoc 引用、无实际查询，数据源归属也未确认），一条 `WHERE ORG_ID=?` 就够。

**MQ 拓扑与监听容器照抄现有先例**：生产端 `AccountDeletedMqPublisherConfig` + `AccountDeletedMqSender`（只声明交换机、`TransactionSynchronization` 做 afterCommit、消息 `PERSISTENT`、失败只记日志不回滚主流程）；消费端 `OrgSessionKickMqConfig`（`MANUAL` ack、`prefetch=1`、`missingQueuesFatal=false`）。

**通道已定：走 MQ，不再考虑 Feign 直调。** 理由见 §2.2——那个方向要么加 `central-internal-hub` 依赖（红线 9），要么新建共享 DTO jar（红线 14），两条都不通。因此本节讨论的是"MQ 怎么挂得最轻"，而不是"要不要用 MQ"。

#### 挂钩点：五个位置只挂两个

| 位置 | 是否挂钩 | 说明 |
|---|---|---|
| `LoginManager.logout():1569` | ✅ 挂 | 主动登出。**唯一"用户明确表达不想再收"的信号**，价值最高 |
| `OrgDisabledSessionManager.kick()`（踢人链路，**挂在 kick 结束时而非 listener 里**） | ✅ 挂 | 被踢 / 机构禁用。用户不会点登出，L1 完全覆盖不到，这是**唯一的越权兜底**（离职、停用账号仍能收到推送属事故）。注意挂点是 `kick()` 方法末尾（此处才已确认"确实踢了"，前面对 `org.status` 有闸门判断），**不是** `OrgSessionKickListener`——listener 只负责解包与 ack |
| `LoginManager.checkToken():1593` 的 `loginId == null` 分支 | ❌ **不挂** | 网关**每个请求**都会走到，且此时已取不到 `accountId`、只剩 `tokenValue`；过期后客户端重试会放大成消息噪声。它想覆盖的场景已被 L1（客户端解绑）与 L2（登出/踢人）覆盖；卸载与过期本期本就不清理（§6.6） |
| `LoginManager.refreshAccessToken():458` | ❌ **不挂** | 只调 `ssoAppSessionRefresher.refreshCurrentSession()`，失败即抛 `SESSION_INVALID`，**自身不清会话、不留失效事实** |
| `LoginManager.onlineValidate():1621` | ❌ **不挂** | App 的 20052 不清本地会话（见下）；Web 端**根本不绑推送设备**，Web 会话失效与"这台手机该不该收"无关 |

**只挂两个低频高价值事件的直接好处**：MQ 消息量从"每次请求一条"降到"每次登出/踢人一条"，量级是每天几百条，**因此不需要任何生产端去重**（Redis `SETNX`、本地缓存都不必），消费端 `eventId` 幂等足够。

> 若后续产品要求"被动过期也立刻解绑"，再单独评估：那时才需要给 `checkToken` 分支加短窗去重（`SETNX push:unbind:dedup:{tokenHash}`，TTL 10 分钟），且**不能用本地缓存**——多实例下每个实例都会放行一次。

#### 必须避开的陷阱：App 的 20052 不是"失效"

`onlineValidate()` 的注释写明：App 上 SSO 访问票据失效时**不清本地会话**，返回 20052，由冷启动换票接口处理。也就是说：

- 20052 只代表"SSO 访问票据过期"，本地 `pmph_token` 仍然有效；
- **不能**在这个分支发解绑事件，否则用户每次票据过期都被摘掉推送，换票成功又要重绑，来回抖动。

> Web 端票据失效（20050）确实会清本地会话，但 **Web 端不绑推送设备**——它清的是浏览器会话，与"这台手机是否该收推送"无关，所以也不挂。**只有 App 的会话结束才与推送解绑有关**，而 App 的会话结束只有两个入口：主动登出、被踢。

#### 精确解绑：不能按 `accountId` 一把删，也不能只按 `TOKEN_HASH` 删

**按 `accountId` 删是错的**：一个账号多台设备，A 手机退出登录如果按 accountId 全删，B 手机的推送会被一起干掉——用户第二天发现平板收不到通知，且完全不知道为什么。

**只按 `TOKEN_HASH` 删同样不成立**。sa-token 的 `is-share` 默认为 `true`（hub 侧就显式写了 `is-share: true`），而仓库里 App 各登录入口都没有按设备调 `setDevice`（全仓仅 `StressSessionImportManager:209` 用过一次）。这意味着**同一账号在两台设备登录，拿到的是同一个 token 值 → 同一个 `TOKEN_HASH`**，按 hash 更新会命中两行，退化成"一把删"。

> 这条前提必须实测：用同一账号在 A/B 两台设备登录，比对响应里的 token 是否相同；或查 Nacos `central-service-user.yaml` 的 `sa-token.is-share`。**确认之前一律按"可能相同"设计。**

因此解绑条件固定为 **`REGISTRATION_ID` 优先**（v2：改脱钩留池——"解绑"动作 = 按 rid 清归属列、`STATUS` 保持 1，下表"解绑该行"均按此口径）：

| 顺序 | 命中条件 | 动作 |
|---|---|---|
| 1 | `TOKEN_HASH` **且** `REGISTRATION_ID` 同时命中 | 解绑该行 |
| 2 | `REGISTRATION_ID` 命中、`TOKEN_HASH` 不匹配（token 已轮换） | 仍解绑该行——rid 才是设备身份，hash 只是同一时刻的辅助线索 |
| 3 | `REGISTRATION_ID` 缺失 | **只记录事件、不置 `STATUS=0`**，等用户下次 bind 修正；本期 L3 不会替你清理（v2：同口径，只记录、不脱钩） |

**三条批量 SQL 的判决不同，不能一概而论**：

| SQL | 判决 | 理由 |
|---|---|---|
| `WHERE TOKEN_HASH=?` | ❌ 禁止 | `is-share=true` 下同账号多设备共用同一 token，等于一把删 |
| `WHERE ACCOUNT_ID=?` | ❌ 禁止 | 一个账号多台设备，退登一台不该干掉其他 |
| `WHERE ORG_ID=?` | ✅ **允许，且是唯一正确解** | 机构被禁用/删除时，**该机构下所有账号的所有设备都不该收**，这是业务语义本身 |

三者的区别是"这个动作是否与用户意图一致"：前两个把"一台设备的退出"放大成"全账号退出"，是误伤；第三个把"机构停用"对应到"该机构全部设备停用"，是精确。

对应地，**`registrationId` 必须是 `LOGOUT` 事件的必填字段**，来源是 APP 登出接口新增的入参；缺失时只能走上表第 3 行，**绝不降级成按 hash 或 accountId 批量删**。`ORG_KICKED` 事件则不需要 rid——它按 `ORG_ID` 解。

### 6.4 登录过期：为什么服务端不会通知任何人

sa-token 的会话就是 Redis 里的键 + TTL，到期被 Redis 直接删掉，**没有任何回调**。所以"过期即解绑"写不成一个监听器，只能在三条路里选：

| 路径 | 触发时机 | 能拿到的解绑依据 | 可靠性 | 成本 |
|---|---|---|---|---|
| **A 惰性校验** | 过期 token **又被使用**时（`checkToken` → `getLoginIdByToken` 返回 null） | 入参 `tokenValue` → 算 hash | 差 | 零成本，改一个分支 |
| **B Redis 过期订阅** | 键到期瞬间（`__keyevent@*__:expired`） | 键名含 tokenValue → 算 hash | 中 | 需运维开 `notify-keyspace-events Ex` |
| **C 定时清理** | 固定周期 | **无任何设备信号**（不采购 VIP），只能看到"绑了但从未推通" | ❌ 本期不成立：出不了"该解绑谁"的结论 | — |

**A 在 App 场景基本是空转**：token 过期后客户端通常直接换票或跳登录页，**旧 token 不会再出现在任何请求里**，失效分支压根不触发。它只能覆盖"客户端还拿旧 token 轮询"的场景，不能当过期的解绑主方案——这一条最容易被误当成主方案。

**B 是唯一能"到期即解绑"的机制**，但代价要认清：Redis keyevent 是 fire-and-forget，订阅端重启、网络抖动、集群迁移都会丢；键名格式还属于 sa-token 内部实现（`satoken:*` 一类），框架升级可能变。而且**丢掉的没有兜底了**——C 在本期不成立（见上表），只能靠客户端 uid 过滤（§6.6）。

#### 过期分支只有 tokenHash 可用，但它不足以单独解绑

`getLoginIdByToken(tokenValue)` 返回 null 时，**拿不到 accountId**——登录态本身已经不存在了。此时唯一还能定位绑定的依据是 **token 的哈希**。

这就是 §4.3 里 `TOKEN_HASH` 必须存在的根本原因：如果只存 `ACCOUNT_ID`，过期路径连"缩小候选集"都做不到。

但要注意它的**能力边界**：`TOKEN_HASH` 在 `is-share=true` 下不唯一（同账号多设备共用同一 token 值），所以它只能缩小候选集，**不能单独作为解绑条件**。真正的解绑键仍是 `REGISTRATION_ID`（§6.3）——这也是 L2 消息必须带 rid 的原因。

### 6.5 更根本的问题：过期到底该不该解绑

推送绑定是**设备维度**，会话是**登录维度**，两者不等价：

- 用户 30 天没打开 App（`appSessionTimeoutDays=30`），token 早已过期。若过期即解绑，他第 31 天打开 App 之前**收不到任何推送**——而重新登录时绑定本来就会 upsert 刷新。
- 设备换了人用（换账号登录）跟 token 过期无关，由 `REGISTRATION_ID` 唯一键覆盖。

建议口径：

| 场景 | 处置 | 理由 |
|---|---|---|
| 主动登出 | **立即解绑** | 用户明确表达"这台设备不该再收" |
| 被踢下线 / 机构禁用 | **立即解绑** | 权限已变，继续推属于越权 |
| 换账号登录同一设备 | **覆盖绑定**（upsert），不解绑 | 设备仍该收，只是换了归属 |
| token 自然过期 | **不立即解绑，也不做清理**（L3 只做行数治理） | 避免"静默期收不到通知"；换人登录的场景由客户端按 uid 过滤（§6.6、#16） |
| 强杀 / 卸载 / 无网 | **不清理**（无设备信号） | 客户端发不出请求；旧 rid 靠客户端 uid 过滤 + 厂商 255 天兜底（§6.6） |

若业务坚持"过期即解绑"，就必须上 B（Redis 订阅）+ C 兜底。收益是把过期设备提前剔出名单，代价是引入运维配置依赖、且活跃用户可能漏推。**建议按上表执行，而不是按需求 2.3 的字面理解**——这是需要产品拍板的一处。

### 6.6 L3：为什么"兜底清理"改成了"行数治理"

这是本方案里最容易被写成"能跑但会慢慢坏掉"的一处。把 `LAST_ACTIVE_TIME`（高频变化）直接当清理依据，会同时踩三个坑，第三个是致命的：

| 坑 | 现象 | 后果 |
|---|---|---|
| ① 写放大 | App 前台每分钟刷一次活跃时间，单设备单行被反复 UPDATE | 行锁争用、redo 增长；日志量与实际业务量脱钩 |
| ② 索引搬家 | 索引列被 UPDATE = 删除旧索引项 + 插入新索引项 | 百万设备日更百万次索引条目，为一个月跑一次的清理服务 |
| ③ **判据失真（致命）** | "一直活跃"被当成"绑定有效" | 见下 |

**③ 的具体形态——沉默死循环：**

```
用户装了 App 但很少打开，主要靠通知栏获知消息
   │
   ├─ 没打开 App → 不上报活跃 → LAST_ACTIVE_TIME 不再更新
   │
   └─ 90 天后被"活跃度清理"判定失效 → STATUS=0 → 不再给他推
          │
          └─ 更没理由打开 App → 永远不会再产生活跃信号 → 永久沉默
```

厂商按设备判定的"无效"是不会冤枉人的：它说无效，设备就真的收不到。可这个信号本期拿不到（VIP），那就**更不该**拿"用户 90 天没开 App"去替代它——那只能说明他不爱点图标，**不说明通知栏收不到**。**用"App 活跃度"代替"推送有效性"，是在惩罚只用通知不用 App 的用户。**

#### 先纠正一个错误假设：推送响应拿不到无效设备列表

`/v3/push` 的同步响应**只有 `sendno` + `msg_id`**，无效目标在服务端被**静默剔除**（报表里 `target` 的定义就是"经过有效性筛选后的目标设备数量"）。所以"靠推送回执逐条标记失效设备"这条路**走不通**；能逐设备判定的是设备侧接口，而那个接口属 VIP（见本节后半）。

#### 再纠正一个错误假设：`7002` 不是"本批全部无效"

早期版本把 `7002` 当成"本批 rid 全部失效"，并据此把整批设备置 `STATUS=0`。这个归因是错的，而且动作是危险的：

| 业务码 | 实际含义 | 正确处置 |
|---|---|---|
| `7002` | `registration_id` **不属于当前 appKey**——环境/配置错乱，或 rid 属于另一个应用 | **只告警**。绝不置失效 |
| `1011` | 目标不存在，或**超过 255 天不活跃** | 只记 `PART_INVALID` + 告警，不置失效 |

危害是单向的：灰度环境配错 appKey、或调用方串了 appKey，`7002` 会让**整批有效设备**被置 0。用户不会被通知，只会在某天发现"再也收不到任何消息"，且无任何线索可自查。**配置错误一次 = 一批用户永久失联**，这比漏推严重得多。

因此本方案定死：

1. `7002` / `1011` **只写入 `RECORD`，不写 `DEVICE`**；两者都告警（前者几乎总是配置问题，后者说明这批 rid 已全部推不出去）。
2. **本期没有任何自动判据能把设备置为失效。** 不采购 VIP 就拿不到设备状态接口（见下节），`STATUS=0` 只由 L1/L2 的明确行为产生。
3. **已实测（2026-12-02，我方测试极光应用，"audience 全部为伪造 rid"）**，返回码实测结论回填如下：
   - **格式合法但不存在的 rid**（hex 形态）→ `1011`（HTTP 400）：RECORD 记 `PART_INVALID` + `INVALID_COUNT=批内设备数` + `[PUSH-ALARM]` 告警，设备 `STATUS`/`LAST_PUSH_SUCCESS_TIME` 均不变——与上文保守口径**完全一致** ✓
   - **格式非法的 rid**（含中划线等非 hex 字符）→ `1003 invalid audience`（HTTP 400）：更早被参数校验拦截，RECORD 记 `FAIL` + `ERROR_CODE=1003`（走不进 7002/1011 的 `PART_INVALID` 分支）。联调排查时注意 1003 与 1011 的区别：前者是"rid 写错了"，后者是"rid 对但推不到"。
   - `7002`（rid 属于另一个 appKey）需两组极光应用才能构造，**本次未复现**，语义维持保守口径（告警、不置失效），待有第二组测试应用后补测。

#### 已定：不采购 VIP，所以"设备是否还有效"我们查不到

上一版把 `POST /v3/devices/status/` 当作设备失效的主判据（厂商按设备长连接算的 `last_online_time`；一次报 1000 个 rid，返回 `online` 与 `last_online_time`）。它和 `POST /v3/status/message`（单条消息的设备级状态）**都是 VIP 功能**，本期已明确不采购。

结论要先摆清：**没有 VIP，就没有任何"厂商判定的设备有效性"信号。** 剩下能拿到的只有三个，而且都不是设备信号：

| 还能拿到什么 | 来源 | 它能说明 | 它不能说明 |
|---|---|---|---|
| `1011`（目标不存在 / 超 255 天不活跃） | 推送响应 | 这一批 1000 个 rid **全部**推不出去 | 是哪几个、为什么 |
| `7002`（rid 不属于该 appKey） | 推送响应 | 配置/环境串了 | 与设备是否失效无关 |
| bind 这件事本身 | 客户端 | 这一刻 SDK 活着、拿到了 rid | 之后是否还有效 |

所以 L3 的职责必须改写：**从"判定失效"改成"不做失效判定"**。这不是妥协，下面四条理由说明在当前条件下它反而更安全。

#### 为什么"不清理"比"按时间清理"更安全

1. **时间不是有效性的代理。** 用户 90 天没打开 App，只说明他不爱点图标，不说明通知栏收不到（见本节开头的沉默死循环）。没有厂商信号时按时间清，等于**用自己的猜测去删用户的通道**。
2. **留着无效 rid 几乎不要钱。** 极光投递时对无效 rid 是**静默剔除**（`target` 的定义就是"经有效性筛选后的目标数"），不报错、不额外计费。留着的成本只是设备表多几行、单批里多几个 rid。
3. **厂商已经兜了最后一层。** 超过 255 天不活跃的设备，极光自己就不推（`1011`）。也就是说"永久保留无效 rid"不会造成无限打扰——最坏结果是我们名单里多算了几台机器，而不是用户多收几条垃圾通知。
4. **误杀不可逆，漏清可逆。** 一旦误置 `STATUS=0`，用户只有重新登录才会复活（§4.2）；而少清一条，下次 bind 就自动修正。两者代价不对称。

#### 因此 L3 只做两件事：行数治理 + 疑似清单

| 动作 | 做什么 | 条件 | 会不会影响推送 |
|---|---|---|---|
| **归档删除** | 物理删除已明确解绑且长期不用的行 | `STATUS=0 AND UNBIND_TIME < SYSDATE-365` | 不会（本来就是解绑状态） |
| **疑似无效清单** | 输出"绑了很久、一次都没推通"的设备，供人工核查 | `STATUS=1 AND BIND_TIME < SYSDATE-180 AND LAST_PUSH_SUCCESS_TIME IS NULL` | **不会**，只出清单，不改状态 |
| **码告警** | `1011` / `7002` 写 `RECORD` 并告警 | 每次推送 | 不会 |
| **按时间置失效** | —— | **不做** | —— |

清单用 `LAST_PUSH_SUCCESS_TIME IS NULL` 判定"从未推通"——这一列只在推送成功时写，从没成功过就一直是空，比"两个时间戳是否相等"更直接，也不受 bind 次数影响。

清单的价值在**发现系统性问题**，而不在逐个判死：如果某个机构名下几百台设备的 `LAST_PUSH_SUCCESS_TIME` **全部为空**，那更像是该机构的渠道/证书/包名配错了，而不是这几百个人同时卸载了 App。**这类问题靠人看一眼清单就能发现，靠机器自动置 0 只会把配置事故变成用户失联**（与本节的 `7002` 定论一致）。

#### 能不能用一个"有效期"字段代替清理？能，但它是"标签"而不是"开关"

一个自然的想法是：既然不能判死设备，那就加一列"最后证据时间 + 窗口"，写 `未解绑且窗口内 = 有效`，超窗就算失效。这个方向是对的——它把**写时判定**（置 `STATUS=0`，不可逆）换成了**读时判定**（查询时算，随时可改），风险小一个数量级。但要成立，必须先拆开一个被混在一起的信号。

`LAST_ACTIVE_TIME` 原先同时被 bind 和"推送成功"两处写入，这使它无法区分两种完全不同的失败：

| 信号 | 由谁产生 | 它说明 | 它不说明 |
|---|---|---|---|
| `LAST_ACTIVE_TIME` | 客户端 bind | App 装着、能启动 | 通知栏是否收得到 |
| `LAST_PUSH_SUCCESS_TIME` | 服务端推送成功 | 我们确实推到了这台设备 | 用户是否看了 |

两者都不能单独当判据：只用前者会退化成"必须打开 App 才算有效"（沉默死循环）；只用后者会让"从未被推过的设备"永远不达标。所以取**并集**，任一最近发生即算有证据：

```sql
-- 派生口径，不落库、不加 STATUS 值
VALID = STATUS = 1
    AND GREATEST(LAST_ACTIVE_TIME, NVL(LAST_PUSH_SUCCESS_TIME, BIND_TIME)) > SYSDATE - :window
```

`window` 建议 **180 天**：比极光自己的 255 天不活跃口径严一档（早于厂商发现，留出处置时间），又不至于把一年开两次 App 的正常用户扫掉。

#### 三态分级：不给 `STATUS` 加值，只做标签

| 分层 | 判据 | 定向推送 | 广播 | 报表 |
|---|---|---|---|---|
| 已解绑 | `STATUS = 0` | 不含 | 不含 | 不计入分母 |
| 活跃 | 窗口内 90 天有信号 | 含 | 含 | 正常 |
| 沉睡 | 90~180 天无信号 | **含** | 含 | 单独计数 |
| 疑似僵尸 | >180 天无信号 | **含（默认）** | 含，可按开关排除 | 单独计数 + 进清单 |

**为什么默认不过滤，即使已经有了这个判据。** 两种代价不对称：过滤错了，用户永久收不到消息且无法自查（他不知道自己被"有效期"摘掉了）；不过滤，只是设备表行数虚高、报表多算几行。前者不可逆，后者可逆。所以这个判据的第一用途是**让报表能自圆其说**——当极光报表的 `target` 与设备表行数差了好几万时，能立刻回答"差的是 180 天没有推送证据的那批"，而不是被人反复追问。

#### 若确实要用于剔除，只允许这四个约束同时成立

1. **只作用于广播**（全量推送，少推一台僵尸不损害任何具体的人）；定向推送**永不**按有效期过滤——那里的目标就是具体的人。
2. **可配置 + 默认关**（`push.broadcast.exclude-zombie=false`）。
3. **执行前显示影响面**：广播确认页必须显示"本次预计排除 N 台"，让操作者看到数字再点确认。
4. **产品签字**，并在验收里断言"低频用户的定向消息不受影响"。

#### 这个字段的写入代价（决定它能不能真的落地）

`LAST_PUSH_SUCCESS_TIME` 的回写必须成批、按天去重，否则一次 10 万设备的广播就是 10 万次单行 UPDATE：

```sql
-- 一批 1000 个 rid，一条语句完成；命中条件保证同一设备当天只更新一次
UPDATE HUB_PUSH_TD_DEVICE
   SET LAST_PUSH_SUCCESS_TIME = TRUNC(SYSDATE)
 WHERE REGISTRATION_ID IN (:batchOf1000)
   AND (LAST_PUSH_SUCCESS_TIME IS NULL OR LAST_PUSH_SUCCESS_TIME < TRUNC(SYSDATE));
```

三条实现约束：

1. **一条 SQL 一批**，不要在 Java 里循环 update（1000 次往返）；
2. **带 `TRUNC(SYSDATE)` 条件**，当天第二次推送命中 0 行，写放大被压到"每设备每天最多 1 次"；
3. **失败批次不回写**——只有落在成功批次里的设备才算"推通过"，`PART_INVALID` 批次一个都不写（否则僵尸 rid 会被永久打上"有效"标记，比不打标更糟）。

#### 三条防死循环的护栏

1. **时钟必须能被重置**：一次 bind 或一次推送成功都刷新时钟，所以卸载重装、换手机、久未使用后重新打开都能自己回来（复活路径仍是 §4.2 的 bind upsert）。
2. **不接受"因为过期所以不推，因为不推所以更过期"**：`LAST_PUSH_SUCCESS_TIME` 只由**尝试并成功**的推送刷新，而尝试的前提是该设备在 `STATUS=1`。因此"默认不过滤"是这个字段不会自己把自己锁死的前提——一旦开启广播排除，就必须接受"被排除的那批再也不会产生新证据"，只能靠客户端 bind 捞回。
3. **窗口是配置项，不写进 SQL 注释**：上线后按实际分布调（先取 180 天，观察"疑似僵尸"占比；若超过设备表 15%，说明窗口偏紧或推送覆盖不足）。

> 一句话：**有效期是给人和报表看的标签，不是给 SQL 用的过滤条件。** 把它当标签，能解决"名单为什么不干净"的疑问；把它当开关，就又把"误杀不可逆"请回来了。

#### 升级路径（将来若开通 VIP）

代码上留扩展点，但**不写任何"开关 + 空实现"**：

1. `PushProperties` 不设 `deviceStatusEnabled` 之类的开关——避免"开关存在但永远关着"的半成品；
2. 升级时只改 `PushDeviceArchiveJob` 的**清单判据来源**（把本地时间推断换成 `/v3/devices/status/`），表结构、绑定/解绑链路、任务与记录表全部不动；
3. 之所以把"疑似清单"设计成独立查询而不是直接改 `STATUS`，就是为了这次替换只动一个 Job。

> 一句话：**能问厂商的时候别自己猜；问不到厂商的时候，宁可不猜，也不要拿"用户多久没打开 App"冒充"设备是否还能收"。**

### 6.7 token 轮换带来的解绑失配

`pmph_token` 可能轮换，轮换后旧 `TOKEN_HASH` 与实际会话失配，L2 按 hash 匹配会失败。**具体触发端点**：修改密码（`/edit-weak-password`）、手机号强认证（`/edit-strong-certify`）都会重建会话、轮换 token；切换机构（`/select-login-org`）则改变机构上下文（`ORG_ID`/`ORG_CODE` 失配）。三者都要求 APP 在成功后重绑（见 `push-app-worklist.md` §4 时机矩阵），否则 hash/机构列会长期停留在旧值。

缓解：客户端冷启动/换票成功后**重新 bind 刷新 hash**；L2 匹配失败不报错，设备保留等下次 bind 修正（本期没有清理任务会替你扫）。按 §6.3 的"rid 优先"口径，**hash 失配本身不再导致解绑失败**——rid 命中即解绑，hash 只用于候选有多行时收窄范围。

**若 `bind` 时取不到 token（#17），这列会一直为空。这不是缺陷**：`LOGOUT` 靠 rid、`ORG_KICKED` 靠 orgId，解绑主链路不经过 hash；本节描述的"失配"只在 hash 有值时才是问题。因此**不要为了填这一列去改网关或加接口**——它已经降级为纯诊断字段。

### 6.8 验收要点

- [ ] App 退出登录后立即解绑，且不依赖 token 是否还有效（先解绑再登出）
- [ ] 同一账号两台设备，A 登出后 B 仍能收到推送
- [ ] 机构禁用触发 `ORG_KICKED`，该机构下**所有账号的所有设备**一次性置 0（`WHERE ORG_ID=?`），且**其他机构设备不受影响**
- [ ] 机构**没有被真正禁用**时（`kick()` 开头的 `org.status` 闸门拦住）**不发** `ORG_KICKED`——这是挂错位置最典型的后果
- [ ] 被动校验失败不触发任何事件（避免每请求一条消息）
- [ ] 20052 场景**不**触发解绑（构造票据过期用例）
- [ ] token 自然过期后**不产生任何解绑**，设备仍能收到推送（若该设备已换人，由客户端 uid 过滤丢弃）
- [ ] `STATUS=0` 的设备重新登录后恢复推送
- [ ] 归档任务**不会把任何 `STATUS=1` 的设备置 0**（本期无自动失效判据，只出疑似清单）
- [ ] 归档任务只删 `STATUS=0 且 UNBIND_TIME 超 365 天` 的行，不碰在绑设备
- [ ] 疑似清单能列出"`LAST_PUSH_SUCCESS_TIME IS NULL` 且绑定超 180 天"的设备，且**不改其 `STATUS`**
- [ ] 构造 `7002`（错 appKey 或伪造 rid）后，设备 `STATUS` **不发生任何变化**，只产生告警
- [ ] `1011` 同样不改变设备状态，只落 `PART_INVALID`
- [ ] 同一账号两台设备共用 token（`is-share` 用例），A 登出**不会**把 B 的设备置 0
- [ ] 登出请求缺失 `registrationId` 时，**不执行**任何批量解绑，只记录事件
- [ ] 构造一台"`LAST_PUSH_SUCCESS_TIME` 超 180 天且 `LAST_ACTIVE_TIME` 也超 180 天"的设备，**定向推送仍能命中它**（有效期只做标签，不过滤定向）
- [ ] 同一台设备，广播开启排除开关时被跳过、关闭时被包含；两种情况下 `STATUS` 均保持 1
- [ ] 该设备重新 bind 一次后，三态标签立即从"疑似僵尸"回到"活跃"（复活路径有效）

---

## 7. 三域消息接入：中枢 / 教育 / 商城

### 7.1 三域的真实形态

| 来源 | 接入方式 | 是否已入库中枢 | 关键约束（已核实） |
|---|---|---|---|
| **中枢** | 运营后台创建（草稿 → 提交审核 → 发送） | 是 | `CreateMessageManager.createDraft` / `submitDraftForAudit` |
| **教育** | 外部系统调 OpenAPI `POST /openapi/v1/message/outsiderCreate` | 是 | `OdysseyMsgCreateDTO.bizType` 注释即"教育专用"；落库并置 SENT |
| **商城** | **待接入**，复用同一 OpenAPI | 接入后为是 | `central-thirdparty-mall` 目前只有商品搜索 Feign，消息接口未到位 |

**关键结论：中枢与教育已经收敛到同一条"消息投递"链路**——落主表、展开收件人、置发送状态，三步在同一个事务内完成。所以推送不需要按来源分别对接，只需在**这条链路的统一出口**挂一个异步触发点。

> 各域接入契约与实例数据：教育见 `edu-message-integration.md`（含路径 A/B 实例数据、定时消息示例），商城见 `mall-message-integration.md`。本文档只讲推送域自身的设计。

### 7.2 简化：不为来源做分支，只为"发送状态"做分支

| 来源 | 接入方式 | 落库 | 触发分支 |
|---|---|---|---|
| 中枢 | 后台创建 → 提交审核 | `HUB_MSG_TF_MESSAGE` | `doSubmitDraftForAudit` 的"立即发送"分支（T2） |
| 教育 | OpenAPI `outsiderCreate` | 同上 | `doOdysseyCreateMessage` 的"立即发送"分支（T1） |
| 商城 | 复用同一 OpenAPI | 同上 | 同上（接入即触发） |

无论消息来自哪个系统，只要进入消息中心并置为 `SENT`，就走同一个触发点。商城接入时**推送侧一行代码不用改**——来源只影响消息列表的"来源"展示。

> 附带收益：教育侧如果不再自己维护推送，只需保证"消息进中枢"，两端职责一次性理清（见 §2.3）。

### 7.3 商城接入：三步，且比预想的省事

1. 在中枢「应用管理」注册一个应用（`appCode` 例如 `MALL`，`plantform` 填中文展示名），系统生成 SM2 密钥对，私钥交商城。
2. 商城调 `/hub/openapi/v1/message/outsiderCreate`，带四个签名头；**来源由 `X-App-Id` 头决定**，请求体不需要也不接受 `sourceSystem` 字段。
3. 在中枢配置字典 `MSG_BIZ_TYPE` 的业务分类项。

完整字段、签名算法、错误码、联调清单一律见 `mall-message-integration.md`，此处不重复。

### 7.4 来源与分类编码：一处必须纠正的事实

**`SOURCE_SYSTEM` 存的不是枚举 code，而是 `appCode` 字符串。**

| 维度 | 实际实现（已核实） | 说明 |
|---|---|---|
| 来源 | `HUB_MSG_TF_MESSAGE.SOURCE_SYSTEM` 存 `appCode`，值来自请求头 `X-App-Id` | 无请求上下文或头缺失时兜底 `HUB`（`CommonConstants.DEFAULT_HUBAAPP_CODE`） |
| 来源展示名 | 按 `SOURCE_SYSTEM` 关联 `HUB_PRJ_TD_APP.APP_CODE` 取 `PLANTFORM` | `MessageQueryManager` 多处 `leftJoin` |
| `MsgSourceSystemEnum` | **仅出现在注释中，从未参与赋值或校验** | 全仓无 `setSourceSystem(MsgSourceSystemEnum...)` 调用 |
| 消息类型 | `MsgTypeEnum`：`NOTICE(1)`、`SYSTEM(2)` | DTO 中 `msgType` 为 String，传 `"1"` / `"2"` |
| 业务分类 | 字典 `MSG_BIZ_TYPE`（`DictTypeConstants.MSG_BIZ_TYPE`） | 非枚举，可运营配置；未配置则 App 端分类名为空 |
| App 分类 | BFF `MessageCategoryEnum`：`COURSE`/`CLASS`/`HOMEWORK`/`ORDER`/`ACTIVITY`/`SYSTEM`/`OTHER` | **在待移除的 BFF 模块内** |

两条实现结论：

1. **商城接入不需要改任何枚举**，只需注册应用 + 配字典。这比"新增 `MALL(3)` 枚举"成本更低，但前提是 `plantform` 必须填对，否则 App 端来源显示为空。
2. 推送侧若要按来源做展示或灰度，应以 `SOURCE_SYSTEM`（appCode）为键，**不要**依赖 `MsgSourceSystemEnum`——它是个没有被写入的枚举，用它判断会得到 `null`。

`MsgSourceSystemEnum` 建议后续清理：要么真正启用，要么删除。否则下一个读代码的人一定会在它身上踩坑。

推送侧分类：不直接依赖 BFF 枚举包。在 hub `enums` 下定义 `PushCategoryEnum`，取值语义与 BFF `MessageCategoryEnum` **同一套 code**，类注释写明对齐关系；待 BFF 下线后由 hub 唯一持有。

---

## 8. 数据模型

### 8.1 三张表的分工

一句话：**`TD` 表记“谁能收”，`TF_TASK` 记“这次推到哪一步”，`TF_RECORD` 记“每一批结果如何”**。前两者是可变的“状态”，第三者只增不改的“流水”。

> **三张表的完整建表语句**（DDL，含唯一键/索引/注释，Oracle）：`script/sql/push-ddl.sql`。测试验证步骤见 `push-test-verification.md`。

| 表 | 回答的问题 | 数据性质 | 一条消息产生几行 | 生命周期 |
|---|---|---|---|---|
| `HUB_PUSH_TD_DEVICE` | 这台设备归谁、还能不能收 | 长期**状态**，跨消息存在 | 0 行（只被读） | 与设备同寿；失效后保留 1 年 |
| `HUB_PUSH_TF_PUSH_TASK` | 这条消息推到哪一步了 | 单次**进度**，每条消息一份 | 1 行 | 1 年 |
| `HUB_PUSH_TF_PUSH_RECORD` | 每一批实际发生了什么 | 单次**凭证**，每批一份 | 约 100 行（10 万设备 ÷ 1000） | 热表 90 天 + 归档 |

关键区别：**DEVICE 是“世界的状态”，TASK/RECORD 是“发生过的动作”**。前者被反复 upsert，后者只增不改。混成一张表必然二选一地坏掉——要么更新游标把审计记录覆盖掉，要么只插不改导致进度推不动。

#### 在流程中的位置

```
① APP 登录后 bind
        │  upsert（覆盖归属 / 刷新 TOKEN_HASH / 复活 STATUS）
        ▼
   HUB_PUSH_TD_DEVICE            ← 全局唯一一份“设备名录”
        ▲
        │ ③ 反查（ACCOUNT_ID → REGISTRATION_ID）
        │
② 消息置 SENT ──► HUB_PUSH_TF_PUSH_TASK (INIT) ──► MQ          ← 定向链路
②' /admin/push/broadcast ──► HUB_PUSH_TF_PUSH_TASK (BROADCAST)   ← 广播链路（纯推送，不经 MQ）
                        │  ④ 每批发送
                        ├──► HUB_PUSH_TF_PUSH_RECORD（每批 1 行）
                        └──► UPDATE 统计 / 状态 / CURSOR_ID
```

**DEVICE 不在 TASK 的下游。** 它是侧面的维度表，运行时按 `ACCOUNT_ID` 关联，两者之间不建外键。由此带来一个必须知道的结果：设备换了账号，历史任务不会因设备表变化而失真；反过来，清理设备也不会连带删掉任务。

#### 三张表各自承载什么

**`HUB_PUSH_TD_DEVICE`：设备名录（唯一跨消息的表）**

| 类别 | 承载内容 | 用途 |
|---|---|---|
| 设备身份 | `REGISTRATION_ID`（唯一键）、`DEVICE_ID`、`PLATFORM`、`APP_CODE`、`APP_VERSION` | rid 是投递地址；`APP_CODE` 由服务端 `appId` 映射，不取客户端入参 |
| 归属关系 | `ACCOUNT_ID`（绑定主体）、`USER_ID`、`ORG_ID`/`ORG_CODE` | 需求 2.2 定向反查的入口；`ORG_ID` 还是机构踢人时批量解绑的唯一依据（§6.3） |
| 有效性 | `TOKEN_HASH`、`STATUS`、`BIND_TIME`/`UNBIND_TIME`、`LAST_ACTIVE_TIME`、`LAST_PUSH_SUCCESS_TIME` | `TOKEN_HASH` 是会话失效时唯一能定位到记录的线索；`STATUS` 必须可复活；两个时间戳只做三态标签，不置失效（§6.6） |

为什么必须独立：极光只知道某个 rid 是否存在，**不知道它属于谁**。“账号 → 设备”这层映射所有厂商都要求业务自建，这张表就是需求 2.2 的地基。字段定义见 §4.3。

**`HUB_PUSH_TF_PUSH_TASK`：一次推送的作业单**

| 类别 | 承载内容 | 用途 |
|---|---|---|
| 意图快照 | `MESSAGE_ID`、`SOURCE_SYSTEM`、`MSG_TYPE`/`BIZ_TYPE`、`TITLE`、`TASK_TYPE`、`OPERATOR_ID/NAME` | 消息被删或撤回后仍能回答“当时推了什么、谁推的”；`TITLE` 存快照，不回读主表 |
| 执行进度 | `STATUS`、`TOTAL/SUCCESS/FAIL_COUNT`、`CURSOR_ID`、`START_TIME`/`END_TIME` | `CURSOR_ID` 是广播唯一可靠的断点续发载体；统计是运营看板的唯一数据源 |

**`HUB_PUSH_TF_PUSH_RECORD`：每批一张回单**

| 类别 | 承载内容 | 用途 |
|---|---|---|
| 批次定位 | `TASK_ID` + `BATCH_NO` | 兼作幂等键，续发时防重复推同一批 |
| 投递凭证 | `DEVICE_COUNT`、`SENDNO`、`VENDOR_MSG_ID` | 唯一能把“我们的批次”和“极光的 msg_id”对上的字段 |
| 结果 | `STATUS`、`INVALID_COUNT`、`ERROR_CODE`/`ERROR_MSG`、`SEND_TIME` | `INVALID_COUNT` 记录厂商判定本批无效的目标数（`7002`/`1011`）；**仅作凭证，不驱动设备置失效** |

两条硬规则：

- **只插不改。** 重试失败批次时新增一行 `BATCH_NO` 递增的记录，不把原行改成成功——否则“这批到底失败过没有”永远查不清，真实失败率也算不出来。
- **明细不落这张表。** 逐设备失败明细进 Redis 短期集合或独立明细表；塞进主记录表，一次广播就把这张小表放大 1000 倍。

#### 写入特征对比（这决定了为什么必须分表）

| 维度 | DEVICE | TASK | RECORD |
|---|---|---|---|
| 写模式 | upsert（按 rid 覆盖） | insert 1 行 + 多次 update | 只 insert |
| 写入者 | 客户端 bind/unbind、归档任务 | 推送消费者 | 推送消费者 |
| 10 万设备广播的实际写入 | **0 行**（只读） | 1 行 + 约 100 次更新 | 约 100 行 |
| 主要读者 | 编排层反查、归档任务 | 运营看板、排障 | 排障、对账 |
| 增长驱动 | 设备数 | 消息数 | 消息数 × 批次数 |

#### 三张表都不存什么（最易误解处）

- **不存消息正文。** 正文在 `HUB_MSG_TF_MESSAGE`，事件里带内容快照，推送侧不回读。
- **不存收件人清单。** 收件人在现有 `HUB_MSG_TR_MESSAGE_USER`，推送侧只读、不复制一份。
- **不存逐设备投递结果。** `/v3/push` 只返回 `sendno` + `msg_id`，逐条状态拿不到，硬存只能是编的。
- **不存秒级活跃心跳。** `LAST_ACTIVE_TIME` / `LAST_PUSH_SUCCESS_TIME` 都是天精度，只服务于三态标签、看板与疑似清单；**没有任何时间判据会自动产生 `STATUS=0`**（不采购 VIP，§6.6）。

#### 实体关系

```
        HUB_MSG_TF_MESSAGE  (消息主表，现有)
                │ 1
                │ N
        HUB_MSG_TR_MESSAGE_USER  (收件人，现有)
                │ messageId
                ▼
   ┌─────────────────────────────────────┐
   │  HUB_PUSH_TF_PUSH_TASK  (新增)      │  一条消息 → 一个推送任务
   │  · message_id / source_system       │
   │  · cursor_id（广播断点）             │
   │  · total / success / fail_count     │
   └───────────────┬─────────────────────┘
                   │ 1 : N
                   ▼
   ┌─────────────────────────────────────┐
   │  HUB_PUSH_TF_PUSH_RECORD (新增)     │  每批一条
   │  · batch_no / sendno / vendor_msg_id│
   │  · status / error_code              │
   └─────────────────────────────────────┘

   ┌─────────────────────────────────────┐
   │  HUB_PUSH_TD_DEVICE (新增)          │  ACCOUNT_ID → REGISTRATION_ID
   │  · registration_id（唯一键）         │  字段见 §4.3
   │  · platform / app_code / token_hash │
   │  · status / last_active_time        │
   └─────────────────────────────────────┘
              ▲                │
              │ bind/unbind    │ 反查
           APP 客户端      推送编排层
```

命名沿用现有前缀体系：`TD` = 主数据，`TF` = 事务表；Oracle 标识符 ≤30 字符。实体与 Mapper 放 `central-common-hub-dao`。

### 8.2 推送任务表 `HUB_PUSH_TF_PUSH_TASK`

| 字段 | 类型 | 说明 |
|---|---|---|
| `ID` | NUMBER(19) | 主键 |
| `MESSAGE_ID` | NUMBER(19) | 关联消息（三域统一体现在这里） |
| `SOURCE_SYSTEM` | VARCHAR2(32) | 来源 `appCode`（不是枚举 code，见 §7.4） |
| `MSG_TYPE` / `BIZ_TYPE` | NUMBER(4) / VARCHAR2(32) | 消息类型、业务类型 |
| `TASK_TYPE` | VARCHAR2(16) | `EVENT`（投递触发）/ `BROADCAST`（纯推送） |
| `TITLE` | VARCHAR2(512) | 标题快照 |
| `STATUS` | VARCHAR2(16) | `INIT`/`RUNNING`/`SUCCESS`/`PART_FAIL`/`FAIL`/`CANCELLED` |
| `TOTAL_COUNT` / `SUCCESS_COUNT` / `FAIL_COUNT` | NUMBER(19) | 统计 |
| `CURSOR_ID` | NUMBER(19) | 广播断点游标 |
| `OPERATOR_ID` / `OPERATOR_NAME` | NUMBER(19) / VARCHAR2(64) | 操作人 |
| `START_TIME` / `END_TIME` | DATE | 执行时间窗 |

### 8.3 发送记录表 `HUB_PUSH_TF_PUSH_RECORD`（按批）

| 字段 | 类型 | 说明 |
|---|---|---|
| `ID` | NUMBER(19) | 主键 |
| `TASK_ID` | NUMBER(19) | 关联任务 |
| `BATCH_NO` | NUMBER(9) | 批次号 |
| `DEVICE_COUNT` | NUMBER(9) | 本批设备数 |
| `SENDNO` | NUMBER(19) | 传给极光的 `sendno`，与响应配对 |
| `VENDOR_MSG_ID` | VARCHAR2(64) | 极光 `msg_id` |
| `STATUS` | VARCHAR2(16) | `SUCCESS` / `FAIL` / `PART_INVALID` |
| `INVALID_COUNT` | NUMBER(9) | 厂商判定本批无效的目标数（`7002`/`1011`）；**仅统计，不驱动设备置失效**（见 §6.6） |
| `ERROR_CODE` / `ERROR_MSG` | VARCHAR2(32) / VARCHAR2(512) | 失败原因（含极光错误码） |
| `SEND_TIME` | DATE | 发送时间 |

**这张表只插入、不更新**：重试失败批次时新增一行 `BATCH_NO` 递增的记录，而不是把原行改成成功。否则"这批到底失败过没有"永远查不清。

失败明细（`registration_id` + 错误码）落 Redis 短期集合或独立明细表，不塞进主记录表。

### 8.4 三套状态机：分别改的是哪张表

三套状态**分落在三张表的三个字段上**，不是同一份数据的不同画法。图上每走一个箭头，对应一次具体的 `UPDATE`：

| 状态机 | 表.字段 | 类型 | 取值 | 由谁写 |
|---|---|---|---|---|
| 消息状态 | `HUB_MSG_TF_MESSAGE.SEND_STATUS` | `Integer` | 0/1/2/3 | 消息中心（**现有代码**，`SendStatusEnum`） |
| 推送任务状态 | `HUB_PUSH_TF_PUSH_TASK.STATUS` | `VARCHAR2(16)` | `INIT`…`CANCELLED` | 推送消费者（**新增**） |
| 发送记录状态 | `HUB_PUSH_TF_PUSH_RECORD.STATUS` | `VARCHAR2(16)` | `SUCCESS`/`FAIL`/`PART_INVALID` | 推送消费者（**新增**，只插不改） |

关系是 `1 MESSAGE → 1 TASK → k RECORD`。**推送侧对 `SEND_STATUS` 只读不写。**

#### ① 消息状态（现有，不改结构，只挂触发点）

| 状态 | code | 含义 | 现有写入位置 | 触发推送 |
|---|---|---|---|---|
| `DRAFT` | 0 | 草稿 | `ManipulateMessageManager:472 / :500` | 否 |
| `PENDING` | 1 | 待发送（定时） | `doSubmitDraftForAudit:191`、`doOdysseyCreateMessage:229` | 否，等到期 |
| `SENT` | 2 | 已发送 | `doSubmitDraftForAudit:186`、`doOdysseyCreateMessage:226`、`ScheduledMessageService:41` | **是**（T1/T2/T3） |
| `WITHDRAWN` | 3 | 已撤回 | `MessageSendManager.withdraw:56` | 否 |

两点必须注意：

- **撤回不只改主表。** `withdraw()` 随后会批量把收件人表 `IS_WITHDRAWN` 置 1、写 `WITHDRAWN_TIME`（`MessageSendManager:65~73`）。这对推送没有影响（通知已到设备，收不回），但排障时两处都要看。
- **`SEND_STATUS` 没有"发送中/失败"。** `SendStatusEnum` 注释明确："排除了发送中、发送失败的中间/异常状态，主要用于消息列表的展示与筛选。"因此推送成败**不允许回写**——一写就会污染列表筛选口径（运营会在"已发送"里看到推送失败的消息）。

#### ② 推送任务状态（新增）

初始写入在 afterCommit（`INSERT ... STATUS='INIT'`），之后每次迁移都是 `UPDATE ... WHERE ID = ? AND STATUS = ?`（带旧状态做乐观校验，防重复消费并发迁移）。

**重试不能重复累加统计**（否则一次重试成功后 `SUCCESS_COUNT` 会把同一批设备算两遍，失败率也跟着失真）。口径固定为：

| 字段 | 记什么 | 重试时 |
|---|---|---|
| `TASK.SUCCESS_COUNT` / `FAIL_COUNT` | **首次尝试**的结果 | **不累加**；重试结果只进 `RECORD` |
| `RECORD` | **全部尝试**（每次重试新增 `BATCH_NO`） | 新增一行，不改原行 |
| `TASK.STATUS` | 以**最终**结果为准 | 重试成功后由 `PART_FAIL` / `FAIL` 迁回 `SUCCESS` |

也就是说：**"有多少设备推到了"看 TASK，"某一批试了几次、每次什么结果"看 RECORD。** 两个数字对不上是正常的，因为分母不同。

| 状态 | 含义 | 迁移条件 |
|---|---|---|
| `INIT` | 已创建，未开始 | 事件消费成功，插入时即为此值 |
| `RUNNING` | 发送中 | 开始切片发送 |
| `SUCCESS` | 全部成功 | 全部批次成功（含"无设备"的 0 发送） |
| `PART_FAIL` | 部分失败 | 存在失败批次但成功 > 0 |
| `FAIL` | 全部失败 | 三方不可用 / 鉴权失败 |
| `CANCELLED` | 人工终止 | 运营取消（P2，本期不实现） |

#### ③ 发送记录状态（新增，按批）

`SUCCESS` / `FAIL` / `PART_INVALID`。其中 `PART_INVALID` 用于"该批返回 `7002`（rid 不属于该 appKey）或 `1011`（目标不存在/超 255 天不活跃）"——推送响应**不返回逐条无效列表**，无法按单设备判定；**这两种码都不触发设备置失效**，只记 `ERROR_CODE` 并告警（告警通道与接收人见 §14 #23）。本期**没有**逐设备失效的判定任务（不采购 VIP，§6.6）。

### 8.5 写入顺序与事务边界

```
[消息中心事务] ─────────────────────────────────────────
  ① INSERT HUB_MSG_TF_MESSAGE
  ② INSERT HUB_MSG_TR_MESSAGE_USER（批量）
  ③ UPDATE HUB_MSG_TF_MESSAGE SET SEND_STATUS = SENT
  ── 提交 ──
                        │
[afterCommit]           ▼
  ④ INSERT HUB_PUSH_TF_PUSH_TASK (INIT)
  ⑤ 投递 MQ central.message.delivered
                        │
[推送消费者，独立事务]   ▼
  ⑥ 幂等校验（eventId）
  ⑦ SELECT 收件人（分页 500，USER_ID 即 account_id）→ SELECT 设备（STATUS=1）
  ⑧ UPDATE TASK → RUNNING
  ⑨ 每批：调极光 → INSERT RECORD
  ⑩ UPDATE TASK 统计 → SUCCESS / PART_FAIL
```

要点：

- ①~③ 是一个事务，**推送任何动作都不能塞进去**（长事务 + 事务内远程调用，README 与 `CreateMessageManager` 类注释均明确禁止）。
- ④ 在 afterCommit 内同步写本地库（快），⑤ 投 MQ 后即可返回。
- ⑥~⑩ 在消费线程的独立事务中，失败重试不影响消息本身。

### 8.6 生命周期与规模

| 表 | 增长来源 | 清理策略 |
|---|---|---|
| `HUB_PUSH_TD_DEVICE` | 设备绑定 | 解绑标记保留；物理清理按 `UNBIND_TIME` 超 1 年（不按时间判失效） |
| `HUB_PUSH_TF_PUSH_TASK` | 每条消息一个 | 保留 1 年 |
| `HUB_PUSH_TF_PUSH_RECORD` | 每批一条，**增长最快** | 热表 90 天，之后定时 `DELETE`（落地方式与分区切换阈值见 §14 #25） |

`HUB_PUSH_TF_PUSH_RECORD` 是唯一规模风险点：一次广播 × 10 万设备 = 100 条批次记录；**若按设备逐条落库就是 10 万条**。所以明确：**按批记录 + 失败明细**，不按设备逐条落主表。

---

## 9. 数据流转与形态变化

§8 回答"数据落在哪张表、什么时候写、留多久"；本章回答"同一条数据在链路上**换了哪些形态**、**哪些字段被谁改过**、**放大到多大数据量**"。评审时若只关心存储看 §8；若关心"推送为什么拿不到某个字段"，看本章。

### 9.1 端到端六段形态

一条**定向**通知，从生产方入参到设备通知栏，中间有 6 种完全不同的形态。**每一段只携带下一段需要的最小信息**，这是这条事件驱动链路能撑住大规模推送的前提。（广播不走此链路——它从 §3.3 的入口直达 S4 设备集合，不经 S0~S3。）

```
S0  生产入参（内存，请求体）
    OdysseyMsgCreateDTO / 后台创建表单
    title · content · msgType · bizType · 收件范围(orgNodeList/orgNodeUserList)
         │ 参数校验 → 事务开始
         ▼
S1  消息主表行  HUB_MSG_TF_MESSAGE            1 行
    ID=messageId · SEND_STATUS=SENT · SENT_COUNT=n
         │ 收件人展开（写扩散，同事务）
         ▼
S2  收件人行  HUB_MSG_TR_MESSAGE_USER         n 行（每收件人 1 行，粒度 USER_ID）
    MESSAGE_ID · USER_ID · IS_READ=0 · IS_WITHDRAWN=0
         │ 事务提交 → afterCommit 投递事件（只带指针，不带清单）
         ▼
S3  事件载荷  central.message.delivered       1 条
    eventId · messageId · sourceSystem · msgType · bizType · title · recipientCount
         │ 消费：按 messageId 分页读收件人 → 账号集合（USER_ID 列即 account_id）
         │      → 直接按 ACCOUNT_ID 反查设备（无换算）
         ▼
S4  设备集合  HUB_PUSH_TD_DEVICE              m 条（m ≥ 去重账号数）
    REGISTRATION_ID · PLATFORM · APP_CODE · STATUS=1
         │ 切片 1000 设备/批
         ▼
S5  推送报文  JPush POST /v3/push             k 批（k = ceil(m/1000)）
    platform · audience.registration_id · notification · options.sendno
         │ 同步回执
         ▼
S6  回执与回写  三张表各写各的
    RECORD（每批 1 行，含 msg_id）· TASK（统计与游标）
    · DEVICE（**本步不置失效**——7002/1011 只告警；成功设备按天条件回写 LAST_PUSH_SUCCESS_TIME）
```

各段的载体、标识与存活周期：

| 段 | 载体 | 关键标识 | 数据量 | 何时消失 |
|---|---|---|---|---|
| S0 | HTTP 请求体 | 无 | 随收件人数量增长（单次上限 1 万） | 请求结束即释放 |
| S1 | `HUB_MSG_TF_MESSAGE` | `messageId` | 1 行/消息 | 逻辑删除，长期保留 |
| S2 | `HUB_MSG_TR_MESSAGE_USER` | `messageId` | **n 行/消息（规模大头）** | 随消息保留 |
| S3 | RabbitMQ 消息 | `eventId` | 1 条/消息（**常量级**，与收件人数无关） | 消费确认后移除 |
| S4 | `HUB_PUSH_TD_DEVICE` | `registrationId` | 全局设备总量级，与单条消息无关 | 解绑置 0，1 年后物理清理 |
| S5 | HTTP 请求体 | `sendno` | k 个请求 | 不落库 |
| S6 | `HUB_PUSH_TF_PUSH_RECORD` / `_TASK` | `taskId` + `batchNo` | k 行 + 1 行 | 90 天 / 1 年 |

> 这张表解释了一个容易误判的点：**S3 的事件体大小是常量**，不会因为"发给 10 万人"而变大。收件人清单只以 `recipientCount` 计数形式出现，真正的清单在消费时回查 S2。

**S2 → S4 直接命中**（详见 §5.4 更正）：收件人表 `HUB_MSG_TR_MESSAGE_USER.USER_ID` 列实际存的是 account_id，设备表键为 `ACCOUNT_ID`，两者同键、直接反查即可，**无需经 `HUB_USR_TF_ACCOUNT` 换算**。

### 9.2 字段级映射：生产 → 存储 → 事件 → 推送

商城/教育接入后最常问的问题是"我传的字段最后出现在哪"。逐字段列清楚：

| 语义 | 生产入参 | 消息表列 | 事件字段 | JPush 位置 | 说明 |
|---|---|---|---|---|---|
| 标题 | `title` | `TITLE` | `title` | `notification.android.title`<br>`notification.ios.alert.title` | 通知栏标题，超长由系统截断 |
| 正文 | `content`（≤500 字） | `CONTENT` | `content` | `notification.android.alert`<br>`notification.ios.alert.body` | **只作通知栏摘要**，不是全文 |
| 消息类型 | `msgType`（"1"/"2"） | `MSG_TYPE` | `msgType` | `extras.msgType` | 决定 App 侧分类图标 |
| 业务分类 | `bizType` | `BIZ_TYPE`（字典 `MSG_BIZ_TYPE`） | `bizType` | `extras.bizType` | 字典未配置则 App 端分类名为空 |
| 来源 | **非入参**，取请求头 `X-App-Id` | `SOURCE_SYSTEM`（appCode） | `sourceSystem` | `extras.sourceSystem` | 见 §7.4 |
| 跳转指针 | — | `ID`（`messageId`） | `messageId` | `extras.messageId` | **最关键的一个字段**，见下方红线 |
| 收件范围 | `orgNodeList` / `orgNodeUserList` | 展开为 S2 的 n 行 | 仅 `recipientCount` 计数 | `audience.registration_id`（消费时反查） | 事件不携带清单 |
| 定时时间 | `scheduledTime` | `SCHEDULED_TIME` | **不携带**（到期才发事件） | `options.time_to_live` | 定时消息在 T3 才触发 |
| 发送方式 | `sendMethod` | `SEND_METHOD` | — | 影响 `platform` 取值 | — |

**红线：推送报文只带"指针 + 展示文案"，绝不带正文全文与附件。**

三条理由，任一条成立都足以否决"把全文塞进推送"：

1. APNs 单条 payload 上限 4KB，厂商通道更紧；带附件说明的消息必然超限，超限后**整条推送失败**，不是降级截断。
2. 附件、富文本、列表页无法经通知栏承载，App 点击后必须按 `messageId` 拉详情——既然一定要拉，通知里带全文就是纯冗余。
3. 内容撤回或修改后，通知栏文案会与真实内容不一致。以拉取结果为准，通知只当"引子"，才不会出现"点进去发现说的是另一件事"。

### 9.3 状态字段的变化矩阵

"变化"在数据层面就是字段被改写。这张表回答"谁在什么时候把哪个字段从什么改成了什么"——排障时按它对时间线，比翻日志快。

| 表.字段 | 初值 | 变化时机 | 由谁改 | 终值 |
|---|---|---|---|---|
| `MESSAGE.SEND_STATUS` | `DRAFT` | T1 / T2 / T3 立即发送 | 消息中心（现有三处） | `SENT` |
| | `DRAFT` | 定时消息创建 | 同上 | `PENDING` → 到期 `SENT` |
| | `SENT` | 运营撤回 | `MessageSendManager` | `WITHDRAWN` |
| `MESSAGE.SENT_COUNT` | 0 | 收件人展开完成 | 消息中心（既有，**非推送写入**） | = n |
| `MESSAGE.ACTUAL_SEND_TIME` | null | 置 `SENT` | 消息中心 | 当前时间 |
| `MESSAGE.READ_COUNT` | 0 | App 已读回执 | App 拉取链路（既有） | 递增 |
| `USER.IS_READ` | 0 | 用户点开详情 | App 拉取链路（既有） | 1 |
| `USER.IS_WITHDRAWN` | 0 | 消息撤回 | `MessageSendManager` | 1 |
| `TASK.STATUS` | `INIT` | 消费开始 → 结束 | 推送消费者 | `RUNNING` → `SUCCESS`/`PART_FAIL`/`FAIL` |
| `TASK.CURSOR_ID` | 0 | **每批发送后** | 推送消费者 | 本批最大 `DEVICE.ID` |
| `TASK.SUCCESS_COUNT` / `FAIL_COUNT` | 0 | 每批发送后累加 | 推送消费者 | 累计设备数 |
| `TASK.START_TIME` / `END_TIME` | null | 开始 / 结束 | 推送消费者 | 时间戳 |
| `RECORD.*` | — | 每批插入一行 | 推送消费者 | **只插不改** |
| `DEVICE.TOKEN_HASH` | 绑定时值 | 重新 bind / 换票 | App 主动调用 | 最新会话 hash |
| `DEVICE.LAST_ACTIVE_TIME` | 绑定时值 | bind upsert 时按天回写 | 服务端 | 天精度，客户端信号（§6.6） |
| `DEVICE.LAST_PUSH_SUCCESS_TIME` | `NULL` | 落在成功批次时按天回写 | 服务端 | 天精度，服务端确认推通的证据；从未成功则一直为 `NULL` |
| `DEVICE.STATUS` | 1 | ① L1 客户端解绑（按 rid，单行）② L2 `LOGOUT`（按 rid，单行）③ L2 `ORG_KICKED`（按 orgId，**整机构批量**） | **只有这三条**，没有机器判定的失效 | 0 |
| `DEVICE.UNBIND_TIME` | null | 置 0 的同时 | 同上 | 时间戳 |

两个实现提醒：

- **高频更新只有 `CURSOR_ID` 与两个计数字段**（每批一次）。别给这些表加触发器或逐字段审计——一次 10 万设备广播会产生上百次更新，审计日志会先爆。
- `RECORD` 是**追加型**表：重试失败批次新增 `BATCH_NO` 递增的行，而不是改原行。

### 9.4 四类"数据变化"与推送的关系

"数据变化就推送"是个危险的口径——真正该推的只有第一类。

| 变化类型 | 典型场景 | 是否产生推送 | 说明 |
|---|---|---|---|
| **新增可见内容** | 新公告、新作业、订单通知到达中枢 | ✅ 是 | 主链路，T1/T2/T3 |
| **业务对象状态变更** | 订单发货、作业批改完成、课程开课 | ✅ 是，但由**上游再发一条消息**触发 | 中枢不认识订单/作业对象，只认"消息"，不监听业务表 |
| **消息撤回** | 运营撤回已发消息 | ❌ 否 | 已到达设备的通知**无法收回**，只能置 `IS_WITHDRAWN=1`，App 拉取时过滤 |
| **会话失效** | 登出、被踢（**不含 token 过期**——过期在服务端不产生任何事件，见 §6.4） | ❌ 否 | 触发的是**解绑**（`STATUS=0`），不是推送；过期分支本期不解绑、也不清理（§6.5、§6.6） |

第三类值得单独强调：**撤回不是"反向推送"**。方案里不设计 `central.message.withdrawn` 事件去发"请忽略上一条"——那只会让用户收到两条通知。正确做法是让通知栏文案足够中性，真实状态以点开后拉取为准。

第四类容易被误当成推送场景：会话失效时用户已登出，此时再推"您已退出登录"属于打扰；正确动作是静默解绑。

### 9.5 异常路径下的数据痕迹

正常路径看 §8.5，这里只列**出问题时三张表分别留下什么**——这是线上排障主线。

| 场景 | 消息表 | 任务表 | 记录表 | 设备表 | 用户感知 |
|---|---|---|---|---|---|
| 事务回滚 | 无行 | **无任务**（事件在 afterCommit） | 无 | 无 | 无 |
| 提交后 MQ 投递失败 | `SENT` | `INIT` 残留 | 无 | 无 | 收不到，需补偿 |
| 消费异常重试 | `SENT` | `INIT` → `RUNNING` | 失败批次有行 | 无 | 延迟收到 |
| 部分批次失败 | `SENT` | `PART_FAIL` | 成功行 + 失败行 | 无 | 部分用户收不到 |
| 该批返回 `7002` / `1011` | `SENT` | `FAIL_COUNT` 增加 | `PART_INVALID` + 错误码 | **不变**（只告警 + 人工核查，**不自动置失效**） | `7002` 多为配置错，整批收不到，靠告警驱动修复 |
| 单个设备已失效（但未解绑） | `SENT` | 无变化 | 仍记 `SUCCESS` | **不会置 0**，最多进疑似清单（§6.6） | 长期保留，直到用户重装重绑或解绑 |
| 用户卸载但未清理 | `SENT` | 正常 | 可能 `SUCCESS` | 待清理置 0 | 无 |

**唯一需要补偿的状态是 `TASK.STATUS=INIT`**：事件投出去了但消费端没起来，任务会永久停在 INIT。补偿做法是定时扫描"`INIT` 且 `CREATE_TIME` 早于 5 分钟"的任务重新投递，幂等由 `eventId` 保证。

**不做反向补偿**：如果消息已 `SENT` 却完全查不到 `TASK`，说明事件根本没发出去（或 afterCommit 抛异常）。这种情况没有可靠的自动补救手段（无法区分"该发没发"和"本就不该发"），只做**日志告警**、人工核查。硬补会推出重复通知。

### 9.6 数据量的放大与收缩

| 对象 | 定向消息示例<br>（3 个账号、其中 1 个 2 台设备） | 全量广播示例<br>（10 万有效设备） |
|---|---|---|
| 消息主表 | 1 行 | 1 行（内容追溯快照） |
| 收件人行 | 3 行 | **0 行**（广播不展开收件人） |
| MQ 事件 | 1 条（大小不变） | **0 条**（广播不经事件，直接触发） |
| 推送任务 | 1 行 | 1 行 |
| 发送记录 | 1 行（1 批 4 台） | 100 行（100 批 × 1000） |
| 极光请求 | 1 次 | 100 次 |

三条结论，直接影响表设计：

1. **定向的规模大头是收件人表**（按人展开）；**广播不产生收件人行**——它直接扫设备表，写入只有"1 行任务 + 100 行记录"。
2. **事件体与受众规模无关**（恒 1 条）——这只适用于定向链路；广播不经事件，天然无此约束。
3. 设备数 m ≥ 去重账号数，**同账号多设备会放大请求量**。广播按设备扫而不是按账号扫，正是为避免"多设备账号被推多次或漏推"。

### 9.7 事务与一致性边界

| 边界 | 规则 | 违反后果 |
|---|---|---|
| 消息中心事务 vs 推送事务 | 严格分离 | 长事务 + 事务内远程调用，README 明令禁止 |
| 事件与事务 | `afterCommit` 后投递 | 事务回滚仍发推送 → 用户点进 404 |
| 事件载荷 | 只带指针字段 | 带 10 万账号清单 → 超 MQ 消息体上限，且与收件人表可能不一致 |
| 收件人集合读取 | **消费时**按 `messageId` 回查，分页 500 | 一次性 `IN` 上万账号使 SQL 长度与执行计划失控（>1000 的 `IN` 已由全局拦截器 `OracleInListSplitInnerInterceptor` 自动拆分；分页 500 只是既有批量惯例） |
| 收件人快照 | 在 `SENT` 时刻冻结，创建后不再追加 | 若允许追加，会推给不在列表里的人 |
| 顺序 | 先"消息可见"，后"推送可达" | 顺序反了会"收到通知但点进去还没有这条消息" |

最后一条是产品可感知的：`doOdysseyCreateMessage` 在同一事务内完成落库、展开收件人、置 `SENT`，所以事件必然在"用户能在列表里看到"之后才发出。这个窗口期（毫秒到秒级）内用户可能先刷到列表再收到通知，属于可接受；**反过来不可接受**。

---

## 10. 接口设计

统一 `RspDataEntity`（红线 15）；入参加 `jakarta` 校验；DO 不出 service（红线 12）。

### 10.1 portal（APP 调用，经网关鉴权）

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/api/push/device/register` | **（v2 新增）** 匿名入池/刷新。入参 `registrationId`（**必填**）、`deviceId`、`platform`、`appVersion`；**网关白名单免登录**，永不接受/写入账号字段，`data=null`（见 `push-refactor-design.md` §3.1） |
| POST | `/api/push/device/bind` | 绑定/刷新绑定。入参 `registrationId`、`deviceId`、`platform`、`appVersion`；账号与 appCode 从登录态取。**同时承担"复活"职责**：`STATUS=0` 重新 bind 必须置回 1（v2：语义收窄为账号关联，登录态鉴权与实现保持现状零改动） |
| POST | `/api/push/device/unbind` | 解绑。入参 `registrationId`（**必填**；缺失时只记录事件、不置 `STATUS=0`，见 §6.3）（v2：改脱钩留池——清归属列、`STATUS` 保持 1，**网关白名单免登录**，见 `push-refactor-design.md` §3.3） |

约束：`ACCOUNT_ID`、`APP_CODE`、`TOKEN_HASH` 全部服务端计算，客户端传的同名字段一律忽略。

### 10.2 admin（运营后台）

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/admin/push/broadcast` | **广播主入口**（纯推送，不展开收件人）。内部建一条消息记录用于追溯；默认圈人 = `STATUS = 1` 全部，**不含有效期过滤**（§6.6）；如需排除疑似僵尸，走配置开关并在确认页显示"预计排除 N 台" |
| POST | `/admin/push/send` | 定向推送（按账号列表） |
| GET | `/admin/push/task/page` | 任务列表与统计 |
| GET | `/admin/push/record/page` | 发送明细（排障） |
| GET | `/admin/push/device/page` | 设备绑定查询 |

权限：`broadcast` 属最高危操作，必须单独授权并二次确认；其余按只读/操作两档（§14 #24）。

### 10.3 internal（其他业务服务 Feign）

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/internal/push/send-by-accounts` | 入参 `accountIds`、`title`、`content`、`bizType`、`bizId`、`extParam`、`idempotentKey` |
| POST | `/internal/push/recipients/page` | 供推送编排分页解析收件人（若不让推送侧直连收件人表） |

契约放 `central-thirdparty/central-internal-hub`（`PushFeignClient` + Req/Resp），**不新建共享 DTO jar**（红线 14）。

**internal 接口必须内网隔离或调用方校验**，否则任何能访问网关的服务都能给全量用户发通知。

> ⚠️ **仓库内目前没有任何代码级鉴权机制**：现有 `InternalMessageController`（`/internal/message`）同样没有 token 校验；`X-Internal-Token` 只用于 admin-guard 的权限回源，不是 internal 接口的通行证。也就是说 `/internal/**` 的隔离**完全依赖 Nacos 路由不对外暴露**——这是运维约定，不是代码约束。
>
> 因此上线 `/internal/push/**` 之前必须先确认两件事：① 该路由是否只在内网命名空间注册，或干脆不经网关、走 K8s Service 内网直调；② 是否需要给 internal 接口补调用方凭据（如 `X-Service-Token` + 服务白名单）。**没确认之前不要上线这条路由**——它等价于对外开放一个"给全量用户推送任意内容"的能力。

---

## 11. 极光能力映射与限制

| 我们的能力 | 极光对应 | 限制 |
|---|---|---|
| 定向推送 | `audience.registration_id` | 单次 ≤1000 |
| 全量广播 | 遍历绑定设备后分批 | 规避 `audience: all` 的 10 次/天 |
| 备选广播 | 服务端打 tag 后按 `tag` 推 | tag 单次 ≤20，需评估设备 API 配额 |
| 去重/追踪 | `options.sendno` | 非 0 int，原样返回。**同一批次重试必须复用同一 `sendno`**（极光按它去重，`time_to_live` 内不重复下发）；生成规则见 §14 #22 |
| 离线保留 | `options.time_to_live` | 默认 86400 秒；**普通套餐最长 3 天**、VIP 10 天。若产品要求更长的离线可达，需先改套餐（§14 #26） |
| iOS 环境 | `options.apns_production` | 仅 iOS；不指定默认生产（注意测试包） |
| iOS 通知覆盖 | `options.apns_collapse_id` | ≤64 字节 |
| 点击跳转 | `notification.extras` | 后端透传 `route` / `page` / `bizId` |
| **推送响应能拿到什么** | `sendno` + `msg_id` | **不返回**逐条无效设备；`7002` 表示 rid 不属于该 appKey（配置错），`1011` 表示目标不存在或超 255 天不活跃。故不可靠响做逐设备失效判定 |
| 厂商侧的"不活跃"口径 | — | 超过 **255 天**不活跃的设备被排除在推送目标之外，对应业务码 **`1011`**（`7002` 是 appKey 不匹配，两者不可混用）。**这正是我们不必自建"时间清理"的理由**——最后一层筛选由厂商完成（§6.6） |
| 平台参数 | `platform` | 单应用覆盖双端，固定传 `all`；只有"仅推 Android/iOS"的运营场景才拆开传。**不需要按平台分批**（§5.4） |

认证：`POST https://api.jpush.cn/v3/push`，`Authorization: Basic base64(appKey:masterSecret)`，仅 HTTPS/HTTP2。

密钥：`appKey` / `masterSecret` 放 Nacos 加密配置，**不得进代码库**（红线 20/21）。**本期三域共用一个 App，只有一套 `appKey`/`masterSecret`**（一个极光应用同时覆盖 iOS/Android），配置按"单 appKey"设计即可；若未来拆成多应用，再引入 `appCode → appKey` 映射，届时推送必须按应用分组（§5.4）。

---

## 12. 错误码规划

现状：已用至 `23532`，且段注释存在重叠（APP 版本 `23500~23529` 与直播 `23500~23559` 都从 23500 起）。推送建议占用 **`23560 ~ 23589`**。

| 码 | 含义 |
|---|---|
| 23560 | 推送注册 ID 不能为空 |
| 23561 | 推送平台不支持 |
| 23562 | 设备绑定关系不存在 |
| 23563 | 推送目标为空（无有效设备） |
| 23564 | 推送内容超长 |
| 23565 | 推送任务不存在 |
| 23566 | 推送任务状态不允许该操作 |
| 23567 | 推送发送失败（三方返回错误） |
| 23568 | 推送鉴权失败（appKey/masterSecret 无效） |
| 23569 | 推送频率超限（极光 2008 等） |
| 23570 | 消息来源系统未配置推送通道 |

> 极光 `7002`（rid 不属于该 appKey）映射为 `23568`，**必须打告警**——它几乎总是配置事故；两者都不得触发设备置失效（§6.6）。

---

## 13. 非功能设计

### 13.1 容量与性能（估算，需真实数据校准）

| 项 | 公式 / 假设 |
|---|---|
| 单批上限 | 极光 1000 条/次；DB 查询分片 500（既有批量惯例；>1000 的 `IN` 已由全局拦截器拆分，不靠分片规避 `ORA-01795`） |
| 定向批次数 | `ceil(设备数 / 1000)` |
| 广播耗时 | `ceil(设备数 / 1000) / QPS`；10 万设备、5 QPS ≈ 20 批、约 4 秒纯调用 |
| 设备表规模 | 约"活跃账号数 × 1.2" |
| 记录表增长 | **按批记录**；按设备落库即最大风险点 |

> 用户量级达百万时需重新评估：改用 tag 广播、文件推送，或独立推送服务。**规模假设需产品给出注册量与 DAU 后修订。**

### 13.2 可靠性

| 场景 | 处理 |
|---|---|
| 极光超时 / 5xx | 有限次重试（指数退避），超限记 `FAIL` |
| MQ 重投 | `eventId` 幂等 |
| 服务重启 | 广播靠 `CURSOR_ID` 续发；`RUNNING` 任务由定时任务接管 |
| 极光整体不可用 | 熔断降级：只落记录，不影响消息投递 |
| 重复推送 | `sourceSystem + messageId + accountId` 幂等 |

### 13.3 安全

- `registrationId` 属设备标识，日志脱敏（红线 19）。
- `masterSecret` 仅存在于 Nacos 加密配置与服务内存。
- internal 接口需内网隔离 / 调用方校验。
- 绑定接口不接受客户端传入 `accountId`。

### 13.4 可观测性

- 指标：任务数、批次数、成功/失败/无效数、极光错误码分布、平均耗时。
- 日志：`messageId` / `taskId` 贯穿 publisher → MQ → 消费者 → 三方客户端。
- 排障：`/admin/push/record/page` 按任务/账号/注册 ID 过滤。

---

## 14. 待决策项

> 本轮已拍板四项，从待决表移出（保留记录，避免后来者重复论证）：

| 已定 | 结论 | 落在 |
|---|---|---|
| 应用数量 | **单应用、单 `appKey`**，iOS/Android 同属一个极光应用；推送不按应用、不按平台分组 | §4.3、§5.4、§11 |
| 极光套餐 | **不采购 VIP**，`/v3/devices/status/`、`/v3/status/message` 一律不用 → 设备失效无自动判据 | §6.6 |
| 解绑通道 | **MQ**（`central.push.session.invalid`），不用 Feign 直调 | §2.2、§6.3 |
| 广播形态 | **纯推送**：`/admin/push/broadcast` 直接触发、扫设备表，不展开收件人、不经 MQ 事件 | §3.3、§9.6、§10.2 |

以下仍待定：

| # | 问题 | 影响 | 建议 |
|---|---|---|---|
| 1 | 广播受众口径：全部有效绑定 vs 近 N 天活跃 | 圈人范围与发送量 | 全部有效绑定（`STATUS=1`），活跃度只用于清理不用于圈人 |
| 2 | 推送是否与站内信合流（作为通道） | 是否要第二套后台与幂等 | 合流，本方案已按合流设计 |
| 3 | **将来若拆成多个 App**（新端/新品牌独立发布） | 配置结构与客户端实例数；拆分后混批推送必然返回 `7002` | 本期不需要（已定单应用）；真拆时按 `appCode` 分组建配置、逐组用各自 `appKey` 推（§5.4） |
| 4 | 商城接入的时间与方式 | 影响 P2 排期，不影响核心链路 | 复用同一 OpenAPI + 注册 `appCode`；详见对接文档 |
| 5 | 是否需要送达/点击回执 | 是否对接极光 Report API | 本期不做，仅存 `msg_id` 备查 |
| 6 | **纯推送是否需要** —— **已定：广播走纯推送** | 若运营还要求"全量站内信 + 推送"双通道，需消息中心支持"全量"范围类型（现有 `MsgSendScopeTypeEnum` 只有 1/2/3） | 本期不做全量站内信；确需时给枚举加 `BY_ALL(4)` 并纳入改动点，另议 |
| 7 | 失败批次明细是否入库 | 记录表规模 | 明细落 Redis，主表只存计数 |
| 8 | 教育侧是否仍有独立推送通道 | 双通道会造成同一事件双通知 | 需与教育方确认后择一（§2.3） |
| 9 | 开放接口是否补幂等键 | 商城超时重试会产生重复消息与重复推送（`@Idempotent` 未挂该接口） | 建议支持 `X-Idempotent-Key`，成本低收益大 |
| 10 | 附件上传是否开放对外通道 | 商城带附件的场景当前完全走不通（上传接口在 `/admin/file/**`） | 本期纯文本，二期再评估 |
| 11 | **token 自然过期是否立即解绑** | 决定是否引入 Redis 过期订阅（运维开 `notify-keyspace-events`） | **建议不立即解绑**，本期也不做清理（§6.5、§6.6）；靠 C4 客户端过滤 |
| 12 | **是否需要"设备活跃"心跳接口** | 支持则设备表出现持续写入，且活跃度 ≠ 推送有效性 | **建议不做**；要看板就写 Redis（§6.6） |
| 13 | 疑似无效清单的时间窗取 90 还是 180 天 | 只影响清单里出现多少条，**不影响任何推送行为**（清单不置 0） | **建议 180 天**（与"从未推通"叠加后误报更少）；窗口是可调参数，不写死在 SQL 注释里 |
| 14 | **什么条件下重新评估采购 VIP**（`/v3/devices/status/`） | 决定设备失效判定何时能从"人工看清单"升级为"自动判据" | 本期已定不采购。触发条件（估算，待校准）：设备表 > 30 万行、或疑似清单每月新增 > 5000 条、或运营明确要求"必须自动清理僵尸设备" |
| 15 | **APP 登出/在线校验接口是否补 `registrationId` 入参** | 不补则 L2 无法精确定位设备，解绑只能降级为"只打标"，需求 2.3 在登出场景只能算半实现 | 需 APP 团队确认工作量；这是 §6.3 精确解绑与 §15.2 E 的前置条件 |
| 16 | **APP 侧 C4（按本地 uid 过滤）的落地细节** | **已定为必须做**——后端不做设备失效判定，这是"过期/卸载后不串号"的唯一防线；实现细节未定（冷启动、未登录、丢弃埋点） | 见 `push-app-change-note.md` C4：payload 带 `userId`/`messageId`，不匹配静默丢弃并埋点 `push_discard_mismatch` |
| 17 | **hub 能否读到 `pmph_token` 请求头** —— **已决定不阻塞，按"读不到"设计** | 只影响 `TOKEN_HASH` 这一列能否在有 `bind` 时写入。**不影响解绑主链路**：`LOGOUT` 靠 rid（APP 传）、`ORG_KICKED` 靠 orgId，两者都不需要 hash | `TOKEN_HASH` 定为**可空、纯诊断列**；上线前 10 分钟顺手验一次（临时 header 日志或绕过网关直调），为空就保持空，**不改设计、不补代码** |
| 18 | **L2 消费端放 hub 还是 `central-service-mq-consumer`** —— **已定：放 hub** | 两边的真实后果见下表。表结构与接口不受影响，只影响代码落位 | 选 hub，理由与"将来怎么搬走"见下表 |

**落位对比（基于仓库实际状态，不靠惯例推断）**：

| 维度 | 放 `central-service-hub` | 放 `central-service-mq-consumer` |
|---|---|---|
| 模块现状 | 有 `job` 包 + `@EnableScheduling` + 3 个 `@Scheduled`；有 amqp 但**只发不收**（`HubOperationLogMqSender`），无 `listener` 包 | 有 5 个 listener、双数据源（user + zshub）、已依赖 `central-common-hub-dao`、已有 Feign；**无** `@EnableScheduling` |
| 能否承载重型逻辑 | 可以 | **可以**——`OrgResourceFanoutManager` 520 行，含事务、整体重试、多表写入、Feign 调用、幂等设计。"只能放轻量"的旧判断是错的 |
| TASK 状态机写者 | **单写者**（建 `INIT`、推进状态、补偿重投全在 hub） | **双写者**（hub 建 `INIT` 并接 admin 广播入口，mq-consumer 推进状态）→ 排障要跨服务对日志 |
| `DEVICE` 写者 | 集中（bind/unbind/kick 解绑/`LAST_PUSH_SUCCESS_TIME` 回写） | 分散（hub 负责绑定与解绑，mq-consumer 负责成功回写）→ 跨服务写同一张表的不同列 |
| 补偿 / 归档 Job | 与发送同进程，直接读 TASK，无需跨服务协调 | 要么给该模块**首次**引入 `@EnableScheduling`，要么 Job 留 hub 读别人写的 TASK |
| ack 语义 | 可自由选择：推送是"分钟级长任务"，与 hub 现有"HTTP 请求"语义不冲突 | **与既有契约冲突**：现有 5 个 listener 都是"消息即工作单元、秒级完成、ack 后结束"。ack 前跑完 → 一条 10 万设备广播会占住一个消费者数分钟；ack 后异步跑 → 重启丢任务，只能靠 TASK 补偿，而补偿在另一个服务 |
| 扩缩容 | 随 API 流量扩，推送高峰无法单独加副本 | **可独立扩缩容**（大促时只加消费副本） |
| 隔离性 | 发送（外部 HTTP + 限速线程）与 API 共享 JVM，需独立线程池 | 物理隔离，广播不抢 API 线程 |

**结论：放 hub。** 决定性的是 **ack 语义**与 **TASK 状态机单写者**这两条——前者决定"会不会把一条广播变成队列阻塞"，后者决定"出问题时能不能只在一个服务的日志里查清"。隔离与扩缩容的诉求，用 hub 内**独立线程池 + 独立队列**（不走共享容器）即可获得八成效果。

**将来要搬走时成本很低**：消费端与 hub 之间只通过 `HUB_PUSH_TF_PUSH_TASK` 表通信，把 `PushMessageListener` + `PushSendExecutor` 整体搬到 mq-consumer、再补一个 `@EnableScheduling` 即可，表结构、接口、绑定解绑链路一律不动。**这也是"先放 hub 不算押注"的原因**——边界从一开始就是按"可搬运"划的。
| 19 | **商城 `accountId` 如何映射到中枢账号** —— **已定：等商城，不阻塞本期** | 商城接入的第一道门槛；映射不通则需求 2.2 对商城完全失效（不知道推给谁） | 本期不动映射方案、**不为"将来可能要映射"提前加外部 ID 列**（映射方式未定时加列必然改错）。对接文档保持现状，商城就绪后走 P2-1 |
| 20 | **"有效期"窗口取多少天，是否允许用于广播剔除** | 窗口只影响三态标签与报表；**一旦允许剔除广播，就变成"漏推"开关**，且被剔除的设备不再产生新证据 | 建议窗口 **180 天**、**默认不剔除**（只做标签）；若要剔除，须满足 §6.6 的四条约束并产品签字 |
| 21 | **极光返回码必须在我方环境实测一次**（`7002` / `1011` 语义，尤其"audience 全部为伪造 rid"时返回哪个码） | 决定 `PART_INVALID` 的判定与告警阈值；本文这两条语义来自社区与返回码表，**未经我方环境验证** | 联调用例：构造一批全伪造 rid 调 `/v3/push`，把返回码与 `error.message` 原文回填 §6.6 |
| 22 | **`sendno` 的生成规则** | 极光用 `sendno` 做通知去重：`time_to_live` 内相同 `sendno` 重复提交**不会重复下发**。若用随机数，重试会给用户推两遍 | 建议 `hash(taskId, batchNo)` 取非 0 整型，**同一批次重试复用同一 `sendno`** → 重试天然幂等（§11） |
| 23 | **`7002` / `1011` 告警发到哪、谁接** | 本期设备失效没有自动判据，`7002`（配置错）与"整批 1011"是唯一的早期信号；没人接等于没告警 | 需定通道（邮件/企微/监控平台）与值班接收人；建议 `7002` 单独走"配置事故"通道，与普通推送失败区分 |
| 24 | **5 个 admin 接口的权限点**（尤其 `broadcast`） | 广播 = 给全量用户发通知，属最高危操作；无权限码则任何后台账号都能触发 | 建议 `broadcast` 单独授权 + 二次确认；其余接口按只读/操作两档 |
| 25 | **记录表的归档落地方式**（定时 `DELETE` vs 表分区） | `RECORD` 按"消息数 × 批次数"增长，是增长最快的表；只写"热表 90 天 + 归档"没有落地方式，上线三个月后会紧急处理 | 先按定时 `DELETE`（`SEND_TIME < SYSDATE-90`）+ 必要索引；日均批次 > 5 万时再评估分区 |
| 26 | **普通套餐离线保留上限 3 天是否可接受** | `time_to_live` 普通套餐最长 3 天、VIP 10 天（§11）；若产品提"关机 7 天也要收到"，**该需求在当前套餐下直接不成立**，且与设备清理无关 | 需产品确认；默认 `time_to_live=86400`（1 天）不受影响，但上限必须提前告知 |

---

## 15. 实施拆分（待批准后执行）

### 15.1 阶段划分

| 阶段 | 内容 | 前置依赖 |
|---|---|---|
| P0-1 | `central-thirdparty-push` 模块：配置、客户端、错误码映射 | 极光账号与 appKey |
| P0-2 | 三张表 DDL + 实体 + Mapper | DBA 评审 |
| P0-3 | 绑定/解绑接口 + Manager（心跳不做，见 #12） | APP 客户端配合 |
| P0-4 | 投递事件：`MqBizEnum` 新增 + 三处触发点 + 消费者骨架 | 消息中心改造评审 |
| P0-5 | 定向推送编排（收件人解析（USER_ID 即 account_id）+ 设备反查 + 分批发送 + 记录） | P0-1/2/3/4 |
| P1-1 | 全量广播（游标续发 + 限速） | P0-5 |
| P1-2 | 会话失效 MQ 解绑（user 生产者 + hub 消费者） | P0-3 |
| P1-3 | 设备表行数治理 + 疑似清单 Job（**不置失效**）+ 记录归档 | P0-2 |
| P2-1 | 商城接入：注册 `appCode` + 配置 `MSG_BIZ_TYPE` + 联调 | **等商城侧排期**（#19）；映射方式未定前不动设备表结构 |
| P2-2 | 统计报表、机构/角色定向、用户偏好 | — |
| P3-1 | （仅当决定采购 VIP）设备状态接口接入：把疑似清单判据换成 `/v3/devices/status/` | 商务开通 + `JPushDeviceStatusClient` |

### 15.2 改动点清单（文件级）

**规模概览：新增约 38 个文件，修改 9 个现有文件**（不含 DDL 与仓库外的 Nacos 路由）。改动集中在 hub，user 服务碰 4 个文件（2 新增、2 修改）。

#### A. 新建三方模块 `central-thirdparty-push`（7 个文件）

| 文件 | 内容 |
|---|---|
| `pom.xml` | 依赖：`central-common-core`（JacksonUtils）、`spring-web`、`spring-boot-configuration-processor` |
| `push/PushProperties.java` | `central.push.jpush.*`：`appKey`、`masterSecret`、`apnsProduction`、`timeToLive`、`qpsLimit`、`connectTimeout`。**不设 `deviceStatusEnabled`**——不采购 VIP，没有可选开关 |
| `push/JPushClient.java` | `POST /v3/push`，HTTP Basic，超时控制，错误码解析为 `PushClientException` |
| `push/JPushPushCommand.java` | 请求模型（platform / audience / notification / options） |
| `push/JPushPushResult.java` | `sendno` + `msg_id` + `error.code/message` |
| `push/PushClientException.java` | 带 vendor 错误码的运行时异常 |
| `push/config/JPushAutoConfiguration.java` | 按 `appKey` 是否为空决定是否装配（无配置不影响启动） |

注册三处：`central-thirdparty/pom.xml` 加 `<module>`；根 `pom.xml` 的 `dependencyManagement` 加版本声明；**`central-service-hub/pom.xml` 加依赖**（不要漏这条——hub 已经在依赖 `central-thirdparty-pkg` / `-liveroom` / `-yidun` / `-minio` 四个三方模块，再加一个 `-push` 属完全同构，不是破例）。

#### B. 数据层与公共件

| 文件 | 动作 | 内容 |
|---|---|---|
| `central-common-hub-dao/.../entity/HubPushTdDevice.java` | 新增 | 设备绑定（§4.3） |
| `central-common-hub-dao/.../entity/HubPushTfPushTask.java` | 新增 | 推送任务（§8.2） |
| `central-common-hub-dao/.../entity/HubPushTfPushRecord.java` | 新增 | 发送记录（§8.3） |
| `central-common-hub-dao/.../mapper/HubPush*Mapper.java` | 新增 ×3 | `BaseMapper` 即可，复杂查询用 Wrapper |
| `central-common-core/.../enums/MqBizEnum.java` | **修改（1 行 ×2）** | 加 `MESSAGE_DELIVERED` 与 `PUSH_SESSION_INVALID`；交换机/队列/路由/死信名由构造器派生，不要手写字符串 |
| `central-common-core/.../utils/TokenHashUtils.java` | 新增 | SHA-256，绑定侧与解绑侧必须同一实现，否则永远匹配不上 |
| `script/sql/push-ddl.sql` | 新增 | 3 张表 + 4 个索引（Oracle，标识符 ≤30 字符） |

#### C. hub 接口与编排（新增 18 个类）

| 文件 | 内容 |
|---|---|
| `controller/portal/PushDeviceController.java` | `bind` / `unbind`（不提供 heartbeat），身份从 `LoginUserContext` 取 |
| `controller/admin/AdminPushController.java` | `broadcast` / `send` / 任务与记录分页 |
| `controller/internal/InternalPushController.java` | `send-by-accounts`（供其他业务服务 Feign） |
| `manager/PushBindManager.java` | upsert 绑定、tokenHash 计算、换账号覆盖、复活 |
| `manager/PushDeliveryPublisher.java` | **afterCommit 投递事件**（照 `AccountDeletedMqSender` 的 `TransactionSynchronization` 写法） |
| `manager/PushSendManager.java` | 编排：解析收件人（USER_ID 即 account_id）→ 反查设备 → 切片 → 限速 → 重试 → 落记录；支持 BY_MESSAGE / BY_ACCOUNT 两种触发 |
| `service/IPushDeviceService.java` + `impl` | 设备查询 / 解绑标记 / 游标扫描 / 疑似清单查询 |
| `service/IPushTaskService.java` + `impl` | 任务状态迁移（带旧状态乐观校验） |
| `service/IPushRecordService.java` + `impl` | 批次记录写入 |
| `listener/MessageDeliveredListener.java` | **新建 `listener` 包**（hub 目前没有），MANUAL ack + 幂等 + 失败进死信。落位已定：**放 hub**，理由与代价见 §14 #18 |
| `listener/SessionInvalidListener.java` | 消费两类事件：`LOGOUT` 按 `registrationId` 解绑（`tokenHash` 仅辅助收窄，rid 缺失只记录不置 0）；`ORG_KICKED` 按 `ORG_ID` 批量解绑（语义正确，见 §6.3） |
| `config/PushMqConfig.java` | 拓扑声明 + 监听容器工厂（照 `OrgSessionKickMqConfig`：`MANUAL`、`prefetch=1`、`missingQueuesFatal=false`） |
| `enums/PushPlatformEnum.java` 等 ×4 | 平台、任务状态、记录状态、分类 |

#### D0. 修改现有文件总表（9 个，评审只看这一张）

**真正碰到既有业务逻辑的只有 6 个文件、6 处代码。** 另外 3 个是构建配置。

| # | 文件 | 性质 | 改几处 | 具体改什么 |
|---|---|---|---|---|
| 1 | `hub/manager/ManipulateMessageManager.java` | **业务逻辑** | 2 | `doOdysseyCreateMessage`（T1）、`doSubmitDraftForAudit`（T2）：置 `SENT` 后调 `PushDeliveryPublisher` |
| 2 | `hub/service/ScheduledMessageService.java` | **业务逻辑** | 1 | `processSingleMessage`（T3）：`updated == true` 才投递 |
| 3 | `user/manager/portal/LoginManager.java` | **业务逻辑** | 1 | `logout():1569` 发 `LOGOUT` 事件 |
| 4 | `user/manager/OrgDisabledSessionManager.java` | **业务逻辑** | 1 | `kick()` 末尾发 `ORG_KICKED` 事件 |
| 5 | `common-core/enums/MqBizEnum.java` | 枚举 | 2 行 | 加 `MESSAGE_DELIVERED` + `PUSH_SESSION_INVALID`，队列名由构造器派生 |
| 6 | `hub/enums/HubErrorCode.java` | 常量 | 1 段 | 新增 23560~23589（**按已用码值取号，别按注释**） |
| 7 | 根 `pom.xml` | 构建 | 1 | `dependencyManagement` 加版本声明 |
| 8 | `central-thirdparty/pom.xml` | 构建 | 1 | 加 `<module>` |
| 9 | `central-service-hub/pom.xml` | 构建 | 1 | 加 `central-thirdparty-push` 依赖 |

其余全部是**新增**（约 38 个文件），不改任何现有行为。这张表之外的文件**一个都不动**。

#### D. hub 现有文件改造

| 文件 | 改什么 | 注意 |
|---|---|---|
| `manager/ManipulateMessageManager.java` | T1（`doOdysseyCreateMessage`）、T2（`doSubmitDraftForAudit`）：置 `SENT` 后调 `PushDeliveryPublisher` | 只在 `SENT` 分支调一次，`PENDING` 分支不调 |
| `service/ScheduledMessageService.java` | T3（`processSingleMessage`）：`updated == true` 才发事件 | 乐观锁失败还发，等于绕过防重 |
| `enums/HubErrorCode.java` | 新增 23560~23589 段 | 段注释重叠（23500 起了两次），**按已用码值取号，别按注释** |
| `job/` 新增 2 个 Job | `PushDeviceArchiveJob`（只删 `STATUS=0 且 UNBIND_TIME 超 365 天` 的行 + 输出疑似清单 + 算三态标签，**不置失效**）、`PushTaskCompensateJob`（INIT 超时重投） | 参照既有 `@Scheduled` 写法；**注意多实例重复执行**（§16 #21） |

#### E. `central-service-user`（4 个文件，只发事件、不调 hub）

| 文件 | 动作 | 内容 |
|---|---|---|
| `mq/SessionInvalidMqSender.java` | 新增 | 照 `AccountDeletedMqSender`：afterCommit、PERSISTENT、失败只记日志不回滚 |
| `config/SessionInvalidMqPublisherConfig.java` | 新增 | 照 `AccountDeletedMqPublisherConfig`：只声明交换机 |
| `manager/portal/LoginManager.java` | 修改 1 处 | `logout():1569`。`checkToken():1593`、`onlineValidate():1621`、`refreshAccessToken():458` **均不挂**（理由见 §6.3：前者每请求必走且拿不到账号，中者 Web 不绑设备/App 20052 不清会话，后者不清会话） |
| `manager/OrgDisabledSessionManager.java` | 修改 1 处 | `kick()` 成功返回前发 `ORG_KICKED`（`orgId`/`orgCode`/`deleted`）。**不挂在 `OrgSessionKickListener`**：listener 只解包+ack，真正"踢了谁"在 `kick()` 内部；而且 `kick()` 开头有 `org.status != DISABLE` 的闸门，挂错位置会在"机构其实没被禁用"时误发 |

**不加 `central-internal-hub` 依赖**——那是基础服务反向依赖业务服务（红线 9）。

#### F. Feign 契约

| 文件 | 内容 |
|---|---|
| `central-internal-hub/.../PushFeignClient.java` | `@FeignClient` 指向 hub 的 `/internal/push/**` |
| `central-internal-hub/.../dto/PushSendByAccountsReq.java` + `Resp` | 请求/响应模型 |

#### G. 仓库外：Nacos 路由

网关路由不在仓库里（`application.yml` 只有 `spring.config.import: nacos:`），需在 Nacos 的 `central-gateway.yaml` 增加：

| 前缀 | 目标 | 备注 |
|---|---|---|
| `/api/push/**` | hub | 走登录鉴权 |
| `/admin/push/**` | hub | 后台鉴权 |
| `/internal/push/**` | hub | **必须内网隔离/白名单**，否则任何服务都能给全量用户发通知。当前仓库内 `/internal/**` 无代码级鉴权，隔离完全依赖 Nacos 路由（见 §10.3） |

### 15.3 明确"不改"的东西（评审先对齐这一条，能省一半争论）

| 对象 | 结论 | 原因 |
|---|---|---|
| `HUB_MSG_TF_MESSAGE` 表结构 | **不加 `PUSH_STATUS` 列** | 一加就回到"扫表找待推送"，与事件驱动自相矛盾 |
| `SendStatusEnum` | 不加"发送中/失败" | 注释明确只保留展示用终态；加了会污染列表筛选 |
| `MessageSendManager`（撤回） | 不改 | 撤回与推送无交互，已发通知收不回 |
| Gateway 代码 | 不改，只加 Nacos 路由 | 红线 4/11 |
| `central-bff-app` | 不新增接口 | README 已声明 BFF 移除 |
| `MsgSourceSystemEnum` | 不属本需求 | 建议单独清理，别混进推送改造 |

### 15.4 回归重点

多设备同账号、换账号同设备、收件人 `USER_ID`（即 account_id）直查设备命中、BY_MESSAGE 与 BY_ACCOUNT 两种触发、MQ 重投去重、定时消息到期触发、20052 不误解绑、极光不可用降级、误置 `STATUS=0` 后能被 bind 复活。

---

## 16. 风险清单

| # | 风险 | 等级 | 应对 |
|---|---|---|---|
| 1 | 触发点散落导致漏推（新增第四条发送路径） | **高** | 三处统一调同一 publisher；评审检查 |
| 2 | 事务未提交就发事件，回滚后误推 | **高** | 强制 `afterCommit`；禁止事务方法内直接投 MQ |
| 3 | `HUB_PUSH_TF_PUSH_RECORD` 按设备落库撑爆表 | 高 | 按批记录，明细落 Redis |
| 4 | 按 `accountId` 全删导致多设备互相影响 | 高 | 按 `TOKEN_HASH` / `registrationId` 精确解绑 |
| 5 | Android 厂商通道未配置，离线送达率低 | 高 | 客户端/控制台工作，需与 App 团队对齐排期 |
| 6 | 用 `audience: all` 撞 10 次/天 | 中 | 已规避：分批遍历绑定表 |
| 7 | token 轮换使 L2 解绑失配 | 中 | 冷启动重绑刷新 hash；按 rid 优先解绑，hash 失配不阻断 |
| 8 | 设备表膨胀（本期不清理僵尸 rid，只做行数治理） | 中 | 唯一键 + 归档超期解绑行；清单人工核查 |
| 9 | 收件人解析造成大事务/长请求 | 中 | 分页 500 + 异步；禁止一次性 IN 全量账号 |
| 10 | README 与代码不一致（`central-common-mq` 标注"占位"但已有实现；BFF 存留但文档称已移除） | 低 | 以代码为准 |
| 11 | 错误码段注释重叠引发撞号 | 低 | 新增前逐一核对码值 |
| 12 | 开放接口无幂等，商城超时重试 → 重复消息 + 重复推送 | 高 | 调用方业务键 + 中枢补 `X-Idempotent-Key`（#9） |
| 13 | 开放接口无内容审核（易盾检测已注释），违规内容直达通知栏 | 中 | 内容责任下沉调用方；要兜底需恢复检测（会增加同步 RT） |
| 14 | 商城无法提供中枢 `accountId`，接入卡在"发给谁" | **高** | 对接前定映射方案，否则后续全部空转 |
| 15 | token 过期无任何事件，过期设备**不会被清理**（本期无自动判据） | 中 | 接受；靠客户端按 uid 过滤（#16）+ 厂商 255 天兜底（`1011`）；不可接受则引入 Redis 订阅（#11） |
| 16 | 把高频变化的活跃时间当清理判据 → 写放大 + 索引搬家 + **沉默死循环** | **高** | 活跃时间降为天精度、只用于看板；**不按时间清理**（§6.6） |
| 17 | 清理误杀后 `STATUS=0` 不可恢复，用户永久失联且无感知 | **高** | bind upsert 置回 1；归档只删已解绑超期行，**从不按时间置 0** |
| 18 | 误以为 `/v3/push` 响应返回无效 rid 列表，写出"逐设备置失效" | **高**（方案层） | 响应只有 `sendno`/`msg_id`；本期**没有**逐设备失效判据，只出疑似清单（§6.6） |
| 19 | 无 VIP 设备状态接口 → 僵尸 rid 长期留在名单，设备表虚高 | 中 | 接受：极光投递时静默剔除无效 rid，成本只是名单虚高与批次数略多；靠疑似清单人工核查（§6.6） |
| 20 | APP 登出/校验接口不补 `registrationId` → L2 只能"只打标"，需求 2.3 登出场景半实现 | **高** | 与 APP 团队定接口（#15）；缺失时**禁止**降级为按 hash/accountId 批量删 |
| 21 | 两个 Job（归档、INIT 补偿）多实例并发执行，重复扫描/重复投递 | 中 | 仓库未引入 ShedLock；用既有 CAS 思路（条件更新抢执行权）或把周期任务收敛到单实例 |

---

## 17. 附录

### 17.1 否决的替代路线

| 路线 | 否决原因 |
|---|---|
| 推送侧轮询消息表找"未推送" | 需新增 `PUSH_STATUS` 列污染消息表；扫表成本随量增长；时序倒挂 |
| 定时轮询教育侧未读数（`unread/categoryCount`） | 教育消息已入中枢表，无需绕回外部轮询；且只能推摘要 |
| 推送逻辑写在 `central-service-user` | 基础服务反向依赖业务服务（红线 9）；登录域混入通知域 |
| 在 `LoginManager` 内隐式绑定 | 拿不到 registrationId；8 条登录路径必漏改 |
| 用 Spring 本地 `@Async` 代替 MQ | 进程重启丢事件，而消息已是 SENT，永远补不回 |
| 三域各开一条推送链路 | 三套圈人、三套发送、三套记录，维护成本 ×3 |
| 新建共享 `central-api-push` jar 存 DTO | 违反红线 14 |
| 在 hub 内建 `thirdparty` 包写极光客户端 | 全仓 17 个三方模块、仅 2 个历史遗留的服务内 `thirdparty` 包，新能力不进服务内 |
| Gateway 加推送路由逻辑 | 违反红线 4/11（路由本就在 Nacos） |
| 用 `audience: all` 做广播 | 10 次/天 + 含无效设备 + 无法灰度（§3.2） |
| 自建"心跳活跃时间"做失效判定 | 心跳通 ≠ rid 有效；没有厂商设备信号时，自建判据只会制造"沉默死循环"（§6.6） |

### 17.2 附录 A：事实核对清单（评审可逐条验证）

| # | 事实 | 证据位置 |
|---|---|---|
| 1 | 教育消息经 OpenAPI 导入中枢，与中枢后台消息同表 | `hub/controller/openapi/MsgOpenApiController.java:55`；`OdysseyMsgCreateDTO.bizType` 注释"教育专用" |
| 2 | 导入时**同一事务内**完成：落主表 + 展开收件人 + 置 SENT/PENDING | `ManipulateMessageManager.doOdysseyCreateMessage` |
| 3 | 后台草稿提交同样在一个事务内完成"审核通过 + 置 SENT/PENDING" | `ManipulateMessageManager.doSubmitDraftForAudit` |
| 4 | 定时消息由 Job 扫描后逐条独立事务置 SENT，带乐观锁 | `MessageProcessManager.processDueMessages`、`ScheduledMessageService.processSingleMessage` |
| 5 | 收件人展开结果在 `HUB_MSG_TR_MESSAGE_USER`，`sentCount` 取自该表 count | `doOdysseyCreateMessage` 第 4.3 步 |
| 6 | 批量查询按 500 分片是既有惯例；`IN` 列表超 1000 已由全局拦截器 `OracleInListSplitInnerInterceptor` 自动拆分，**不需要业务代码再规避 `ORA-01795`** | `MessageProcessManager` 的 `BATCH_SIZE = 500`；`CentralMyBatisAutoConfiguration:30` 注册该拦截器 |
| 7 | 消息主表已有 `SOURCE_SYSTEM`、`MSG_TYPE`、`BIZ_TYPE`、`SEND_METHOD`、`SEND_STATUS`、`ACTUAL_SEND_TIME` | `HubMsgTfMessage` 字段 |
| 8 | 来源系统枚举**只有**中枢与教育，**没有商城** | `MsgSourceSystemEnum`：`HUB_BACKEND(1)`、`EDUCATION(2)` |
| 9 | 消息类型枚举：通知 / 系统 | `MsgTypeEnum`：`NOTICE(1)`、`SYSTEM(2)` |
| 10 | App 侧已有来源/分类枚举 | `central-bff-app/.../message/enums/MessageSourceEnum`、`MessageCategoryEnum`（**在待移除的 BFF 内**） |
| 11 | 商城模块只有商品搜索 Feign，无消息接口 | `central-thirdparty-mall`（`MallProductSearchFeignClient`） |
| 12 | `central-service-user` 的 pom **不含** `central-internal-hub`，含 `spring-boot-starter-amqp` | `central-service-user/pom.xml` |
| 13 | `central-service-hub` 已依赖 `central-internal-user`、`central-common-hub-dao`、amqp、openfeign | `central-service-hub/pom.xml` |
| 14 | hub 控制器路径前缀：`/api/`、`/admin/`、`/internal/`，另有 `/openapi/v1/` | `hub/controller/{portal,admin,internal,openapi}` |
| 15 | hub 已有 `@Scheduled` 与异步线程池先例 | `hub/job/`、`hub/config/LiveAsyncExecutorConfig` |
| 16 | `central-common-web` 已引入 `easy-gateway-context-spring-boot-starter`，hub 可直接读 `LoginUserContext` | `central-common-web/pom.xml` |
| 17 | `UserInfoDTO` 同时含 `accountId`（App 账号）与 `userId`（后台用户）、`appId` | `easy-gateway-auth-common-4.0.7.R1` 反编译确认 |
| 18 | 登出/校验/在线校验钩子位置（另：`refreshAccessToken():458` 只换票、不清会话，不可作为失效挂点） | `LoginManager.java:1569 / 1593 / 1621 / 458` |
| 19 | MQ 队列名由 `MqBizEnum` 派生，已有"会话踢下线"完整先例 | `common-core/enums/MqBizEnum.java`、`user/config/OrgSessionKickMqConfig.java` |
| 20 | 三方能力一律独立 Maven 模块（现有 17 个 `central-thirdparty-*`）；**仅 2 个历史遗留的服务内 `thirdparty` 包**（user / college），新能力不进服务内 | `central-thirdparty/`；`central-service/central-service-user/.../thirdparty`、`central-service-college/.../thirdparty` |
| 21 | 网关路由不在仓库内，由 Nacos 的 `central-gateway.yaml` 下发 | `central-gateway/.../application.yml` 仅 `spring.config.import: nacos:` |
| 22 | 错误码已用至 `23532`，且段注释重叠 | `hub/enums/HubErrorCode.java` |
| 23 | 极光广播（`audience: all`）限 **10 次/天**，超限 **2008**；`registration_id` 单次 **≤1000** | 极光 REST API v3 文档 |
| 24 | 收件人表**真实表名是 `HUB_MSG_TR_MESSAGE_USER`**（`ORG_USER` 只是类名，库中不存在） | `HubMsgTrMessageOrgUser` 的 `@TableName("HUB_MSG_TR_MESSAGE_USER")` |
| 25 | 收件人表 `HUB_MSG_TR_MESSAGE_USER.USER_ID` 列实际存的是 account_id，与设备表 `ACCOUNT_ID` 同键、直接反查（**原"须经账号表换算"已更正为无换算**，见 §5.4 更正） | `HubMsgTrMessageOrgUser.userId`；直接对 `HUB_PUSH_TD_DEVICE.ACCOUNT_ID` |
| 26 | **`/v3/push` 响应只有 `sendno` + `msg_id`，不返回逐条无效设备**；`target` 即"经有效性筛选后的目标数" | 极光 push / report 文档 |
| 27 | 设备级有效性只能查 `POST /v3/devices/status/` 与 `POST /v3/status/message`，**两者均为 VIP 功能**；本期不采购，故"设备是否还有效"**没有自动判据** | 极光 Device API / Report API 文档；采购决策见 §14 已定项 |
| 28 | 极光自身把"超过 **255 天**不活跃"的设备排除在推送目标外，对应业务码 **`1011`**；`7002` 表示 rid 不属于该 appKey（配置错，不是设备失效） | 极光 API 业务返回码表 + 社区问答；**联调时必须实测回填** |
| 29 | 机构踢人消息体**只有 `orgId` / `orgCode` / `deleted`**，无账号、token、设备标识；"踢了谁"是在 `OrgDisabledSessionManager.kick()` 内部按 orgId 查账号、再按 userId 遍历会话得出 | `user/listener/OrgSessionKickListener.java:41-51`（只解析三个字段）；`user/manager/OrgDisabledSessionManager.java:57-71`（按 orgId 取账号、逐 userId 踢） |
| 30 | `kick()` 开头有 `org.status != DISABLE` 闸门，**机构未真禁用时直接 return** | `OrgDisabledSessionManager.java:52-55` |
| 31 | `HubUsrTfAccount` 的 entity 与 mapper 在 `central-common-user-dao`；hub 的 pom 依赖了该模块，但仓库内**只有 javadoc 引用、无实际查询** | `common-user-dao/.../entity/HubUsrTfAccount.java`；`hub/pom.xml:52`；`hub/vo/UserSimpleVO.java:16`（仅 `@see`） |
| 32 | `central-service-mq-consumer` 已存在并被构建，依赖 `central-common-hub-dao` + 双数据源 + Feign，含 5 个 listener；其中 `OrgResourceFanoutManager` 520 行（含事务、整体重试、多表写、Feign 调用）——**"只能放轻量逻辑"的判断不成立**；该模块**无** `@EnableScheduling` | `central-service/pom.xml:24`；`mq-consumer/pom.xml`；`mq/manager/OrgResourceFanoutManager.java`；全模块 grep `@Scheduled` 无结果 |

> 说明：`central-bff` 仍存在于仓库，但 README 8.1 已声明"BFF 移除后，central-service 的 DTO 即为对外契约"，且模块清单不含 BFF。**新接口不进 BFF。**
