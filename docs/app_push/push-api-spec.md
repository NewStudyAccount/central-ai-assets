# APP 推送改造新增接口规范

> 文档用途：本次推送改造**新增 / 变更**接口的契约规范，供 App 端、后台前端、外围服务（教育/商城）对接使用。
> 编写日期：2026-12-02
> 状态：**契约 v2（改造定案稿），修订 2026-12-03**。本次变化：`register` 新增（匿名入池）、`bind` 语义收窄（账号关联）、`unbind` 脱钩留池、受众扩 `BY_DEVICE`/`BROADCAST`、新增 internal 两接口（`send-by-devices`/`broadcast`）、错误码 +3。
> 运行时规范：hub 服务已打 springdoc 注解（`@Tag/@Operation/@Schema`），Swagger UI / `/v3/api-docs` 可导出 OpenAPI；本文件是离线版 + 行为语义说明（OpenAPI 表达不了的部分）。
>
> 范围：**HTTP 接口 13 个（新增 12、变更 1）、MQ 契约 2 组**。既有接口（如开放接口 `outsiderCreate`）本次未改，不在本文件内（见 `mall/edu-message-integration.md`）。

---

## 0. 接口总览

| # | 分组 | 方法 | 路径 | 用途 | 鉴权 | 权限点 | 状态 |
|---|---|---|---|---|---|---|---|
| A1a | App 端 | POST | `/api/push/device/register` | 匿名入池/刷新推送设备（永不写账号字段） | **白名单**（免登录放行） | — | **新增** |
| A1b | App 端 | POST | `/api/push/device/bind` | 账号关联（认领/覆盖/刷新归属） | **登录态**（`pmph_token`，保持现状） | — | **新增**（v2 语义收窄） |
| A2 | App 端 | POST | `/api/push/device/unbind` | 脱钩留池（清归属，设备留池收广播） | **白名单**（免登录放行） | — | **新增**（v2 语义改版） |
| A3 | App 端 | POST | `/api/app/auth/logout` | 登出（带 rid 触发脱钩） | 登录态 | — | **变更**（新增 `registrationId` 入参） |
| B1 | 运营后台 | POST | `/admin/push/broadcast/preview` | 广播预览（预计设备数） | 后台登录态 | `push:broadcast` | **新增** |
| B2 | 运营后台 | POST | `/admin/push/broadcast` | 全量广播 | 后台登录态 | `push:broadcast` | **新增** |
| B3 | 运营后台 | POST | `/admin/push/send` | 定向推送（按账号 / 按设备） | 后台登录态 | `push:send` | **新增**（v2 扩参） |
| B4 | 运营后台 | GET | `/admin/push/task/page` | 推送任务分页 | 后台登录态 | `push:task:view` | **新增** |
| B5 | 运营后台 | GET | `/admin/push/record/page` | 发送记录分页 | 后台登录态 | `push:record:view` | **新增** |
| B6 | 运营后台 | GET | `/admin/push/device/page` | 设备绑定查询 | 后台登录态 | `push:device:view` | **新增** |
| C1 | 内部服务 | POST | `/internal/push/send-by-accounts` | 按账号列表推送（Feign） | **无代码鉴权**，靠内网隔离 | — | **新增** |
| C2 | 内部服务 | POST | `/internal/push/send-by-devices` | 按设备列表推送（Feign） | **无代码鉴权**，靠内网隔离 | — | **新增** |
| C3 | 内部服务 | POST | `/internal/push/broadcast` | 业务触发全量广播（Feign） | **无代码鉴权** + 来源白名单/频控 | — | **新增** |
| D1 | MQ | — | `central.message.delivered` | 消息投递事件（BY_MESSAGE / BY_ACCOUNT / BY_DEVICE / BROADCAST） | MQ 连接 | — | **新增/扩展**（v2 扩受众） |
| D2 | MQ | — | `central.push.session.invalid` | 会话失效事件（LOGOUT / ORG_KICKED） | MQ 连接 | — | **新增**（v2 消费端改脱钩留池） |

**路由归属（T-18，Nacos）**：`/api/push/device/register|unbind` 两条→hub（**白名单**，免登录放行）；`/api/push/device/bind`→hub（**登录鉴权，保持现状，不进白名单**）；**其余 `/api/push/**`**→hub（登录鉴权，**不得**加白名单）；`/admin/push/**`→hub（后台鉴权）；`/internal/push/**`→hub（内网隔离，**不得**注册到公网命名空间）。

---

## 1. 通用约定

### 1.1 统一响应包

所有 HTTP 接口返回统一结构（`RspDataEntity`；admin 接口经 `@StandardResp` 自动包装）：

```json
{ "success": true, "code": 0, "msg": "成功", "data": {} }
```

| 字段 | 类型 | 说明 |
|---|---|---|
| `success` | Boolean | 是否成功 |
| `code` | Integer | 业务码，`0` 为成功；失败见 §6 错误码 |
| `msg` | String | 提示信息 |
| `data` | Any | 业务数据，各接口不同（无数据时为 null） |

失败示例：

```json
{ "success": false, "code": 23563, "msg": "推送目标为空（无有效设备）", "data": null }
```

参数校验失败（`@Valid`）返回 400 + 字段级错误信息，**不要重试**。

### 1.2 鉴权

