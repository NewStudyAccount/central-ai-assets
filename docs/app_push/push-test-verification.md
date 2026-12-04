# APP 推送功能测试验证指南

> 文档用途：指导如何验证 `push-dev-tasks.md`（T-01~T-17）新增的推送能力，按"离线 → 接口 → MQ 全链路 → 定时/治理"四层递进，每步给出操作、断言与核对 SQL。
> 编写日期：2026-12-02
> 前置阅读：`app-push-design.md`（验收标准）、`push-dev-tasks.md`（AC 出处）
> 适用环境：测试环境（Oracle + RabbitMQ + Redis + 极光测试应用）

---

## 0. 验证分层总览

| 层 | 验证什么 | 依赖 | 预计耗时 |
|---|---|---|---|
| **L0** | 编译 + 单元测试 | 仅本地 Maven | 10 分钟 |
| **L1** | 接口冒烟：绑定/解绑、后台接口、internal 接口 | 测试环境 + 登录态 | 1~2 小时 |
| **L2** | MQ 全链路：定向推送（BY_MESSAGE / BY_ACCOUNT）、幂等、补偿 | + RabbitMQ + 极光测试 appKey | 半天 |
| **L3** | 定时消息、广播、会话失效、治理 Job | + 测试数据造数 | 半天 |

> 建议顺序执行；L1 不依赖极光，即使推送通道未配好也能先验绑定域。

---

## 1. 前置准备

### 1.1 执行建表语句

三张表的 DDL 在 **`script/sql/push-ddl.sql`**（Oracle）：

| 表 | 用途 | 关键约束 |
|---|---|---|
| `HUB_PUSH_TD_DEVICE` | 设备名录（谁能收） | `UK_PUSH_DEVICE_REGID` 唯一键（REGISTRATION_ID 单列）+ 4 个查询索引 |
| `HUB_PUSH_TF_PUSH_TASK` | 推送作业单（推到哪一步） | 含 `PAYLOAD CLOB`（补偿重投快照）、`CURSOR_ID`（广播断点） |
| `HUB_PUSH_TF_PUSH_RECORD` | 每批回单（只插不改） | `UK_PUSH_RECORD_TASK_BATCH (TASK_ID, BATCH_NO)` 唯一 |

执行：

```bash
sqlplus <hub业务库账号>/<密码>@<tns> @script/sql/push-ddl.sql
```

执行后核对（应返回 3 表 + 8 索引）：

```sql
SELECT table_name FROM user_tables WHERE table_name LIKE 'HUB_PUSH%';
SELECT index_name, table_name FROM user_indexes WHERE table_name LIKE 'HUB_PUSH%';
```

### 1.2 Nacos 配置（T-18，仓库外）

- `central.push.jpush.app-key` / `master-secret`：**加密配置**，配测试极光应用的密钥（缺 appKey 时推送客户端不装配、服务照常启动；appKey 有而 masterSecret 缺则启动失败——这是设计行为，可顺带在 L0 验证）
- 网关路由：`/api/push/**`（登录鉴权；其中 `/api/push/device/register`、`/api/push/device/unbind` 两条走**白名单**免登录放行，`bind` 不加白名单）、`/admin/push/**`（后台鉴权）、`/internal/push/**`（内网隔离）；广播来源白名单 `central.push.broadcast.allowed-sources`（默认 `HUB,ADS`）
- `central.push.jpush.qps-limit`：测试期建议调小（如 5），便于观察限速

### 1.3 字典配置

字典 `MSG_BIZ_TYPE` 下新增测试项（如 `EDU_HOMEWORK`、`MALL_ORDER`），否则消息能发但 App 分类展示为空。

### 1.4 测试数据

| 数据 | 要求 | 用途 |
|---|---|---|
| 测试账号 A/B | 两个不同 `accountId`，均可登录 App/接口拿 token | 换账号覆盖、登出脱钩 |
| 测试设备 rid ×3 | 可用极光 SDK 真机获取；无真机时用任意 128 位内字符串**冒充**（绑定域可测，真实推送步骤不可测） | 绑定/解绑/定向/register |
| 测试机构 | 账号 A 属机构 X | 机构禁用批量脱钩 |
| 未绑设备的账号 | 账号 B 不绑设备 | 验证 `SUCCESS(total=0)` 不告警 |

---

## 2. L0：编译 + 单元测试（离线）

