# APP 推送功能开发任务清单（Spec-Driven Development）

> **状态注（2026-12-03）**：一期任务已实施；**二期改造（v2，2026-12-03）任务见文末 R 章节，已实施完成**。正文中绑定/解绑语义、受众模式、网关白名单等 v1 口径的任务描述（T-05、T-13、T-14、T-18 等）**以文末 R 章节（v2）为准**。

| 项 | 内容 |
|---|---|
| 文档状态 | 草稿 / 待评审 |
| 编写日期 | 2026-12-02 |
| SDD 阶段 | **Tasks（任务拆解）**——上游 Spec 与 Plan 已就绪 |
| 上游依据 | `app-push-design.md`（Spec：需求 + 验收标准 + 约束）、`push-app-change-note.md`（APP 契约）、`push-app-worklist.md`（APP 三端清单）、`push-peripheral-worklist.md`（外围清单） |
| 读者 | 后端开发、评审人、测试 |
| 定位 | 把规范拆成**可独立实现、独立验证**的有序任务；每个任务的验收标准直接引用 Spec 条款，不另造口径 |

---

## 0. SDD 约定（先读这一节）

1. **规格是唯一真相源。** 本文档只做「拆解与索引」，不重新定义任何行为。凡本文与 `app-push-design.md` 冲突，以 Spec 为准，并提 Spec 变更。
2. **任务 = 一个可独立实现 + 可独立验证的规格单元。** 任务边界按「不共享同一批文件的并发安全」划分；同一文件只属于一个任务（跨文件任务的合并规则见 §1 备注）。
3. **验收标准是可观察的契约，不是测试用例清单。** 每条 AC 均标注「对应 Spec 条款」，验证时逐条核对，不靠感觉打勾。
4. **先稳定"做什么"，再谈"怎么做"。** 交付物文件只作索引，不锁死方法签名；除非 Spec 已明示（如类名、表名、错误码段），否则实现细节留给开发者在 Spec 约束内自行决策。
5. **完成定义（DoD，见 §2）是硬门禁。** 一个任务未通过其全部 AC + 编译检查，不得标记完成。

---

## 1. 任务总览与追溯矩阵

### 1.1 需求 → 任务 追溯

| 需求 | Spec 章节 | 落成任务 |
|---|---|---|
| 需求 1：所有用户的广播 | §3 | T-11 |
| 需求 2.1：绑定推送 id 与用户 id | §4 | T-05 |
| 需求 2.2：按用户反查推送并推送 | §5 | T-06、T-07、T-08、T-09、T-10 |
| 需求 2.3：退出/过期解绑 | §6 | T-12、T-13、T-14、T-15 |
| 三域消息接入（中枢/教育/商城） | §7 | T-06（事件触发）、P2 商城接入（外部排期，不在本清单） |
| 数据模型 | §8 | T-03、T-04 |
| 接口设计 | §10 | T-05、T-11、T-16、T-17 |
| 极光能力映射 | §11 | T-01、T-02 |
| 非功能（安全/可观测/容量） | §13 | 贯穿各任务（AC 中标注） |

### 1.2 任务清单与里程碑

| 里程碑 | 任务 | 标题 | 关键依赖 |
|---|---|---|---|
| **M1 通道与数据层** | T-01 | 新建 `central-thirdparty-push` 模块骨架 + 配置 | — |
| | T-02 | JPush 客户端（`POST /v3/push` + 错误码解析） | T-01 |
| | T-03 | 三张表 DDL + 实体 + Mapper | — |
| | T-04 | 公共件：`MqBizEnum` 扩展 + `TokenHashUtils` | — |
| **M2 绑定解绑 + 定向推送** | T-05 | 绑定 / 解绑接口 + `PushBindManager` | T-02、T-03、T-04 |
| | T-06 | 投递事件发布（三处触发点 + `afterCommit`） | T-04 |
| | T-07 | 消费骨架 + 幂等 + MQ 拓扑 | T-04 |
| | T-08 | 收件人解析（USER_ID 即 account_id）/ 账号直查 → 设备反查（BY_MESSAGE+BY_ACCOUNT） | T-03、T-07 |
| | T-09 | 切片发送 + 限速 + 重试 + 记录落库 | T-02、T-08 |
| | T-10 | 任务状态机 + 统计口径 | T-07、T-09 |
| **M3 广播 + 会话失效 + 治理** | T-11 | 全量广播（游标分批 + 断点续发） | T-09、T-10 |
| | T-12 | user 侧会话失效事件（`LOGOUT` / `ORG_KICKED`） | — |
| | T-13 | hub 侧解绑消费者（`SessionInvalidListener`） | T-03、T-12 |
| | T-14 | 归档 + 疑似清单 + 三态标签 Job | T-03 |
| | T-15 | 任务补偿 Job + 记录归档 | T-07、T-10 |
| **M4 运营后台 + 契约 + 网关** | T-16 | `AdminPushController`（5 接口 + 权限点） | T-09、T-10、T-11 |
| | T-17 | internal 推送能力（Controller + Feign 契约） | T-09 |
| | T-18 | Nacos 路由 + 密钥配置（仓库外） | T-05、T-16 |