| 分组 | 鉴权方式 | 说明 |
|---|---|---|
| A 组（A1a / A2） | **白名单**（免登录放行，无需 `pmph_token`） | 网关跳过鉴权、不注入身份；`register`/`unbind` 匿名可调。`register` **永不接受也永不写入账号字段**；`unbind` 只做脱钩 |
| A 组（A1b） | **登录态**（`pmph_token`，保持现状） | 网关登录鉴权并注入 userinfo，hub 从 `LoginUserContext` 取身份；无登录态请求被网关拦截。**身份与 tokenHash 均服务端计算**，客户端传的 `accountId`/`appCode`/`tokenHash` 一律忽略 |
| A 组（A3） | 登录态，token 请求头 `pmph_token` | 经网关登录鉴权（`/api/app/auth/logout` 不在白名单） |
| B 组 | 后台登录态 + 权限点 | 权限点编码为占位值（`push:*`），待与权限体系对齐（设计 §14 #24） |
| C 组 | **无代码级鉴权** | 隔离完全依赖 Nacos 路由不对外暴露；上线前必须确认 `/internal/push/**` 仅内网可达；C3 业务广播另受来源白名单 + 频控治理（见 C3） |

### 1.3 公共约束

- 时间格式：`yyyy-MM-dd HH:mm:ss`（JSON 中为字符串）
- ID 类型：Long（雪花 ID）。**前端注意 JS Number 精度**，建议按字符串处理 19 位 ID
- 分页：`pageNum` 默认 1；`pageSize` 不传默认 1000、**上限 200**（超出自动收敛为 200）；传 0/负数回退默认值
- 标题 `title` ≤ 128 字符；正文 `content` ≤ 500 字符（推送接口统一口径，超长报 23564/校验错误）

---

## 2. A 组：App 端接口

> A1a / A2 两条 `/api/push/device/**` 端点在网关白名单（免登录放行）；**A1b `bind` 保持登录态鉴权（不进白名单）**。**设备池 + 账号关联两级模型**：`register` 匿名入池（永不写账号字段）、`bind` 账号关联（身份永远服务端计算）、`unbind` 脱钩留池（清归属、广播照收）。

### A1a 匿名入池/刷新推送设备（新增）

```
POST /api/push/device/register
Content-Type: application/json
（白名单，无需登录态；即使携带 token 也不校验、不使用）
```

实现：`hub/controller/portal/PushDeviceController`（新增 `/register`）+ `manager/PushBindManager`（register 方法）

**请求体**（`PushDeviceRegisterDTO`）：

| 字段 | 类型 | 必填 | 约束 | 说明 |
|---|---|---|---|---|
| `registrationId` | String | ✅ | ≤128 | 极光注册 ID（客户端 SDK 注册获得） |
| `platform` | String | ✅ | ≤16 | `android` / `ios` / `harmony` |
| `deviceId` | String | 否 | ≤128 | 客户端设备标识（Android ID / IDFV / 鸿蒙 ODID） |
| `appVersion` | String | 否 | ≤32 | 客户端版本号 |

> **不接收 `accountId`/`appCode`/`tokenHash`**——`register` **永不接受、也永不写入任何账号字段**（传了也忽略）。账号关联一律走 A1b。

**请求示例**：

```json
{
  "registrationId": "1817aadc1a84e2f0f5a",
  "platform": "android",
  "deviceId": "a1b2c3d4e5f6",
  "appVersion": "1.2.0"
}
```

**响应**：`data` 为 null。

```json
{ "success": true, "code": 0, "msg": "成功", "data": null }
```

**行为语义**（按 `REGISTRATION_ID` upsert，幂等；**永不写入账号字段**）：

| 场景 | 行为 |
|---|---|
| rid 不存在 | 新增**匿名行**：`STATUS=1`、账号列（`ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH`）全空，记 `BIND_TIME` |
| rid 已存在且 `STATUS=1` | 只刷新 `LAST_ACTIVE_TIME/APP_VERSION`（及 `deviceId/platform` 等设备信息），**不动账号列**（防冷启动竞态误清在线用户的归属） |
| rid 已失效（`STATUS=0`） | **复活** `STATUS=1` 并**清空账号列**（转纯匿名，防旧账号残留），记 `BIND_TIME` |
| 票据 / 账号 | 不适用——不看票据、不看账号，即使携带有效 `pmph_token` 也不使用 |

**调用时机**（App 侧）：App 启动拿到 rid 后即可调用（**无需登录**）；rid 变更后重新调用。登录后账号关联走 A1b；同设备多 App 安装各自成行，互不影响。

### A1b 账号关联推送设备（新增，v2 语义收窄为账号关联）

```
POST /api/push/device/bind
Content-Type: application/json
pmph_token: <登录 token>（**必带**，网关登录鉴权——与其他登录接口一致，保持现状）
```

实现：`hub/controller/portal/PushDeviceController` + `manager/PushBindManager`（v2 起仅做账号关联）

**请求体**（`PushDeviceBindDTO`）：

| 字段 | 类型 | 必填 | 约束 | 说明 |
|---|---|---|---|---|
| `registrationId` | String | ✅ | ≤128 | 极光注册 ID（客户端 SDK 注册获得） |
| `platform` | String | ✅ | ≤16 | `android` / `ios` / `harmony` |
| `deviceId` | String | 否 | ≤128 | 客户端设备标识（Android ID / IDFV / 鸿蒙 ODID） |
| `appVersion` | String | 否 | ≤32 | 客户端版本号 |

> 不接收 `accountId`/`appCode`/`tokenHash`——即使传了也会被忽略（身份从登录上下文（网关注入）取，**永远服务端计算**）。

**请求示例**：

```json
{
  "registrationId": "1817aadc1a84e2f0f5a",
  "platform": "android",
  "deviceId": "a1b2c3d4e5f6",
  "appVersion": "1.2.0"
}
```

**响应**：`data` 为 null。

```json
{ "success": true, "code": 0, "msg": "成功", "data": null }
```

**行为语义**（账号关联：登录态下按 `REGISTRATION_ID` upsert 归属，幂等——鉴权与身份获取与 v1 实现一致，现有 upsert 逻辑天然覆盖匿名行认领）：