```bash
# 全项目编译（应 EXIT=0）
mvn -o compile -DskipTests

# TokenHashUtils 单测（T-04：相同 token 恒等 / 不同 token 不碰撞 / 空值返 null）
mvn -o -pl central-common/central-common-core test -Dtest=TokenHashUtilsTest
```

可选启动行为验证（T-01 快速失败）：
- 只配 `app-key` 不配 `master-secret` 启动 hub → **应启动失败**并报明确错误
- 两者都不配 → 正常启动，日志显示推送客户端未装配

---

## 3. L1：接口冒烟（不依赖 MQ）

### 3.1 绑定 / 解绑（T-05）

> 身份与 token 均**服务端计算**：`accountId` 取自登录上下文、`tokenHash` 取自 `pmph_token` 请求头，客户端同名字段一律忽略。`bind` curl 需带登录态；`register`/`unbind` 为白名单接口，**无需 token**。

```bash
# 绑定（首次）
curl -X POST 'http://<gateway>/api/push/device/bind' \
  -H 'Content-Type: application/json' \
  -H 'pmph_token: <账号A的token>' \
  -d '{"registrationId":"test-rid-0001","platform":"android","appVersion":"1.2.0","deviceId":"test-device-01"}'
```

**用例与断言**（每步用 SQL 核对）：

| # | 用例 | 操作 | 断言（`HUB_PUSH_TD_DEVICE`） |
|---|---|---|---|
| 1 | 首次绑定 | 上面 curl | 新增 1 行：`STATUS=1`、`ACCOUNT_ID=账号A`、`ORG_ID/ORG_CODE` 已填、`TOKEN_HASH` 64 位 hex |
| 2 | 同设备重复绑定 | 同 rid 再调一次 | 仍 1 行，`LAST_ACTIVE_TIME/APP_VERSION` 刷新 |
| 3 | 换账号覆盖 | 换账号 B 的 token、同 rid 再绑 | 仍 1 行（无第 2 行！），`ACCOUNT_ID=账号B` |
| 4 | 复活 | 造一条 `STATUS=0` 行（管理强停/出池遗留）后重新绑定 | `STATUS` 0→1，归属=当前账号，`UNBIND_TIME` 被清/覆盖 |
| 5 | 同账号两设备 | 账号 B 再绑 `test-rid-0002` | 2 行，`ACCOUNT_ID` 相同 |
| 6 | 切机构刷新 | 切换登录机构后重绑 | 该行 `ORG_ID/ORG_CODE` 已刷新 |
| 7 | 解绑（脱钩留池） | `POST /api/push/device/unbind`（白名单，无需 token），body `{"registrationId":"test-rid-0002"}` | 该行账号列（`ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH`）清空、`UNBIND_TIME` 有值、**`STATUS` 仍 1**；广播仍可达、账号定向收不到；**其他行不动** |
| 8 | 缺 rid 解绑 | body 不带 `registrationId` | 只出日志，**0 行变化**（重点：绝不批量脱钩） |

核对 SQL：

```sql
SELECT ID, ACCOUNT_ID, ORG_ID, ORG_CODE, REGISTRATION_ID, STATUS,
       TO_CHAR(BIND_TIME,'YYYY-MM-DD HH24:MI') BIND_TIME,
       TO_CHAR(UNBIND_TIME,'YYYY-MM-DD HH24:MI') UNBIND_TIME,
       TO_CHAR(LAST_ACTIVE_TIME,'YYYY-MM-DD') LAST_ACTIVE
FROM HUB_PUSH_TD_DEVICE ORDER BY UPDATED_TIME DESC;
```

**register 用例组**（白名单匿名入池——`register` 永不写账号列；curl **不带 token**）：

```bash
# register 匿名入池（白名单，无 token；body 传 accountId/appCode/tokenHash 会被忽略）
curl -X POST 'http://<gateway>/api/push/device/register' \
  -H 'Content-Type: application/json' \
  -d '{"registrationId":"test-rid-0003","platform":"android","appVersion":"1.2.0","deviceId":"test-device-03"}'
```