**依赖链（关键路径）**：T-01 → T-02 → T-05/T-09 → T-10 → T-11 → T-16。M1 与 T-12（user 侧）可并行。

> 跨文件任务合并说明：`PushSendManager` 被 T-08/T-09/T-10/T-11 四个任务使用，属同一文件的多次「增量提交」，不并发开发；`PushDeviceController` 只归 T-05，`AdminPushController` 只归 T-16，其余控制器不跨任务。若多人并行，以「先抢到文件所有者即整文件负责」为准，避免同一文件双写。
>
> 枚举类归属：`PushPlatformEnum`→T-05、`PushTaskStatusEnum`→T-10、`PushRecordStatusEnum`→T-09、`PushCategoryEnum`→T-08，随首个使用任务交付，不单列任务。

---

## 2. 完成定义（DoD，全局门禁）

一个任务标记「完成」，必须**同时**满足：

1. **编译通过**：`mvn -pl <模块> -am compile`（或等价）无错误；涉及模块的依赖链完整。
2. **AC 全绿**：本节各任务的「验收标准」逐条核对通过，且每条有可复核证据（单测 / 接口冒烟 / 日志 / 断点截图，任选其一）。
3. **不破坏 Spec 硬约束**：§1.2「三条贯穿全局的硬约束」与 §15.3「明确不改」清单未被违反。
4. **无硬编码与密钥泄露**：`appKey`/`masterSecret` 只在 Nacos 加密配置；URL、错误码、枚举不散落硬编码。
5. **日志脱敏**：`registrationId`、token 相关字段不落明文日志（红线 19）。

---

## 3. 任务规格

> 每个任务固定五段：需求来源 → 行为规格（正常流程）→ 边界与异常 → 非目标 → 验收标准。交付物文件仅作索引。

---

### T-01 新建 `central-thirdparty-push` 模块骨架 + 配置

- **需求来源**：§2.1 模块落位、§11 密钥、§15.2 A
- **行为规格**：新建独立 Maven 模块 `central-thirdparty-push`，与 `central-thirdparty-{sso,tencentcloud,yidun}` 同构；提供 `PushProperties`（`central.push.jpush.*`：`appKey`/`masterSecret`/`apnsProduction`/`timeToLive`/`qpsLimit`/`connectTimeout`），启动时从环境变量/Nacos 读取并在**缺失关键项时快速失败**；`JPushAutoConfiguration` 按 `appKey` 是否为空决定是否装配（无配置不影响启动）。
- **边界与异常**：`appKey` 或 `masterSecret` 缺失 → 启动报错（快速失败），不静默降级；**不设 `deviceStatusEnabled`**（不采购 VIP，避免"开关存在但永远关着"）。
- **非目标**：不实现推送逻辑；不接设备状态查询接口。
- **验收标准**（对应 §11 密钥、§15.2 A、§13.3 安全）：
  - [ ] 模块结构与其他 `central-thirdparty-*` 一致，依赖方向合法（不反向依赖业务模块）
  - [ ] `masterSecret` 不落代码库、不进镜像，仅读加密配置（红线 20/21）
  - [ ] 缺失 `appKey`/`masterSecret` 时启动失败并给出明确错误
  - [ ] 无 `deviceStatusEnabled` 开关字段
- **交付物**：`central-thirdparty-push/pom.xml`、`PushProperties.java`、`config/JPushAutoConfiguration.java`；根 `pom.xml` + `central-thirdparty/pom.xml` + `central-service-hub/pom.xml` 注册（三处，见 §15.2 A）。

---

### T-02 JPush 客户端（`POST /v3/push` + 错误码解析）

- **需求来源**：§5.4 第 7 步、§11、§12
- **行为规格**：`JPushClient` 封装 `POST https://api.jpush.cn/v3/push`（HTTP Basic `base64(appKey:masterSecret)`，仅 HTTPS/HTTP2，超时控制）；请求模型 `JPushPushCommand`（platform/audience/notification/options）；响应解析 `JPushPushResult`（`sendno`+`msg_id`+`error.code/message`）；将极光业务码（`7002`、`1011`、`2008` 等）转成 `PushClientException`（带 vendor 错误码）。**并一次性新增 `HubErrorCode` 推送域错误码段 `23560~23589`**（按已用码值取号，别按段注释——§12 注明注释段有重叠），供各任务引用。
- **边界与异常**：`7002`（rid 不属于该 appKey）→ 映射我方错误码 `23568` 并**必须告警**，不置设备失效；`1011`（目标不存在/超 255 天不活跃）→ 记 `PART_INVALID`；`2008`（频率超限）→ 映射 `23569`；超时/5xx → 可重试异常。
- **非目标**：不做逐设备失效判定（响应不含无效列表）；不接 Report/Device API。
- **验收标准**（对应 §5.4 第 8 步、§6.6 的 7002/1011 定论、§12 错误码）：
  - [ ] `7002` → `23568` 且触发告警，**不**回写设备 `STATUS`
  - [ ] `1011` → `PART_INVALID`，不回写设备 `STATUS`
  - [ ] 超时/5xx 抛可重试异常，4xx 抛不可重试异常
  - [ ] 构造伪造 rid 批次可拿到极光原始返回码并回填（§14 #21 实测项）