| 场景 | 行为 |
|---|---|
| 无登录态 | 被网关拦截（401），请求到不了 hub（与其他登录接口同款行为） |
| rid 不存在 | 新增一行：`STATUS=1`、写入当前账号 `ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH`，记 `BIND_TIME` |
| rid 已存在且 `STATUS=1`、同账号 | 刷新 `TOKEN_HASH/LAST_ACTIVE_TIME/APP_VERSION/ORG_ID/ORG_CODE`，`STATUS` 置 1（现状） |
| rid 已存在且 `STATUS=1`、**不同账号** | **覆盖归属**（换账号登录，含 `ORG_*`）：账号/机构/tokenHash 改为当前账号，仍 1 行 |
| rid 已存在、匿名/脱钩行（账号列空） | **认领**：写入当前账号归属 |
| rid 曾失效（`STATUS=0`） | **复活** `STATUS=1` + 归属=当前账号 |
| 切换登录机构后重绑 | `ORG_ID/ORG_CODE` 刷新为当前机构 |

> 红线：`ACCOUNT_ID/USER_ID/ORG_ID/APP_CODE/TOKEN_HASH` **永远服务端计算**（来自登录上下文），任何情况下不信任请求体。

**调用时机**（App 侧）：登录成功后、切换账号/机构后、rid 变更后（App 端 7 个登录后绑定时机不变）。同账号多设备各自绑定，互不影响。

### A2 解绑推送设备（新增，v2 语义改版：脱钩留池）

```
POST /api/push/device/unbind
Content-Type: application/json
（白名单，无需登录态）
```

**请求体**（`PushDeviceUnbindDTO`）：

| 字段 | 类型 | 必填 | 约束 | 说明 |
|---|---|---|---|---|
| `registrationId` | String | 业务必填 | ≤128 | 极光注册 ID。**不加 @NotBlank 强校验**，缺失时服务端只记录事件、**不脱钩** |

**关键行为**（v2 语义改版：**脱钩留池**）：按 `REGISTRATION_ID` 精确**脱钩**——清空 `ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH` + 记 `UNBIND_TIME`，**`STATUS` 保持 1（设备留在池内，不再置 `STATUS=0`）**。脱钩后：**广播/广告/设备级消息照收**，账号定向消息（BY_MESSAGE/BY_ACCOUNT）停止。**rid 缺失时绝不退化为按 tokenHash/accountId 批量脱钩**——只打日志返回成功。对匿名/脱钩行调用为 no-op（只记日志），不会因此出池。脱钩是精确操作，误调不会波及其他设备；重新登录 `bind` 即可恢复账号关联。

接口按 IP + rid 维度限流，超限报 **23571**（见 §6）。

**响应**：`data` 为 null。

### A3 登出（变更：新增 `registrationId` 入参）

```
POST /api/app/auth/logout
Content-Type: application/json
pmph_token: <登录 token>
```

实现：`central-service-user` 的 `AppAuthController.logout`（本次改造在原登出逻辑上追加推送脱钩事件）

**请求体**（`AppLogoutDTO`）：

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| `registrationId` | String | **客户端必传** | 当前设备的极光 rid。缺失时登出成功但**脱钩滞后**（服务端无法定位设备，只打标） |

**行为语义**：登出照旧（SSO 注销 + 清会话）；额外投递 `LOGOUT` 会话失效事件（含 rid）→ hub 侧按 rid **脱钩该设备**（清归属、设备留池继续收广播/广告；同账号其他设备不受影响）。兼容性：老版本 App 不传该字段时接口不报错，仅脱钩不生效（见 `push-app-change-note.md` C3）。

---

## 3. B 组：运营后台接口

> 全部要求后台登录态 + 对应权限点。`broadcast` 属最高危操作（全量用户通知），**前端必须二次确认**，确认页展示 B1 返回的预计设备数。

### B1 广播预览（新增）

```
POST /admin/push/broadcast/preview
```

无请求体。**响应 `data`**（`PushBroadcastPreviewVO`）：

| 字段 | 类型 | 说明 |
|---|---|---|
| `total` | Long | 预计影响设备数（当前 `STATUS=1` 的设备，**含匿名与脱钩设备**） |
| `excludedZombie` | Long | 预计排除的疑似僵尸数（本期不过滤，固定 0） |

```json
{ "success": true, "code": 0, "msg": "成功", "data": { "total": 25320, "excludedZombie": 0 } }
```

### B2 全量广播（新增）

```
POST /admin/push/broadcast
Content-Type: application/json
```

**请求体**（`PushBroadcastDTO`）：

| 字段 | 类型 | 必填 | 约束 | 说明 |
|---|---|---|---|---|
| `title` | String | ✅ | ≤128 | 通知栏标题 |
| `content` | String | ✅ | ≤500 | 通知栏内容 |
| `bizType` | String | 否 | ≤32 | 业务分类（字典 `MSG_BIZ_TYPE`） |
| `extParam` | Map&lt;String,String&gt; | 否 | — | 点击跳转参数（`route`/`bizId`） |

```json
{
  "title": "系统升级维护通知",
  "content": "今晚 22:00-23:00 升级维护，期间服务暂停。",
  "bizType": "ACTIVITY",
  "extParam": { "route": "/pages/message/detail" }
}
```

**响应 `data`**：`taskId`（Long）。

**行为语义**：纯推送（**不入消息表、不写收件人表、无站内信**）；内部建 `TASK(TASK_TYPE=BROADCAST)`，游标分批（1000/批）扫全量有效设备（`STATUS=1`，**含匿名与脱钩设备**），中断后可从 `CURSOR_ID` 续发、不重复推；不用极光 `audience: all`。**不可撤销**，务必先走 B1 二次确认。

### B3 定向推送（新增，v2 扩参：按账号 / 按设备）

```
POST /admin/push/send
Content-Type: application/json
```

**请求体**（`PushSendDTO`）：