| # | 用例 | 操作 | 断言（`HUB_PUSH_TD_DEVICE`） |
|---|---|---|---|
| 9 | 无 token register 成功 | 上面 curl（新 rid，不带 `pmph_token`） | 新增 1 行**匿名行**：`STATUS=1`、账号列（`ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH`）全空、`BIND_TIME` 有值 |
| 10 | 伪造归属被忽略 | register body 传 `accountId`（伪造） | `ACCOUNT_ID` 仍为空（入参账号字段一律忽略，伪造归属防护） |
| 11 | 竞态不误清 | 对已归属 `STATUS=1` 行（用例 1 的行）再 register | 归属**不变**（账号列不动），仅 `LAST_ACTIVE_TIME/APP_VERSION/DEVICE_ID/PLATFORM` 刷新 |
| 12 | 复活清归属 | 对 `STATUS=0` 且残留账号列的行 register | `STATUS` 0→1，账号列**全空**（转纯匿名，防旧账号残留） |
| 13 | register 后 bind 认领 | 对匿名行（用例 9）带 token 调 `bind` | `ACCOUNT_ID` 由空变当前账号（认领），仍 1 行、`STATUS=1` |

**脱钩 / 限流用例**：

| # | 用例 | 操作 | 断言 |
|---|---|---|---|
| 14 | unbind 对匿名行 no-op | 对匿名行（账号列本就空）调 `unbind` | **0 行变化**（只记日志，`STATUS` 仍 1，不出池） |
| 15 | 缺 rid 只记录 | `unbind` body 不带 `registrationId`（同用例 8 精神） | 只记日志，**0 行变化**（绝不批量脱钩） |
| 16 | register/unbind 限流 | 同 IP + rid 60s 内连调超过 10 次 `register` 或 `unbind`（阈值可配） | 第 11 次起报 **23571**（`PUSH_BIND_RATE_LIMITED`） |

### 3.2 后台接口（T-16，需后台登录态 + 对应权限点）

```bash
# 广播预览（返回预计设备数，二次确认页数据源）
curl -X POST 'http://<gateway>/admin/push/broadcast/preview' -H '<后台登录态>'
# 定向推送（账号列表；目标为空应返回 23563）
curl -X POST 'http://<gateway>/admin/push/send' -H '<后台登录态>' \
  -H 'Content-Type: application/json' \
  -d '{"accountIds":[<账号B>],"title":"测试定向推送","content":"内容","bizType":"EDU_HOMEWORK"}'
# 三个分页（排障）
curl 'http://<gateway>/admin/push/task/page?pageNum=1&pageSize=10' -H '<后台登录态>'
curl 'http://<gateway>/admin/push/record/page?taskId=<id>' -H '<后台登录态>'
curl 'http://<gateway>/admin/push/device/page?accountId=<账号B>' -H '<后台登录态>'
```

断言：`send` 目标为空报 `23563`；`device/page` 能按账号查到绑定设备；`broadcast` 无 `push:broadcast` 权限的账号调用被拒。

### 3.3 internal 接口（T-17，内网直调 hub）

```bash
curl -X POST 'http://<hub-host>:<port>/internal/push/send-by-accounts' \
  -H 'Content-Type: application/json' \
  -d '{"accountIds":[<账号B>],"title":"internal 测试","content":"内容","bizType":"EDU_HOMEWORK","bizId":"t-001"}'
```

断言：返回 `taskId`；公网不可达该路径（配合 T-18 验证）。

---

## 4. L2：MQ 全链路（定向推送）

### 4.1 BY_MESSAGE 主路（路径 A：入消息表 → 事件 → 推送）

**操作**：调开放接口 `POST /hub/openapi/v1/message/outsiderCreate`（或后台创建消息）发一条即时消息给账号 B——参照 `edu-message-integration.md` §6.2 实例 1。

**断言链**（依次核对）：

1. `HUB_MSG_TF_MESSAGE` 新增行且 `SEND_STATUS=2`（SENT）
2. `HUB_MSG_TR_MESSAGE_USER` 新增收件人行（`USER_ID` 即 account_id）
3. `HUB_PUSH_TF_PUSH_TASK` 新增 1 行：`TASK_TYPE=EVENT`、`MESSAGE_ID` 对应、`PAYLOAD` 非空（JSON 含 `pushMode=BY_MESSAGE`）
4. `HUB_PUSH_TF_PUSH_RECORD` 有回单行：`SENDNO` 非 0、`VENDOR_MSG_ID` 有值、`STATUS=SUCCESS`
5. 真机通知栏收到（或极光控制台"推送记录"可见）
6. 任务统计：`TOTAL_COUNT`/`SUCCESS_COUNT` 与设备数一致；设备 `LAST_PUSH_SUCCESS_TIME` 被回写