- **交付物**：`JPushClient.java`、`JPushPushCommand.java`、`JPushPushResult.java`、`PushClientException.java`、`hub/enums/HubErrorCode.java`（改 1 段，新增 23560~23589）。

---

### T-03 三张表 DDL + 实体 + Mapper

- **需求来源**：§4.3、§8.1~8.3、§15.2 B
- **行为规格**：`HUB_PUSH_TD_DEVICE`（设备名录，`REGISTRATION_ID` 唯一键 + 4 索引）、`HUB_PUSH_TF_PUSH_TASK`（作业单）、`HUB_PUSH_TF_PUSH_RECORD`（每批回单，只插不改）；实体落 `central-common-hub-dao`，Mapper 用 `BaseMapper`；命名沿用 `TD`/`TF` 前缀，Oracle 标识符 ≤30 字符。
- **边界与异常**：唯一键必须是 `REGISTRATION_ID` 单列（不是 `(ACCOUNT_ID, REGISTRATION_ID)` 复合键，否则换账号留两行）；`TOKEN_HASH` 允许大部分为 NULL；`LAST_PUSH_SUCCESS_TIME` 默认 NULL。
- **非目标**：不加 `PUSH_STATUS` 到消息表；不改 `SendStatusEnum`；不建外键。
- **验收标准**（对应 §4.3、§8.1、§15.3 不改清单）：
  - [ ] 4 个索引齐备：`UK_PUSH_DEVICE_REGID`、`IDX_PUSH_DEVICE_ACCOUNT`、`IDX_PUSH_DEVICE_TOKEN`、`IDX_PUSH_DEVICE_ORG`、`IDX_PUSH_DEVICE_ACTIVE`（至少含 §4.3 所列）
  - [ ] `HUB_MSG_TF_MESSAGE` 未加任何推送列
  - [ ] 审计字段名与 `CentralMetaObjectHandler` 一致（无 `CREATE_BY`/`UPDATE_BY`）
- **交付物**：`script/sql/push-ddl.sql`、`HubPushTdDevice.java`、`HubPushTfPushTask.java`、`HubPushTfPushRecord.java`、3 个 `HubPush*Mapper.java`。

---

### T-04 公共件：`MqBizEnum` 扩展 + `TokenHashUtils`

- **需求来源**：§5.6、§6.3、§15.2 B
- **行为规格**：`MqBizEnum` 新增 `MESSAGE_DELIVERED`（`central.message.delivered`）与 `PUSH_SESSION_INVALID`（`central.push.session.invalid`）两枚举，交换机/队列/路由/死信名由构造器派生（不手写字符串）；`TokenHashUtils` 提供 `pmph_token` 的 SHA-256，绑定侧与解绑侧**同一实现**。
- **边界与异常**：队列名派生规则必须与既有 `MqBizEnum` 先例一致，否则生产/消费两端连不上。
- **非目标**：不新建共享 DTO jar（红线 14）。
- **验收标准**（对应 §5.6、§6.3）：
  - [ ] 两枚举派生出的交换机/队列/路由名与 §5.6/§6.3 一致
  - [ ] `TokenHashUtils` 单测：相同 token 恒等、不同 token 不碰撞
- **交付物**：`MqBizEnum.java`（改 2 行）、`TokenHashUtils.java`。

---

### T-05 绑定 / 解绑接口 + `PushBindManager`

- **需求来源**：§4.2~4.5、§6.2、§10.1
- **行为规格**：`POST /api/push/device/bind` 从 `LoginUserContext` 取 `accountId`/`appId`（客户端同名字段**一律忽略**），计算 `tokenHash`，按 `REGISTRATION_ID` upsert：不存在→新增；同账号→刷新 `tokenHash/lastActiveTime/appVersion/ORG_ID/ORG_CODE` 并置 `STATUS=1`；不同账号→覆盖归属（连同 `ORG_ID/ORG_CODE`）。`POST /api/push/device/unbind` 按 `registrationId` 解绑（rid **必填**；缺失只记录事件、不置 `STATUS=0`）。
- **边界与异常**：`STATUS=0` 设备重新 bind 必须复活（置 1）；unbind 缺失 rid **绝不**退化为按 `tokenHash`/`accountId` 批量置 0（§6.3）；不提供 heartbeat 接口。
- **非目标**：不做设备失效判定；不接收客户端传 `accountId`/`appCode`/`tokenHash`。
- **验收标准**（对应 §4.6、§6.2、§6.3 精确解绑、§10.1）：
  - [ ] 客户端传的 `accountId`/`appCode` 被忽略，服务端取值生效
  - [ ] 同设备连续两次换账号，表里只有 1 行
  - [ ] 同账号两台设备，表里 2 行
  - [ ] `STATUS=0` 设备重绑后变回 1
  - [ ] 切换机构（`/select-login-org`）后重绑，`ORG_ID`/`ORG_CODE` 已刷新（§4.2 刷新机构硬要求）
  - [ ] unbind 缺失 `registrationId` 时只记录、不批量置 0