| 字段 | 类型 | 必填 | 约束 | 说明 |
|---|---|---|---|---|
| `accountIds` | List&lt;Long&gt; | 三选一必填 | 非空 | 目标**中枢账号 ID** 列表（与 `registrationIds`/`deviceIds` 三选一必填） |
| `registrationIds` | List&lt;String&gt; | 三选一必填 | 非空（超出 1000 自动切片） | 目标设备 rid 列表（BY_DEVICE 维度一，与 `accountIds`/`deviceIds` 三选一必填） |
| `deviceIds` | List&lt;String&gt; | 三选一必填 | 非空 | 客户端设备标识列表（BY_DEVICE 维度二，服务端换算为 rid；与 `accountIds`/`registrationIds` 三选一必填） |
| `title` | String | ✅ | ≤128 | 标题 |
| `content` | String | ✅ | ≤500 | 内容 |
| `bizType` | String | 否 | ≤32 | 业务分类 |
| `extParam` | Map&lt;String,String&gt; | 否 | — | 跳转参数 |

> 目标**三选一必填**：`accountIds`（BY_ACCOUNT）/ `registrationIds` / `deviceIds`（后两者是 BY_DEVICE 的**两条同级目标维度**——按极光注册 ID 查、或按客户端设备标识查，均完整支持，外围后续确认常用哪条）。均空报参数校验错误（400）；同时传时优先级 `registrationIds` > `deviceIds` > `accountIds`（与 D1 推断规则一致）。

**响应 `data`**：`taskId`（Long）。

**行为语义**（按受众分流，编排统一：切片→限速→重试→记录，**无站内信**，同 B2 的留痕口径：任务+记录，任务 `TASK_TYPE=EVENT`）：

| 受众 | pushMode | 目标解析 | 空目标 |
|---|---|---|---|
| `accountIds` | BY_ACCOUNT | 按账号反查已绑定设备（`STATUS=1`） | 目标账号全部无绑定设备 → 报 **23563**（推送目标为空） |
| `registrationIds` | BY_DEVICE（维度一） | 按 `REGISTRATION_ID IN (...) AND STATUS=1` 过滤在池设备（不在池的 rid 剔除并记日志） | 全部不在池 → 报 **23563** |
| `deviceIds` | BY_DEVICE（维度二） | `DEVICE_ID IN (...)` 换算为 rid 后同上（同 `deviceId` 多 rid 全部命中） | 同上 |

> BY_DEVICE 口径面向"这台设备应该看到"的设备级触达，**不承载用户隐私内容**（见 §7）。

### B4 推送任务分页（新增）

```
GET /admin/push/task/page?pageNum=1&pageSize=20&taskType=EVENT&status=SUCCESS&title=升级
```

**查询参数**（`PushTaskPageDTO`）：

| 参数 | 类型 | 说明 |
|---|---|---|
| `pageNum` / `pageSize` | Integer | 分页（默认 1 / 1000，上限 200） |
| `taskId` | Long | 任务 ID（精确） |
| `taskType` | String | `EVENT`（消息触发）/ `BROADCAST`（广播） |
| `status` | String | `INIT/RUNNING/SUCCESS/PART_FAIL/FAIL` |
| `title` | String | 标题模糊 |

**响应 `data`**：分页结构 `{ records: [PushTaskVO], total, size, current }`。

`PushTaskVO` 字段：`id`、`messageId`、`sourceSystem`、`msgType`、`bizType`、`taskType`、`title`、`status`、`totalCount`、`successCount`、`failCount`、`operatorId`、`operatorName`、`startTime`、`endTime`、`createdTime`。

> 统计口径："推到多少设备"看 `totalCount/successCount/failCount`（只记首次尝试）；"某批试了几次"看 B5 记录。

### B5 发送记录分页（新增，排障）

```
GET /admin/push/record/page?taskId=1023456789012345001&status=PART_INVALID
```

**查询参数**（`PushRecordPageDTO`）：`pageNum/pageSize`、`taskId`、`status`（`SUCCESS/FAIL/PART_INVALID`）、`sendno`（Long）。

**响应 `data`**：`{ records: [PushRecordVO], ... }`。

`PushRecordVO` 字段：`id`、`taskId`、`batchNo`、`deviceCount`、`sendno`、`vendorMsgId`（极光 msg_id）、`status`、`invalidCount`、`errorCode`、`errorMsg`、`sendTime`。

### B6 设备绑定查询（新增，排障）

```
GET /admin/push/device/page?accountId=202600000000000102&status=1
```

**查询参数**（`PushDevicePageDTO`）：`pageNum/pageSize`、`accountId`、`registrationId`、`platform`（android/ios/harmony）、`status`（1 有效 / 0 失效）。

**响应 `data`**：`{ records: [PushDeviceVO], ... }`。

`PushDeviceVO` 字段：`id`、`accountId`、`userId`、`orgId`、`orgCode`、`registrationId`、`deviceId`、`platform`、`appCode`、`appVersion`、`status`、`bindTime`、`unbindTime`、`lastActiveTime`、`lastPushSuccessTime`。

---

## 4. C 组：内部服务接口（Feign 契约）

### C1 按账号列表推送（新增）

```
POST /internal/push/send-by-accounts
Content-Type: application/json
```

实现：`hub/controller/internal/InternalPushController`；Feign 客户端 `central-internal-hub/PushFeignClient`（`contextId = pushFeignClient`），请求/响应模型 `PushSendByAccountsReq/Resp`。

**请求体**（`PushSendByAccountsDTO`）：