```sql
SELECT ID, TASK_TYPE, STATUS, TOTAL_COUNT, SUCCESS_COUNT, FAIL_COUNT,
       DBMS_LOB.SUBSTR(PAYLOAD, 100, 1) PAYLOAD_HEAD
FROM HUB_PUSH_TF_PUSH_TASK ORDER BY CREATED_TIME DESC FETCH FIRST 5 ROWS ONLY;

SELECT TASK_ID, BATCH_NO, DEVICE_COUNT, SENDNO, VENDOR_MSG_ID, STATUS, ERROR_CODE
FROM HUB_PUSH_TF_PUSH_RECORD ORDER BY SEND_TIME DESC FETCH FIRST 5 ROWS ONLY;
```

### 4.2 BY_ACCOUNT 直投（路径 B：不入消息表，仅推送）

直接向 MQ 投一条消息（不经消息表）：

```bash
rabbitmqadmin -H <mq-host> -u <user> -p <pwd> publish \
  exchange=central.message.delivered.exchange \
  routing_key=central.message.delivered \
  payload='{"eventId":"test-by-account-0001","pushMode":"BY_ACCOUNT","accountIds":["<账号B的accountId>"],"idempotentKey":"t-001","sourceSystem":"EDU","msgType":"1","bizType":"EDU_HOMEWORK","title":"路径B测试","content":"仅通知栏","sendMethod":1,"actualSendTime":"2026-12-02 16:00:00"}'
```

**断言**：推送任务新增 1 行（`PAYLOAD` 含 `BY_ACCOUNT`）且通知栏收到；`HUB_MSG_TF_MESSAGE` **0 新增**（无站内信，符合预期）。

### 4.3 幂等重投（T-07，必测）

把 4.2 的**同一条消息**（同一 `eventId`）再投一次：

**断言**：`HUB_PUSH_TF_PUSH_TASK` 不新增、用户**只收到一次**推送（消费端 Redis `setnx` 拦截）。

### 4.4 事务回滚不发事件（T-06）

构造一条收件人含不存在 accountId 的消息（调 outsiderCreate 应整体报错回滚）：

**断言**：接口失败、`HUB_MSG_TF_MESSAGE`/`TASK` 均 0 新增、无推送。

### 4.5 无设备不告警（T-08）

给"未绑设备的账号 B"发一条定向消息：

**断言**：任务 `STATUS=SUCCESS` 且 `TOTAL_COUNT=0`（**不算失败、不告警**）。

### 4.6 BY_DEVICE 直投（受众扩展）

目标维度两条同级（`registrationIds` / `deviceIds` 二选一必填）；直投 MQ 或调 `/internal/push/send-by-devices`、`/admin/push/send`（扩参）：

```bash
rabbitmqadmin -H <mq-host> -u <user> -p <pwd> publish \
  exchange=central.message.delivered.exchange \
  routing_key=central.message.delivered \
  payload='{"eventId":"test-by-device-0001","pushMode":"BY_DEVICE","registrationIds":["test-rid-0001"],"sourceSystem":"MALL","msgType":"1","bizType":"DEVICE_NOTIFY","title":"设备定向测试","content":"仅通知栏","sendMethod":1,"actualSendTime":"2026-12-03 10:00:00"}'
```

| # | 用例 | 操作 | 断言 |
|---|---|---|---|
| 1 | registrationIds 命中 | 上面 payload（维度一） | 命中设备收到；`TASK` `TASK_TYPE=EVENT`、`PAYLOAD` 含 `BY_DEVICE` |
| 2 | deviceIds 换算命中 | 改传 `deviceIds`（客户端设备标识） | 服务端换算为 rid 后命中，口径同维度一 |
| 3 | 同 deviceId 多 rid 全命中 | 同一 `deviceId` 造 2 个 rid 的行，按 `deviceIds` 发 | 2 行**全部命中** |
| 4 | 不在池剔除 | `registrationIds` 混入 `STATUS=0`/不存在的 rid | 在池的照发；不在池的**剔除并记日志**，不报错 |
| 5 | 两维度同传 | 同时传 `registrationIds` 与 `deviceIds` | 按 `registrationIds` 口径执行（优先级 `registrationIds` > `deviceIds`） |
| 6 | 空目标口径 | API 路径（`/admin/push/send`、`/internal/push/send-by-devices`）目标全空；MQ 路径目标任务全空 | API 报 **23563**；MQ 路径落 `SUCCESS(total=0)`，不告警 |