- **交付物**：`controller/portal/PushDeviceController.java`（bind/unbind）、`manager/PushBindManager.java`、`service/IPushDeviceService.java`（解绑标记部分）。

---

### T-06 投递事件发布（三处触发点 + `afterCommit`）

- **需求来源**：§5.1~5.3、§5.6、§15.2 D0
- **行为规格**：在 `ManipulateMessageManager.doOdysseyCreateMessage`（T1）、`doSubmitDraftForAudit`（T2）「置 `SENT`」后、以及 `ScheduledMessageService.processSingleMessage`（T3，`updated==true` 才发）三处，统一调用 `PushDeliveryPublisher`，在事务提交后（`afterCommit`，照 `AccountDeletedMqSender` 的 `TransactionSynchronization` 写法）投递 `central.message.delivered` 事件。事件载荷承载**两种触发方式**（`pushMode`）：`BY_MESSAGE`（主路，带 `messageId`+内容快照，收件人回查收件人表）与 `BY_ACCOUNT`（外围直接发 MQ，带 `accountIds`+内容快照，不入消息表）。主路载荷只带指针（eventId/messageId/sourceSystem/msgType/bizType/title/content 快照/sendScopeType/extParam/recipientCount）。
- **边界与异常**：事务回滚 → **不**发事件；`PENDING` 分支不调；定时消息在「到期置 SENT」时才发（创建时不发）；乐观锁失败不发；MQ 投递失败**只记日志、不回滚消息投递**。
- **非目标**：不用 Spring 本地 `@Async` 替代 MQ；不改消息中心现有事务边界。
- **验收标准**（对应 §5.2、§5.9、§1.2 硬约束）：
  - [ ] 三处触发点都调同一个 publisher，无第四处
  - [ ] 构造抛异常用例：事务回滚时**没有**事件发出
  - [ ] 定时消息创建时不推、到期置 SENT 才推
  - [ ] 乐观锁失败并发场景只有抢到的那次发推送
- **交付物**：`manager/PushDeliveryPublisher.java`、`ManipulateMessageManager.java`（改 2 处）、`ScheduledMessageService.java`（改 1 处）。

---

### T-07 消费骨架 + 幂等 + MQ 拓扑

- **需求来源**：§5.7、§8.5、§15.2 C
- **行为规格**：新建 hub `listener` 包（hub 目前无），`MessageDeliveredListener` 消费 `central.message.delivered`：MANUAL ack、`prefetch=1`、`missingQueuesFatal=false`；消费入口先做 `eventId` 幂等（Redis `setnx` TTL 24h 或 `HUB_MSG_IDEMPOTENT`）；建 `PushMqConfig` 声明拓扑（照 `OrgSessionKickMqConfig`）。
- **边界与异常**：MQ 重投 → 幂等拦截不重复推送；消费失败 → 进死信；`INIT` 超时任务由 T-15 补偿重投。
- **非目标**：不在此任务实现发送编排（归 T-08/T-09）；不新增跨服务依赖。
- **验收标准**（对应 §5.7、§8.5、§13.2）：
  - [ ] MQ 重投同一 `eventId`，设备只收到一次
  - [ ] 消费失败不 ack、可重投，且不阻塞其他消息
- **交付物**：`listener/MessageDeliveredListener.java`、`config/PushMqConfig.java`。

---

### T-08 收件人解析 → 设备反查（支持 BY_MESSAGE / BY_ACCOUNT）

- **需求来源**：§5.4（九步中第 2~5 步 + §5.4 更正）、§5.6（两种触发载荷）、§9.1 S2→S4
- **行为规格**：按 `pushMode` 两种触发方式：
  - **BY_MESSAGE**（原设计）：按 `messageId` 分页（≤500）读 `HUB_MSG_TR_MESSAGE_USER`，其 `USER_ID` 列**实际存的是 account_id**，直接作为 `ACCOUNT_ID` 反查 `HUB_PUSH_TD_DEVICE`（`ACCOUNT_ID IN(...) AND STATUS=1`）——**无换算**（已去掉 `HUB_USR_TF_ACCOUNT` 依赖）。
  - **BY_ACCOUNT**（外围直接发 MQ）：事件自带 `accountIds`，直接反查设备，不回查收件人表、不入消息表。
  - **不按 APP_CODE/PLATFORM 分组**，一批可混装两端 rid（单应用）。
- **边界与异常**：`USER_ID` 即 `ACCOUNT_ID`（无换算，见 §5.4 更正）；无设备 → 任务置 `SUCCESS(total=0)`，不算失败；**不叠加"有效期"条件**（定向不过滤 180 天窗口）。
- **非目标**：不回读 `HUB_MSG_TF_MESSAGE` 取标题正文（事件已带快照）；不做"扫表发现待推送"。
- **验收标准**（对应 §5.4、§5.6、§5.9）：
  - [ ] 收件人 `USER_ID`（即 account_id）能直接命中设备，不经账号表换算
  - [ ] BY_MESSAGE（messageId）与 BY_ACCOUNT（accountIds）两种触发均能正确命中设备
  - [ ] 收件人/账号无绑定设备时任务 `SUCCESS(total=0)`，不告警为失败
  - [ ] 单应用下混装 iOS/Android rid 不报错、不分组