| 字段 | 类型 | 必填 | 约束 | 说明 |
|---|---|---|---|---|
| `accountIds` | List&lt;Long&gt; | ✅ | 非空 | 目标账号 ID 列表 |
| `title` | String | ✅ | ≤128 | 标题 |
| `content` | String | ✅ | ≤500 | 内容 |
| `bizType` | String | 否 | ≤32 | 业务分类 |
| `bizId` | String | 否 | — | 业务对象 ID（并入跳转参数） |
| `extParam` | Map&lt;String,String&gt; | 否 | — | 跳转参数（`route` 等） |
| `idempotentKey` | String | 否 | ≤128 | 调用方幂等键（仅留痕，中枢不据此去重） |

```json
{
  "accountIds": [202600000000000102, 202600000000000103],
  "title": "新作业提醒",
  "content": "您有一份新作业，请于明日前完成。",
  "bizType": "EDU_HOMEWORK",
  "bizId": "hw-8899",
  "extParam": { "route": "/pages/homework/detail" }
}
```

**响应 `data`**：`{ "taskId": 1023456789012345002 }`。

**行为语义**：与 B3 同一套定向发送编排（反查设备→切片→限速→重试→记录），任务 `TASK_TYPE=EVENT`、`PAYLOAD` 存 `BY_ACCOUNT` 快照（与外围直接发 MQ 同构，可补偿重投）。目标为空报 23563。

**调用方须知**：① 该接口**无代码级鉴权**，只允许内网服务调用；② 同步返回 `taskId` 仅代表任务已创建，实际发送异步完成（查 B4/B5 跟踪）；③ 需要站内信的场景不要用本接口，走开放接口 `outsiderCreate`。

### C2 按设备列表推送（新增）

```
POST /internal/push/send-by-devices
Content-Type: application/json
```

实现：`hub/controller/internal/InternalPushController`（新增 `/send-by-devices`）；Feign 客户端 `central-internal-hub/PushFeignClient`（`contextId = pushFeignClient`），请求/响应模型 `PushSendByDevicesReq/Resp`。

**请求体**（`PushSendByDevicesDTO`）：

| 字段 | 类型 | 必填 | 约束 | 说明 |
|---|---|---|---|---|
| `registrationIds` | List&lt;String&gt; | 二选一必填 | 非空 | 目标设备极光 rid 列表（与 `deviceIds` 二选一必填） |
| `deviceIds` | List&lt;String&gt; | 二选一必填 | 非空 | 客户端设备标识列表（服务端换算为 rid 后同上；同 `deviceId` 多 rid 全部命中） |
| `title` | String | ✅ | ≤128 | 标题 |
| `content` | String | ✅ | ≤500 | 内容 |
| `bizType` | String | 否 | ≤32 | 业务分类 |
| `bizId` | String | 否 | — | 业务对象 ID（并入跳转参数） |
| `extParam` | Map&lt;String,String&gt; | 否 | — | 跳转参数（`route` 等） |
| `idempotentKey` | String | 否 | ≤128 | 调用方幂等键（仅留痕，中枢不据此去重） |

> `registrationIds` 与 `deviceIds` **二选一必填**——BY_DEVICE 的**两条同级目标维度**（按极光注册 ID 查 / 按客户端设备标识查），均完整支持，外围后续确认常用哪条；同时传时按 `registrationIds` 口径执行。

```json
{
  "registrationIds": ["1817aadc1a84e2f0f5a", "2b3c4d5e6f7a8b9c0d1e"],
  "title": "设备激活成功",
  "content": "本设备已完成推送通道激活。",
  "bizType": "DEVICE_NOTIFY",
  "bizId": "act-20261203",
  "extParam": { "route": "/pages/device/status" },
  "idempotentKey": "mall-device-act-20261203-001"
}
```

**响应 `data`**：`{ "taskId": 1023456789012345003 }`。

**行为语义**：与 C1 同一套定向发送编排（受众解析→切片→限速→重试→记录），任务 `TASK_TYPE=EVENT`、`PAYLOAD` 存 `BY_DEVICE` 快照（与 MQ 直投同构，可补偿重投）。目标解析 = `REGISTRATION_ID IN (...) AND STATUS=1`（`deviceIds` 先换算为 rid）；**不在池的 rid 剔除并记日志**；全部不在池报 **23563**。单次目标按 1000/批切片。

**调用方须知**：① 该接口**无代码级鉴权**，只允许内网服务调用；② 同步返回 `taskId` 仅代表任务已创建，实际发送异步完成（查 B4/B5 跟踪）；③ 语义是"这台设备应该看到"（设备激活回执、定向补推、灰度测试等），**禁止承载用户隐私内容**（见 §7）；④ 需要站内信的场景不要用本接口，走开放接口 `outsiderCreate`。

### C3 业务触发全量广播（新增）

```
POST /internal/push/broadcast
Content-Type: application/json
```

实现：`hub/controller/internal/InternalPushController`（新增 `/broadcast`）；Feign 客户端 `central-internal-hub/PushFeignClient`（`contextId = pushFeignClient`），请求/响应模型 `PushBroadcastReq/Resp`。

**请求体**（`PushInternalBroadcastDTO`）：

| 字段 | 类型 | 必填 | 约束 | 说明 |
|---|---|---|---|---|
| `sourceSystem` | String | ✅ | ≤32 | 来源系统标识（如 `HUB`/`ADS`/`MALL`/`EDU`）。**须在广播来源白名单内**（Nacos `central.push.broadcast.allowed-sources`），否则报 **23572** |
| `title` | String | ✅ | ≤128 | 通知栏标题 |
| `content` | String | ✅ | ≤500 | 通知栏内容 |
| `bizType` | String | 否 | ≤32 | 业务分类（字典 `MSG_BIZ_TYPE`） |
| `extParam` | Map&lt;String,String&gt; | 否 | — | 点击跳转参数（`route`/`bizId`） |

```json
{
  "sourceSystem": "ADS",
  "title": "双十二活动预告",
  "content": "12 月 12 日全场活动即将开启，敬请关注。",
  "bizType": "ACTIVITY",
  "extParam": { "route": "/pages/activity/index" }
}
```