> `/admin/push/send` 目标三选一：`accountIds` / `registrationIds` / `deviceIds`（优先级 `registrationIds` > `deviceIds` > `accountIds`）。

### 4.7 BROADCAST 广播（受众扩展 + 来源治理）

```bash
rabbitmqadmin ... publish \
  exchange=central.message.delivered.exchange \
  routing_key=central.message.delivered \
  payload='{"eventId":"test-bcast-0001","pushMode":"BROADCAST","sourceSystem":"HUB","msgType":"1","bizType":"ACTIVITY","title":"广播测试","content":"全量触达","sendMethod":1,"actualSendTime":"2026-12-03 10:00:00"}'
```

| # | 用例 | 操作 | 断言 |
|---|---|---|---|
| 1 | MQ 触发全量 | `pushMode=BROADCAST` + `sourceSystem=HUB`（白名单内） | 全量 `STATUS=1` 设备收到，**含匿名（`ACCOUNT_ID` 空）与脱钩设备**；游标 1000/批断点续发 |
| 2 | 来源白名单 | `sourceSystem` 传白名单外值（如 `XXX`） | 进死信（`central.message.delivered.dlx.*`），报 **23572**（`PUSH_BROADCAST_SOURCE_FORBIDDEN`） |
| 3 | 来源频控 | 同 `sourceSystem` 超 6 次/小时 或 20 次/日（默认，键 `push:bcast:h/d`） | 超限进死信 + 告警，报 **23573**（`PUSH_BROADCAST_RATE_LIMITED`），不静默丢弃 |
| 4 | admin 广播不受治理 | `POST /admin/push/broadcast`（`push:broadcast` 权限 + 二次确认） | 正常发送，**不校验来源白名单、不占来源频控** |

### 4.8 `audience` 标记断言（C4 两套规则）

服务端统一下发 `audience` 标记（extras ≤1KB），按推送形态核对下发 extras（可从极光控制台推送内容或客户端日志核对）：

| # | 推送形态 | 断言（extras） | 客户端行为 |
|---|---|---|---|
| 1 | BY_DEVICE | 带 `audience=device` | **不过滤直接展示**（登录与否） |
| 2 | BROADCAST | 带 `audience=broadcast` | **不过滤直接展示**（登录与否） |
| 3 | BY_MESSAGE / BY_ACCOUNT | **不带** `audience`（带 `userId`/`messageId`） | 按本地登录用户过滤（v1 C4 不变） |

> 解绑/登出后广播仍达并展示是**预期行为**（产品文案与断言按此口径）。

---

## 5. L3：定时 / 广播 / 会话失效 / 治理

### 5.1 定时消息（链路见 `app-push-design.md` §5.8 两图）

**操作**：创建 `sendMethod=2`、`scheduledTime=当前+2分钟` 的消息（参照 `edu-message-integration.md` §6.2 实例 2）。

**断言**：
1. 创建后立即查：`SEND_STATUS=1`（PENDING）、**无** `TASK` 行（创建时不推）
2. 到点后 ≤1 分钟（30 秒轮询）：`SEND_STATUS=2` + `ACTUAL_SEND_TIME` 有值 → 推送到达
3. 并发保护：同一消息只会产生 1 个任务（乐观锁）

### 5.2 广播（T-11）

**操作**：`POST /admin/push/broadcast/preview` 记下预计数 → `POST /admin/push/broadcast` 发起广播。

**断言**：
1. `TASK` 行 `TASK_TYPE=BROADCAST`、`CURSOR_ID` 随批次推进
2. `HUB_MSG_TR_MESSAGE_USER` **0 新增**（广播不写收件人表）
3. 代码/请求体无 `audience: all`（极光侧始终按 registration_id 列表推）
4. （可选）发送中途重启 hub → 重启后从 `CURSOR_ID` 续发、已推设备不重复收

### 5.3 会话失效脱钩留池（T-12/T-13）