- **交付物**：`manager/PushSendManager.java`（解析+反查+模式分支部分）、`service/IPushDeviceService.java`（反查部分）。

---

### T-09 切片发送 + 限速 + 重试 + 记录落库

- **需求来源**：§5.4 第 6~9 步、§8.3、§11 去重、§13.2
- **行为规格**：设备按 1000/批切片 → 调 `JPushClient` → 每批落一行 `RECORD`（含 `sendno`/`vendor_msg_id`/`status`/`error_code`）；`sendno` 用 `hash(taskId, batchNo)` 生成非 0 整型，**同一批次重试复用同一 `sendno`**；限速按 `qpsLimit` 可配。
- **边界与异常**：重试只对超时/连接失败/5xx，3 次退避；4xx 不重试；`7002`/`1011` 批次记 `PART_INVALID` + `ERROR_CODE` + 告警，**不写 DEVICE**；`RECORD` 只插不改（重试新增 `BATCH_NO`）；`LAST_PUSH_SUCCESS_TIME` 只对成功批次按天条件回写（失败批次不回写）。
- **非目标**：不做逐设备失效判定；不把失败明细塞进主记录表（落 Redis 短期集合或独立明细表）。
- **验收标准**（对应 §5.4 第 8 步、§8.3、§11 sendno、§14 #22）：
  - [ ] 重试复用同一 `sendno`，极光不重复下发
  - [ ] `7002`/`1011` 批次只落 `PART_INVALID`，设备 `STATUS` 无变化
  - [ ] 重试失败批次新增行、不改原行
  - [ ] `PART_INVALID` 批次不写 `LAST_PUSH_SUCCESS_TIME`
- **交付物**：`manager/PushSendManager.java`（切片+发送+重试+记录部分）、`service/IPushRecordService.java`。

---

### T-10 任务状态机 + 统计口径

- **需求来源**：§8.4 ②③、§9.3、§15.2 C
- **行为规格**：`TASK` 状态 `INIT→RUNNING→SUCCESS/PART_FAIL/FAIL`，每次迁移 `UPDATE ... WHERE ID=? AND STATUS=?`（乐观校验）；`SUCCESS_COUNT/FAIL_COUNT` 只记**首次尝试**（重试不累加）；`TASK.STATUS` 以最终结果为准（重试成功由 `PART_FAIL/FAIL` 迁回 `SUCCESS`）；`RECORD` 记全部尝试。
- **边界与异常**：无设备 = `SUCCESS(total=0)`；全部失败 = `FAIL`；部分失败 = `PART_FAIL`；`CANCELLED` 本期不实现（P2）。
- **非目标**：推送结果**不回写** `SEND_STATUS`（污染列表筛选口径）。
- **验收标准**（对应 §8.4 ②③、§15.4）：
  - [ ] 重试成功后 `SUCCESS_COUNT` 不把同一批算两遍
  - [ ] "推到多少设备"看 TASK、"某批试了几次"看 RECORD，两口径区分清晰
  - [ ] 并发消费不重复迁移状态（乐观锁生效）
- **交付物**：`service/IPushTaskService.java`、`manager/PushSendManager.java`（统计部分）。

---

### T-11 全量广播（游标分批 + 断点续发）

- **需求来源**：§3、§10.2
- **行为规格**：`POST /admin/push/broadcast`（纯推送，不展开收件人）：内部建一条消息记录 + `TASK(TASK_TYPE=BROADCAST)`，keyset 分页扫 `HUB_PUSH_TD_DEVICE`（`WHERE ID>CURSOR_ID ORDER BY ID FETCH FIRST 1000`），每批发送后 `UPDATE TASK SET CURSOR_ID=本批最大 ID`；复用定向发送器（T-09/T-10），不写第二套发送循环。
- **边界与异常**：中断/重启从 `CURSOR_ID` 续发，不重头推；**不叠加有效期过滤**（如需排除僵尸，走配置开关 + 确认页显示"预计排除 N 台"，产品签字，默认关）；如需按机构/角色过滤则走定向链路（§5），不走广播。
- **非目标**：不用极光 `audience: all`；**不写 `HUB_MSG_TR_MESSAGE_USER`**；不经 MQ 事件。
- **验收标准**（对应 §3.6、§9.6、§10.2）：
  - [ ] 代码不出现 `audience: all` 常量
  - [ ] 中断后从 `CURSOR_ID` 续发，不重头推
  - [ ] 广播**不写收件人表**，收件人行 0 新增
  - [ ] 同一设备只被推一次（游标单调 + 唯一键）
  - [ ] 发送速率可配，不连续 429
- **交付物**：`controller/admin/AdminPushController.java`（broadcast）、`manager/PushSendManager.java`（广播游标部分）。

---

### T-12 user 侧会话失效事件（`LOGOUT` / `ORG_KICKED`）