**响应 `data`**：`{ "taskId": 1023456789012345004 }`。

**行为语义**：业务触发全量广播，与 B2 同一套广播执行内核（纯推送：**不入消息表、不写收件人表、无站内信**；游标分批 1000/批 + `CURSOR_ID` 断点续发；目标 = 全量 `STATUS=1`，**含匿名与脱钩设备**；不用极光 `audience: all`），内部建 `TASK(TASK_TYPE=BROADCAST)`、`PAYLOAD` 存 `BROADCAST` 快照（可补偿重投）。**广播治理**：① `sourceSystem` 须在 Nacos 广播来源白名单内（越权报 **23572**）；② 按来源频次限额（每小时/每日，配置化），超限进死信 + 告警、报 **23573**，不静默丢弃；③ 每次广播留痕（来源/eventId/预估与实际设备数）。**不可撤销**。

**调用方须知**：① 该接口**无代码级鉴权**，只允许内网服务调用；② 同步返回 `taskId` 仅代表任务已创建，实际发送异步完成（查 B4/B5 跟踪）；③ 仅限广告/全局事件类内容（升级公告、活动、运维通知），**禁止承载用户隐私内容**（见 §7）；④ 双通道等价：也可投 MQ `central.message.delivered`（`pushMode=BROADCAST`）触发——MQ 异步为主，本接口供同步预检/小规模触发；⑤ 需要站内信的场景不要用本接口，走开放接口 `outsiderCreate`。

---

## 5. D 组：MQ 契约（异步）

> 命名规则（`MqBizEnum` 派生）：交换机 `{prefix}.exchange`（topic）、队列 `{prefix}.queue`、路由键 `{prefix}`，死信 `{prefix}.dlx.*`。

### D1 消息投递事件 `central.message.delivered`

| 项 | 值 |
|---|---|
| 交换机 / 路由键 | `central.message.delivered.exchange` / `central.message.delivered` |
| 队列 / 死信 | `central.message.delivered.queue` / `central.message.delivered.dlx.exchange` + `.dlx.queue` |
| 消息体 | JSON，字段即下表键名；消费端 hub（`MessageDeliveredListener`） |
| 幂等 | `eventId` 唯一（消费端 Redis setnx，TTL 24h），同 eventId 只推一次 |

| 字段 | 必填 | 说明 | 适用模式 |
|---|---|---|---|
| `eventId` | ✅ | 事件唯一 ID（UUID），幂等键 | 通用 |
| `pushMode` | ✅ | `BY_MESSAGE` / `BY_ACCOUNT` / `BY_DEVICE` / `BROADCAST`（v2 扩值；生产端显式传，见下方推断规则） | 通用 |
| `messageId` | 模式必填 | 消息主键（收件人回查指针） | BY_MESSAGE |
| `sendScopeType` / `recipientCount` | 否 | 范围类型 / 收件人计数 | BY_MESSAGE |
| `accountIds` | 模式必填 | 目标账号 ID 列表（≤1000 建议） | BY_ACCOUNT |
| `registrationIds` | 二选一必填（与 `deviceIds`） | 目标设备 rid 列表（≤1000/批，超出拆事件） | BY_DEVICE（维度一） |
| `deviceIds` | 二选一必填（与 `registrationIds`） | 客户端设备标识列表（服务端换算为 rid 后同 `registrationIds`；同 `deviceId` 多 rid 全部命中） | BY_DEVICE（维度二） |
| `audienceFilter` | 否 | 圈选过滤对象：`platform` / `appVersion` / `minAppVersion`（灰度、单端公告） | BROADCAST / BY_DEVICE（可选） |
| `idempotentKey` | 否 | 投递方去重键（仅留痕） | BY_ACCOUNT / BY_DEVICE |
| `sourceSystem` | ✅ | 来源 appCode（如 `EDU`/`MALL`/`HUB`）；BROADCAST 须在广播来源白名单内 | 通用 |
| `msgType` | ✅ | `"1"` 通知 / `"2"` 系统 | 通用 |
| `bizType` | 建议 | 字典 `MSG_BIZ_TYPE` 项值 | 通用 |
| `title` / `content` | ✅ | 通知栏标题/摘要（content ≤500 字） | 通用 |
| `sendMethod` | ✅ | 1=立即（BY_ACCOUNT / BY_DEVICE / BROADCAST 只支持立即） | 通用 |
| `actualSendTime` | ✅ | 触发时间 `yyyy-MM-dd HH:mm:ss` | 通用 |
| `extParam` | 否 | `{route, bizId}` 点击跳转 | 通用 |

> - **推断规则（仅兼容用）**：`pushMode` 为空时按字段推断——`registrationIds`/`deviceIds` 非空→`BY_DEVICE`（优先级 `registrationIds` > `deviceIds`）；`accountIds` 非空→`BY_ACCOUNT`；`messageId` 非空→`BY_MESSAGE`；否则→`BROADCAST`。**生产端必须显式传 `pushMode`**，推断只作老事件兼容。
> - BROADCAST 不带任何目标字段 = 全量 `STATUS=1` 设备（**含匿名与脱钩设备**）；`audienceFilter` 可按平台/版本圈选。
> - **BROADCAST 消费治理**：`sourceSystem` 须在 Nacos 广播来源白名单 `central.push.broadcast.allowed-sources`（如 `HUB`/`ADS`/`MALL`/`EDU`）内，越权报 **23572**；按来源频次限额，超限进死信 + 告警、报 **23573**（不静默丢弃）。
> - **BY_DEVICE / BROADCAST 禁止承载用户隐私内容**（会触达匿名/脱钩设备），见 §7。