| 用例 | 操作 | 断言 |
|---|---|---|
| 登出脱钩 | 账号 B 在 App 登出（body 带 `registrationId`） | 其设备**脱钩留池**：账号列清空、`UNBIND_TIME` 有值、**`STATUS` 仍 1**；广播仍可达、账号定向收不到；**同账号另一台设备不受影响**（用例 5 绑的双设备） |
| 缺 rid 登出 | 模拟事件缺 `registrationId`（可直投 MQ 验证） | 只打日志，**0 行变化**（绝不批量脱钩） |
| 机构禁用 | 后台禁用机构 X | 该机构全部设备**脱钩留池**（账号列清空、`UNBIND_TIME` 有值、`STATUS` 仍 1、广播仍可达），其他机构不动 |
| 机构未禁用 | 对仍启用的机构触发 kick | **不发** ORG_KICKED、设备不动 |

登出事件可直投模拟（不必真登出）：

```bash
rabbitmqadmin ... publish exchange=central.push.session.invalid.exchange \
  routing_key=central.push.session.invalid \
  payload='{"eventType":"LOGOUT","accountId":<id>,"registrationId":"test-rid-0001","eventId":"t-logout-1"}'
```

### 5.4 治理 Job（T-14/T-15）

| Job | cron | 测试方法 |
|---|---|---|
| `PushDeviceArchiveJob` | 每天 3:00 | 造数后**临时改 cron 为每分钟**（或写个一次性调用）验证，测完还原 |
| `PushTaskCompensateJob` | 每分钟 | 直接造数等待即可 |
| `ScheduledMessageJob` | 每 30 秒 | 见 5.1，无需干预 |

**造数 SQL**（测试库执行）：

```sql
-- ① 归档对象（物删口径一）：STATUS=0 且 UNBIND_TIME 超 365 天 → 应被物理删除
INSERT INTO HUB_PUSH_TD_DEVICE (ID, ACCOUNT_ID, REGISTRATION_ID, STATUS, UNBIND_TIME, CREATED_TIME)
VALUES (900001, 1, 'test-archive-rid', 0, SYSDATE-400, SYSDATE-400);

-- ② 疑似清单：绑定超 180 天且从未推通 → 只进清单，STATUS 保持 1
INSERT INTO HUB_PUSH_TD_DEVICE (ID, ACCOUNT_ID, REGISTRATION_ID, STATUS, BIND_TIME, CREATED_TIME)
VALUES (900002, 1, 'test-suspicious-rid', 1, SYSDATE-200, SYSDATE-200);

-- ③ 补偿对象：INIT 超 5 分钟 + 有 PAYLOAD → 应被重投（PAYLOAD 换新 eventId）
INSERT INTO HUB_PUSH_TF_PUSH_TASK (ID, TASK_TYPE, STATUS, TITLE, PAYLOAD, CREATED_TIME)
VALUES (900003, 'EVENT', 'INIT', '补偿测试',
        '{"eventId":"old-evt","pushMode":"BY_ACCOUNT","accountIds":["<账号B>"],"sourceSystem":"EDU","msgType":"1","title":"补偿重投","content":"内容","sendMethod":1,"actualSendTime":"2026-12-02 16:00:00"}',
        SYSDATE-1/288);

-- ④ 记录归档：SEND_TIME 超 90 天 → 应被删除
INSERT INTO HUB_PUSH_TF_PUSH_RECORD (ID, TASK_ID, BATCH_NO, DEVICE_COUNT, STATUS, SEND_TIME, CREATED_TIME)
VALUES (900004, 900003, 1, 1, 'SUCCESS', SYSDATE-100, SYSDATE-100);

-- ⑤ 出池对象：匿名/脱钩（ACCOUNT_ID 空）且 LAST_ACTIVE_TIME 超 180 天 → 应转 STATUS=0（天数参数 central.push.device.inactive-pool-out-days）
INSERT INTO HUB_PUSH_TD_DEVICE (ID, REGISTRATION_ID, STATUS, LAST_ACTIVE_TIME, CREATED_TIME)
VALUES (900005, 'test-poolout-rid', 1, SYSDATE-200, SYSDATE-200);

-- ⑥ 归档对象（物删口径二）：STATUS=0 且 UNBIND_TIME IS NULL、LAST_ACTIVE_TIME 超 365 天 → 应被物理删除
INSERT INTO HUB_PUSH_TD_DEVICE (ID, ACCOUNT_ID, REGISTRATION_ID, STATUS, LAST_ACTIVE_TIME, CREATED_TIME)
VALUES (900006, 1, 'test-archive-rid-null-unbind', 0, SYSDATE-400, SYSDATE-400);
COMMIT;
```