- **需求来源**：§6.3、§15.2 E
- **行为规格**：`central-service-user` 只投事件、不调 hub：`LoginManager.logout():1569` 发 `LOGOUT`（载荷 `accountId`+`registrationId` 必有+`tokenHash` 可空）；`OrgDisabledSessionManager.kick()` 成功返回前发 `ORG_KICKED`（载荷 `orgId`/`orgCode`/`deleted`/`eventId`）。生产端照 `AccountDeletedMqSender`（afterCommit、PERSISTENT、失败只记日志不回滚主流程）。
- **边界与异常**：`checkToken():1593`、`refreshAccessToken():458`、`onlineValidate():1621` **均不挂**（理由见 §6.3）；`ORG_KICKED` 挂在 `kick()` 末尾而非 `OrgSessionKickListener`；踢人事件**不带 rid**（按 `ORG_ID` 解）。
- **非目标**：不加 `central-internal-hub` 依赖（红线 9）；不做生产端去重（低频事件，消费端 `eventId` 幂等足够）。
- **验收标准**（对应 §6.3、§6.8、§15.2 E）：
  - [ ] 登出发 `LOGOUT` 且带 rid；机构禁用发 `ORG_KICKED` 且不带 rid
  - [ ] 机构**未真正禁用**（`org.status` 闸门拦住）时**不发** `ORG_KICKED`
  - [ ] `checkToken` 每请求路径不产生事件（无消息噪声）
  - [ ] MQ 投递失败不回滚登出/踢人
- **交付物**：`user/mq/SessionInvalidMqSender.java`、`user/config/SessionInvalidMqPublisherConfig.java`、`LoginManager.java`（改 1 处）、`OrgDisabledSessionManager.java`（改 1 处）。

---

### T-13 hub 侧解绑消费者（`SessionInvalidListener`）

- **需求来源**：§6.3、§15.2 C
- **行为规格**：`SessionInvalidListener` 消费两类事件：`LOGOUT` 按 `WHERE REGISTRATION_ID=?` 解绑（`tokenHash` 仅辅助收窄）；`ORG_KICKED` 按 `WHERE ORG_ID=? AND STATUS=1` 整机构批量解绑。
- **边界与异常**：`LOGOUT` 缺失 rid → **只记录、不置 0**，绝不降级按 `tokenHash`/`accountId` 批量删；`TOKEN_HASH` 失配不阻断（rid 命中即解绑）；`is-share` 下同账号多设备共用 token，**禁止** `WHERE TOKEN_HASH=?` 一把删。
- **非目标**：不做 token 过期解绑（无事件，归 §6.4 口径）。
- **验收标准**（对应 §6.3、§6.8）：
  - [ ] 同账号两台设备，A 登出后 B 仍收推送（不误删）
  - [ ] 机构禁用后该机构全部设备一次性置 0，其他机构不受影响
  - [ ] `LOGOUT` 缺 rid 时不批量置 0，只打标
  - [ ] `is-share` 双设备场景不退化成一删删全部
- **交付物**：`listener/SessionInvalidListener.java`。

---

### T-14 归档 + 疑似清单 + 三态标签 Job

- **需求来源**：§6.6、§8.6、§15.2 D
- **行为规格**：`PushDeviceArchiveJob` 只做：① 物理删除 `STATUS=0 AND UNBIND_TIME<SYSDATE-365`；② 输出疑似清单（`STATUS=1 AND BIND_TIME<SYSDATE-180 AND LAST_PUSH_SUCCESS_TIME IS NULL`）；③ 算三态标签（活跃/沉睡/疑似僵尸，读时派生不落库）。**不置失效、不改 STATUS**。
- **边界与异常**：疑似清单只出报告、人工核查，不自动置 0；三态标签默认不过滤（广播排除需四件套约束，见 §6.6）；多实例并发需互斥（无 ShedLock，用条件更新抢执行权）。
- **非目标**：不做设备失效判定；不按时间置 `STATUS=0`。
- **验收标准**（对应 §6.6、§6.8、§16 #21）：
  - [ ] 归档任务**不把任何 `STATUS=1` 设备置 0**
  - [ ] 只删 `STATUS=0 且 UNBIND_TIME 超 365 天` 的行
  - [ ] 疑似清单能列出"绑定超 180 天且从未推通"的设备，且不改其 `STATUS`
  - [ ] 重新 bind 后三态标签立即回到"活跃"（复活路径有效）
- **交付物**：`job/PushDeviceArchiveJob.java`。

---

### T-15 任务补偿 Job + 记录归档

- **需求来源**：§8.5 末、§8.6、§9.5、§14 #25
- **行为规格**：`PushTaskCompensateJob` 扫 `TASK.STATUS=INIT 且 CREATE_TIME 早于 5 分钟` 重新投递（幂等靠 `eventId`）；`RECORD` 按 `SEND_TIME<SYSDATE-90` 定时 `DELETE`（热表 90 天）。补偿重投**从任务表 `PAYLOAD`（事件载荷快照）反序列化重建事件、换新 `eventId` 重投**，对 `BY_MESSAGE` 与 `BY_ACCOUNT` 两种触发通用（不回读消息表、不需外部系统配合）。
- **边界与异常**：补偿重投必须幂等（乐观抢占 `INIT→FAIL` 防重复补偿）；`RECORD` 归档先按定时 DELETE（日均批次 >5 万再评估分区，§14 #25）；多实例互斥。
- **非目标**：不做"消息 SENT 但无 TASK"的反向补偿（只日志告警人工核查，§9.5）。
- **验收标准**（对应 §9.5、§8.6、§14 #25）：
  - [ ] `INIT` 超时任务能从 `PAYLOAD` 重新投递且不重复推送（BY_MESSAGE 与 BY_ACCOUNT 均可）
  - [ ] 90 天前的 `RECORD` 被归档，热表行数受控