JSON 示例：案例一（BY_MESSAGE）/ 案例二（BY_ACCOUNT）见 `app-push-design.md` §5.6 与 `edu-message-integration.md` §6.3/§6.4（不重复）；案例三 / 案例四如下。

**案例三（BY_DEVICE，按设备定向）**：

```json
{
  "eventId": "d3e4f5a6-7b8c-9d0e-a1b2-c3d4e5f6a7b8",
  "pushMode": "BY_DEVICE",
  "registrationIds": ["1817aadc1a84e2f0f5a", "2b3c4d5e6f7a8b9c0d1e"],
  "sourceSystem": "MALL",
  "msgType": "1",
  "bizType": "DEVICE_NOTIFY",
  "title": "设备激活成功",
  "content": "本设备已完成推送通道激活。",
  "sendMethod": 1,
  "actualSendTime": "2026-12-03 10:00:00",
  "extParam": { "route": "/pages/device/status" },
  "audienceFilter": { "platform": "android" },
  "idempotentKey": "mall-device-act-20261203-001"
}
```

> 目标维度**二选一**（两条同级，外围后续确认常用哪条）：示例按维度一 `registrationIds`（极光注册 ID）；按维度二定向时改传 `deviceIds`（客户端设备标识，如 `"deviceIds": ["a1b2c3d4e5f6"]`），其余字段相同。两者不要同时传（同时传按 `registrationIds`）。

**案例四（BROADCAST，全量广播）**：

```json
{
  "eventId": "e4f5a6b7-8c9d-0e1f-a2b3-c4d5e6f7a8b9",
  "pushMode": "BROADCAST",
  "sourceSystem": "ADS",
  "msgType": "1",
  "bizType": "ACTIVITY",
  "title": "双十二活动预告",
  "content": "12 月 12 日全场活动即将开启，敬请关注。",
  "sendMethod": 1,
  "actualSendTime": "2026-12-03 10:00:00",
  "extParam": { "route": "/pages/activity/index" },
  "audienceFilter": { "minAppVersion": "1.2.0" }
}
```

### D2 会话失效事件 `central.push.session.invalid`

| 项 | 值 |
|---|---|
| 交换机 / 路由键 | `central.push.session.invalid.exchange` / `central.push.session.invalid` |
| 队列 / 死信 | `central.push.session.invalid.queue` / `.dlx.exchange` + `.dlx.queue` |
| 生产端 | `central-service-user`（登出 / 机构禁用剔除） |
| 消费端 | hub（`SessionInvalidListener` → 脱钩设备，v2 语义：清归属留池） |

**LOGOUT 载荷**（登出，按 rid 精确脱钩）：