**断言**：跑一轮后——① 行被删；② 行仍在且 `STATUS=1`（只进日志清单）；③ 产生重投（账号 B 再次收到"补偿重投"推送，且 `TASK` 不重复补偿）；④ 行被删；⑤ 行转 `STATUS=0`（匿名/脱钩 180 天不活跃出池）且未被删（200 天 < 365 天）；⑥ 行被删（**物删双口径**：`UNBIND_TIME` 超期 或 `UNBIND_TIME IS NULL` 且 `LAST_ACTIVE_TIME` 超期）。

---

## 6. 极光联调注意（L2 的真实推送部分）

1. **7002/1011 实测**（§14 #21 待回填）：故意把设备表某行 `REGISTRATION_ID` 改成伪造值后发推送 → `RECORD` 应记 `PART_INVALID`+错误码并出 `[PUSH-ALARM]` 日志，**设备 STATUS 不变**；把极光返回的原始码回填到设计文档 §14。
2. **限速观察**：`qps-limit` 调成 2，一次 1000 设备的批次发送应明显被节流（不出现连续 429）。
3. **APNs**：iOS 通知需要真实 iOS 设备 + 正确 `apnsProduction`（测试环境应为 false）；Android 厂商通道需极光后台配置。
4. **不接 VIP 设备状态**：测试预期里**没有**"极光自动回报设备失效"这一项——1011 只记 `PART_INVALID`，这是设计行为（§6.6）。

---

## 7. AC → 用例速查（与 push-dev-tasks.md 对照)

| 任务 | 关键 AC | 对应用例 |
|---|---|---|
| T-05 | 换账号单行 / 复活 / 缺 rid 不批量 / register 匿名入池 / 脱钩留池 / 限流 | §3.1 用例 3、4、8~16 |
| T-06 | 回滚不发事件 / 定时到期才推 | §4.4、§5.1 |
| T-07 | MQ 重投只推一次 | §4.3 |
| T-08 | 无设备 SUCCESS(total=0) / 双模式命中 / BY_DEVICE 空目标口径 | §4.5、§4.1/4.2、§4.6 用例 6 |
| T-09 | sendno 复用 / 7002 不写设备 | §6.1（实测） |
| T-10 | TASK/RECORD 两口径 | §4.1 SQL |
| T-11 | 不写收件人表 / 游标续发 / BROADCAST 含匿名脱钩与治理 | §5.2、§4.7 |
| T-12/T-13 | 登出单设备脱钩 / 机构批量脱钩留池 / 缺 rid 只记录 | §5.3 |
| T-14 | 只删超期 STATUS=0（双口径）/ 疑似清单不动 STATUS / 180 天出池 | §5.4 ①②⑤⑥ |
| T-15 | PAYLOAD 重投 / 90 天归档 | §5.4 ③④ |
| T-16 | 预览计数 / 23563 / 权限点 | §3.2 |
| T-17 | Feign 契约 / 路由隔离 | §3.3 + T-18 |

---

## 8. 常见问题排查

| 现象 | 先查什么 |
|---|---|
| 接口成功但没推送 | ① 任务表有没有 TASK 行（没有 → 事件未发，查 MQ 连接/afterCommit 日志）② `PAYLOAD` 是否为空 ③ `RECORD` 的 `ERROR_CODE` |
| 有人没收到 | 该账号设备 `STATUS` 是否 1、`REGISTRATION_ID` 是否最新、App 通知权限；多设备会都推 |
| 推送重复 | 查消费端幂等日志（"幂等拦截"）；再查是否上游重复调了 outsiderCreate（幂等只防"同消息"，不防"同业务两消息"） |
| 定时消息没到点就推了 / 到点没推 | 查 `SEND_STATUS` 与 `SCHEDULED_TIME`；`ScheduledMessageJob` 是否在跑（30 秒轮询） |
| 启动失败提示 masterSecret | 设计行为：appKey 配了就必须配 masterSecret |

---

## 修订记录

| 日期 | 版本 | 说明 |
|---|---|---|
| 2026-12-03 | v1.1 | 按 `push-refactor-design.md` 升版：解绑/登出/机构禁用改"脱钩留池"口径，新增 register / 脱钩限流 / BY_DEVICE / BROADCAST / audience / 生命周期（180 天出池、物删双口径）用例 |