- **交付物**：`job/PushTaskCompensateJob.java`、任务 `PAYLOAD` 落库（T-03 表加 `PAYLOAD` 列）、记录归档逻辑。

---

### T-16 `AdminPushController`（5 接口 + 权限点）

- **需求来源**：§10.2、§14 #24、§15.2 C
- **行为规格**：`/admin/push/broadcast`（复用 T-11）、`/admin/push/send`（按账号列表定向）、`/admin/push/task/page`、`/admin/push/record/page`、`/admin/push/device/page`（只读排障）；`broadcast` 属最高危操作，单独授权 + 二次确认 + 确认页显示"预计影响 N 台"。
- **边界与异常**：广播确认页必须显示预计设备数（来自后端预览）；`send` 目标为空报 `23563`。
- **非目标**：不实现 `CANCELLED` 人工终止（P2）。
- **验收标准**（对应 §10.2、§14 #24）：
  - [ ] 广播前有二次确认 + 显示预计设备数
  - [ ] `broadcast` 权限独立于普通运营角色
  - [ ] 能按账号查到该用户绑定的设备（`device/page`）
- **交付物**：`controller/admin/AdminPushController.java`（send/task/record/device + broadcast 转发）、权限点配置。

---

### T-17 internal 推送能力（`InternalPushController` + `PushFeignClient` 契约）

- **需求来源**：§5.5、§10.3、§15.2 C/F
- **行为规格**：hub 侧 `InternalPushController` 实现 `POST /internal/push/send-by-accounts`（复用 T-09 切片发送编排，入参 `accountIds/title/content/bizType/bizId/extParam/idempotentKey`）；`central-internal-hub` 下 `PushFeignClient` 指向该路径 + Req/Resp。
- **边界与异常**：internal 接口**无代码级鉴权**，隔离靠 Nacos 路由内网；**上线前必须确认路由不对外**（§10.3）。
- **非目标**：不新建共享 DTO jar（红线 14）。
- **验收标准**（对应 §10.3、§5.5）：
  - [ ] Feign 契约可被其他业务服务按需调用
  - [ ] `/internal/push/**` 路由未在公网命名空间注册（与运维确认）
- **交付物**：`controller/internal/InternalPushController.java`、`central-internal-hub/PushFeignClient.java`、`dto/PushSendByAccountsReq/Resp.java`。

---

### T-18 Nacos 路由 + 密钥配置（仓库外）

- **需求来源**：§10.3、§15.2 G、`push-peripheral-worklist.md` §5
- **行为规格**：在 Nacos `central-gateway.yaml` 增 3 条路由：`/api/push/**`→hub（登录鉴权）、`/admin/push/**`→hub（后台鉴权）、`/internal/push/**`→hub（内网隔离/白名单）；`appKey`/`masterSecret` 入 Nacos 加密配置。
- **边界与异常**：`/api/push/device/**` **不得**加白名单（必须带登录态，否则绑错账号）；`/internal/push/**` 必须内网隔离；`/hub/openapi/**` 免登录态放行（商城，见外围清单）。
- **非目标**：不改 Gateway 代码（路由在 Nacos）。
- **验收标准**（对应 §10.3、外围清单 §5、§9 跨系统验收）：
  - [ ] `/api/push/device/bind` 无登录态访问被网关拒绝
  - [ ] `/internal/push/**` 内网可达、公网不可达
  - [ ] 密钥仅存 Nacos 加密配置，代码库/镜像无明文
- **交付物**：Nacos 路由配置、加密配置（仓库外，不留仓库）。

---

## 4. 遗留与开放问题（阻塞项转写）

以下来自 Spec §14 待决策，**不阻塞 M1/M2 主体实现**，但分别阻塞对应任务的「完整 AC」：

| 阻塞 | 影响任务 | 说明 |
|---|---|---|
| APP 是否补 `registrationId` 入参（#15） | T-12/T-13 | 不补则登出解绑只能"只打标"，需求 2.3 半实现 |
| C4 客户端 uid 过滤落地细节（#16） | 无（APP 侧），但影响后端"解绑滞后"验证 | 依赖 APP 埋点 `push_discard_mismatch` |
| `sendno` 生成规则定稿（#22） | T-09 | 已给建议 `hash(taskId,batchNo)`，待定稿 |
| `7002`/`1011` 实测语义（#21） | T-02 | 联调时实测回填，未测前按 §6.6 保守口径 |
| 告警通道与接收人（#23） | T-02/T-09 | 决定告警发哪、谁接 |
| 5 个 admin 接口权限点（#24） | T-16 | 需与权限体系对齐 |
| 商城 `accountId` 映射（#19） | 无（P2 商城接入） | 映射未定前不动设备表结构 |

---

## 附：与其它文档的关系