```json
{
  "eventType": "LOGOUT",
  "eventId": "b1c2d3e4-...",
  "accountId": 202600000000000102,
  "registrationId": "1817aadc1a84e2f0f5a",
  "tokenHash": "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `eventType` | ✅ | 固定 `LOGOUT` |
| `eventId` | ✅ | 事件唯一 ID（消费端幂等） |
| `accountId` | ✅ | 账号 ID（仅日志用） |
| `registrationId` | ✅ | 设备 rid。**缺失时消费端只记录、不脱钩**（绝不批量清归属） |
| `tokenHash` | 否 | 辅助诊断，不参与脱钩判定 |

**ORG_KICKED 载荷**（机构禁用/删除，按 `ORG_ID` 批量脱钩，**不带 rid**）：

```json
{
  "eventType": "ORG_KICKED",
  "eventId": "c2d3e4f5-...",
  "orgId": 3001,
  "orgCode": "MDXX",
  "deleted": false
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `eventType` | ✅ | 固定 `ORG_KICKED` |
| `eventId` | ✅ | 幂等键 |
| `orgId` | ✅ | 机构 ID（脱钩依据） |
| `orgCode` | 否 | 机构编码（日志用） |
| `deleted` | Boolean | 机构是否已删除 |

> **消费端语义（v2：脱钩留池）**：`LOGOUT` 按 rid 清空 `ACCOUNT_ID/USER_ID/ORG_ID/ORG_CODE/TOKEN_HASH` + 记 `UNBIND_TIME`；`ORG_KICKED` 按 `ORG_ID` 批量清空归属列（匿名行无 `ORG_ID` 不受影响）。两者均 **`STATUS` 保持 1**——设备留池继续收广播/广告，账号定向消息停止。
>
> 两个事件都是**用户会话域专用**，其他系统不要投递；`LOGOUT` 由登出接口自动产生，外部无需手工投。

---

## 6. 错误码（推送域 23560~23589）

| code | 常量 | 含义 | 典型触发 | 处理建议 |
|---|---|---|---|---|
| 23560 | `PUSH_REGISTRATION_ID_REQUIRED` | 推送注册 ID 不能为空 | 注册/绑定/解绑缺 rid | 补参，不重试 |
| 23561 | `PUSH_PLATFORM_UNSUPPORTED` | 推送平台不支持 | platform 非法 | 核对取值 |
| 23562 | `PUSH_DEVICE_NOT_FOUND` | 设备绑定关系不存在 | 解绑/查询无记录 | 确认 rid |
| 23563 | `PUSH_TARGET_EMPTY` | 推送目标为空（无有效设备） | send/internal 目标无绑定设备 | 核对账号与绑定 |
| 23564 | `PUSH_CONTENT_TOO_LONG` | 推送内容超长 | content >500 | 截断 |
| 23565 | `PUSH_TASK_NOT_FOUND` | 推送任务不存在 | 查询 taskId 错误 | 核对 ID |
| 23566 | `PUSH_TASK_STATUS_INVALID` | 任务状态不允许该操作 | 状态机冲突 | 查任务状态 |
| 23567 | `PUSH_SEND_FAILED` | 推送发送失败 | 编排失败 | 查 RECORD 明细 |
| 23568 | `PUSH_AUTH_FAILED` | 推送鉴权失败（appKey/masterSecret 无效） | 极光 7002 类配置事故 | **告警**，核对两端 appKey 一致 |
| 23569 | `PUSH_RATE_LIMITED` | 推送频率超限 | 极光 2008 | 自动退避重试中 |
| 23570 | `PUSH_SOURCE_NOT_CONFIGURED` | 来源系统未配置推送通道 | 来源 appCode 无配置 | 补配置 |
| 23571 | `PUSH_BIND_RATE_LIMITED` | 绑定/解绑频率超限 | register/unbind 超限流（IP + rid 维度） | 稍后重试 |
| 23572 | `PUSH_BROADCAST_SOURCE_FORBIDDEN` | 来源无广播权限 | BROADCAST 来源不在 `central.push.broadcast.allowed-sources` 白名单 | 联系管理员加白名单 |
| 23573 | `PUSH_BROADCAST_RATE_LIMITED` | 广播频率超限 | 同来源广播超频控 | 进死信 + 告警，人工介入 |

> 23574~23589 预留。参数校验错误走 400 + 字段提示，不在本表。

---

## 7. 边界与非目标（对接前须知）

- **无 heartbeat 接口**：设备活跃度只靠 `register`/`bind` 刷新（`LAST_ACTIVE_TIME`），不提供心跳端点
- **无"取消/改期定时消息"接口**：定时消息创建后不可撤（待确认项，见教育稿 §13-6）
- **无送达/点击回执**：拿不到"用户是否点开通知"
- **推送结果不回写消息表**：`SEND_STATUS` 与推送成败是两套口径
- 既有开放接口 `POST /hub/openapi/v1/message/outsiderCreate` **本次未改**（见 `mall-message-integration.md` / `edu-message-integration.md`）
- **解绑 = 脱钩留池**：解绑/登出只清空账号归属（账号定向消息停止），设备仍在池内，**广播/广告/设备级消息照收**（v2 口径，见 A2）
- **BY_DEVICE / BROADCAST 禁止承载用户隐私内容**：这两类受众会触达匿名与脱钩设备（可能不属于任何登录用户）；用户隐私消息必须走 BY_MESSAGE / BY_ACCOUNT
- **无"设备出池"接口**：服务端不提供把设备移出推送池的端点；用户想彻底停止推送，关闭客户端系统通知权限即可

---

## 附录：curl 速查

```bash
# A1a 匿名入池（白名单，无需 token）
curl -X POST 'http://<gateway>/api/push/device/register' -H 'Content-Type: application/json' \
  -d '{"registrationId":"1817aadc1a84e2f0f5a","platform":"android","appVersion":"1.2.0"}'

# A1b 账号关联（登录态接口，必带 pmph_token；保持现状，不进白名单）
curl -X POST 'http://<gateway>/api/push/device/bind' -H 'Content-Type: application/json' \
  -H 'pmph_token: <token>' \
  -d '{"registrationId":"1817aadc1a84e2f0f5a","platform":"android","appVersion":"1.2.0"}'

# A2 解绑（脱钩留池；白名单，无需 token）
curl -X POST 'http://<gateway>/api/push/device/unbind' -H 'Content-Type: application/json' \
  -d '{"registrationId":"1817aadc1a84e2f0f5a"}'

# B1 广播预览 → B2 二次确认后广播
curl -X POST 'http://<gateway>/admin/push/broadcast/preview' -H '<后台登录态>'
curl -X POST 'http://<gateway>/admin/push/broadcast' -H '<后台登录态>' \
  -H 'Content-Type: application/json' -d '{"title":"...","content":"..."}'

# B3 定向推送（accountIds / registrationIds 二选一）
curl -X POST 'http://<gateway>/admin/push/send' -H '<后台登录态>' \
  -H 'Content-Type: application/json' \
  -d '{"accountIds":[202600000000000102],"title":"...","content":"..."}'
curl -X POST 'http://<gateway>/admin/push/send' -H '<后台登录态>' \
  -H 'Content-Type: application/json' \
  -d '{"registrationIds":["1817aadc1a84e2f0f5a"],"title":"...","content":"..."}'

# B4~B6 分页
curl 'http://<gateway>/admin/push/task/page?status=SUCCESS' -H '<后台登录态>'

# C1 内部 Feign（内网直调 hub）
curl -X POST 'http://<hub>:<port>/internal/push/send-by-accounts' \
  -H 'Content-Type: application/json' \
  -d '{"accountIds":[202600000000000102],"title":"...","content":"..."}'

# C2 按设备推送（内网直调 hub）
curl -X POST 'http://<hub>:<port>/internal/push/send-by-devices' \
  -H 'Content-Type: application/json' \
  -d '{"registrationIds":["1817aadc1a84e2f0f5a"],"title":"...","content":"..."}'

# C3 业务触发全量广播（内网直调 hub；sourceSystem 须在广播来源白名单内）
curl -X POST 'http://<hub>:<port>/internal/push/broadcast' \
  -H 'Content-Type: application/json' \
  -d '{"sourceSystem":"ADS","title":"...","content":"..."}'
```

---

## 附：与其他文档的关系

| 文档 | 覆盖 |
|---|---|
| `app-push-design.md` | 设计与验收标准（本规范的行为语义出处） |
| `push-dev-tasks.md` | 任务拆解（本规范接口的任务归属：A→T-05/T-12，B→T-16，C→T-17，D→T-06/T-07/T-12） |
| `push-app-change-note.md` | App 端调用契约（A1a~A3 的客户端侧改造细节） |
| `push-test-verification.md` | 各接口的测试用例与验证 SQL |
| `edu/mall-message-integration.md` | 外围写入路径（`outsiderCreate` 与 D1 直投的使用指引） |