| 文档 | 角色 |
|---|---|
| `app-push-design.md` | **Spec + Plan**：本任务清单的唯一真相源，验收标准逐条引用其章节 |
| `push-app-change-note.md` | APP 端契约（T-05/T-12 的接口入参依据） |
| `push-app-worklist.md` | APP 三端改造清单（与后端任务并行，不在此清单） |
| `push-peripheral-worklist.md` | 外围改造清单（T-18 网关/极光控制台前置项在此） |
| `mall-message-integration.md` | 商城对接稿（P2-1，等商城排期，不在此清单） |

---

## 二期改造任务（v2，2026-12-03 已实施）

> 设计依据：`push-refactor-design.md`（设计定稿）、`push-refactor-analysis.md`（决策记录）、`push-api-spec.md`（契约 v2）。以下 R 系列任务对应改造实施拆分 P1~P3（+P4 文档），**均已实施完成**；一期任务正文（T 系列）不因本章失效，其中与 v2 冲突的 v1 口径以本章为准。

| 任务 | 内容 | 交付物 | 状态 |
|---|---|---|---|
| R-01 网关白名单 | `register`/`unbind` 两条白名单（免登录放行；`bind` 及其余 `/api/push/**` 保持登录鉴权不加白名单） | `central-gateway/src/main/resources/application.yml` | ✅ 已实施（2026-12-03） |
| R-02 register 端点 + 匿名 upsert | 新增 `POST /api/push/device/register`：按 `REGISTRATION_ID` 匿名 upsert 入池，永不写账号字段（`STATUS=0` 复活并清归属） | `PushDeviceController`、`PushBindManager.register` | ✅ 已实施（2026-12-03） |
| R-03 unbind/LOGOUT/ORG_KICKED 脱钩留池 | 脱钩留池：清 `ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH` + 记 `UNBIND_TIME`，`STATUS` 保持 1（广播照收、账号消息停）；缺 rid 只记录红线不变 | `PushBindManager.unbind`、`PushDeviceServiceImpl.detachByRegistrationId/detachByOrgId`、`SessionInvalidListener` | ✅ 已实施（2026-12-03） |
| R-04 register/unbind 限流 23571 | 按 IP + rid 维度限流 10 次/60s（Redisson 固定窗口），超限报 23571 | `PushBindManager.checkRateLimit` | ✅ 已实施（2026-12-03） |
| R-05 生命周期：出池 + 双口径物删 | 出池：匿名/脱钩且 180 天不活跃转 `STATUS=0`；物删：`STATUS=0` 且（`UNBIND_TIME` 超 365 天 或 `UNBIND_TIME` 空且 `LAST_ACTIVE_TIME` 超 365 天） | `PushDeviceArchiveJob`、`PushDeviceServiceImpl.expireStaleAnonymous/deleteArchivable` | ✅ 已实施（2026-12-03） |
| R-06 事件契约四模式 | `MessageDeliveredEvent` 扩 `pushMode=BY_DEVICE/BROADCAST` + `registrationIds`/`deviceIds`/`audienceFilter` 字段；消费端按四模式分派 | `MessageDeliveredEvent`、`MessageDeliveredListener` | ✅ 已实施（2026-12-03） |
| R-07 受众解析器 + 广播内核抽取 + audience 标记 | 四模式取目标统一解析（BY_DEVICE 两条同级维度、均在池校验）；广播游标内核（1000/批 + `CURSOR_ID`）抽取复用；extras 统一下发 `audience=device` 或 `broadcast` 标记（客户端两套过滤） | `PushSendManager` | ✅ 已实施（2026-12-03） |
| R-08 admin send 三选一 + internal send-by-devices/broadcast | `/admin/push/send` 扩参（`accountIds`/`registrationIds`/`deviceIds` 三选一必填）；新增 `/internal/push/send-by-devices`、`/internal/push/broadcast` 及 Feign 契约 | `AdminPushController`、`InternalPushController`、DTOs、`PushFeignClient` + Req/Resp | ✅ 已实施（2026-12-03） |
| R-09 广播治理 23572/23573 | 业务广播治理（仅业务触发）：来源白名单 `central.push.broadcast.allowed-sources`（默认 HUB,ADS）越权报 23572；按来源频控 6/小时、20/日，超限报 23573 进死信 + 告警；审计留痕 | `PushBroadcastGovernance` | ✅ 已实施（2026-12-03） |
| R-10 错误码 23571~23573 | 23571 `PUSH_BIND_RATE_LIMITED` / 23572 `PUSH_BROADCAST_SOURCE_FORBIDDEN` / 23573 `PUSH_BROADCAST_RATE_LIMITED` | `HubErrorCode` | ✅ 已实施（2026-12-03） |
| R-11 文档升版 | api-spec v2 / App 三份 / 商城教育 / 本文档体系（含 `app-push-design.md` v2 横幅与对照表、本任务清单 R 章节） | `push-api-spec.md`、`push-app-change-note.md`、`push-app-worklist.md`、`push-app-integration-guide.md`、`mall-message-integration.md`、`edu-message-integration.md`、`app-push-design.md`、`push-dev-tasks.md` | ✅ 已实施（2026-12-03） |
