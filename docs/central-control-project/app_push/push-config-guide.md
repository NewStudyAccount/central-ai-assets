# APP 推送配置说明（中枢后端 hub）

> 文档用途：推送功能全部运行时配置的说明与配置指引，供开发、运维在各环境落地。
> 编写日期：2026-12-02
> 修订记录：2026-12-03 按 `push-refactor-design.md` 升版（register/unbind 白名单化、新增推送配置项与广播治理、生命周期口径）。
> 适用服务：`central-service-hub`（端口 8203）
> 配置定义位置：极光通道 `central-thirdparty/central-thirdparty-push/.../PushProperties.java`（前缀 `central.push.jpush`）；推送行为/治理配置（`central.push.device.*` / `central.push.broadcast.*`）在 hub 内 `@Value` 读取（见 §3）
>
> 一句话：**需要配的东西很少——极光密钥 2 项 + 行为参数（均有默认值）+ 网关 3 条路由 + 白名单 2 条（register/unbind）**；其余（MQ 拓扑、幂等、重试、切片、定时）全部是代码内固定值，不需要也不允许在配置中心改。

---

## 1. 配置全景

| 配置域 | 配置键/内容 | 配在哪 | 谁负责 | 必配？ |
|---|---|---|---|---|
| **极光通道** | `central.push.jpush.*`（6 项） | hub 的 Nacos 配置 | 运维（密钥）+ 后端（参数） | 密钥 2 项必配，其余有默认 |
| **推送行为/治理** | `central.push.device.*`（3 项）、`central.push.broadcast.*`（3 项） | hub 的 Nacos 配置 | 后端（默认值）+ 运维（按需覆盖） | 否，**均有代码默认值**（见 §3） |
| **网关路由** | `/api/push/**`、`/admin/push/**`、`/internal/push/**` + **白名单 2 条**（register/unbind） | Nacos `central-gateway.yaml` | 运维（T-18） | ✅ 必配 |
| **MQ 连接** | `spring.rabbitmq.*`（与既有服务共用，推送未新增） | hub 的 Nacos 配置 | 运维（已有） | ✅ 已有 |
| **MQ 拓扑** | 交换机/队列/死信名 | **代码固定**（`MqBizEnum` 派生） | — | 不可配 |
| **调度与策略** | cron、幂等 TTL、批大小、重试次数 | **代码固定** | — | 不可配 |

---

## 2. 极光通道配置 `central.push.jpush.*`（核心）

### 2.1 配置项详解

| 配置键 | 类型 | 默认值 | 必填 | 说明 |
|---|---|---|---|---|
| `app-key` | String | 无 | ✅ | 极光应用 AppKey。**缺失时推送客户端不装配**（hub 照常启动，推送不生效） |
| `master-secret` | String | 无 | ✅ | 极光 Master Secret。**只允许存 Nacos 加密配置**，不落代码库/镜像（安全红线） |
| `apns-production` | boolean | `true` | 否 | iOS APNs 环境：`true`=生产证书，`false`=开发证书。**测试环境必须显式置 false**，否则 iOS 测试包收不到推送 |
| `time-to-live` | long（秒） | `86400` | 否 | 离线消息保留时长，映射极光 `options.time_to_live`。极光普通套餐上限 3 天（259200） |
| `qps-limit` | double | `5.0` | 否 | 发送限速（批间节流），广播与定向共用。调大可加速但注意极光侧配额 |
| `connect-timeout` | int（毫秒） | `5000` | 否 | HTTP 连接/读超时（两者共用此值） |

### 2.2 配置示例（Nacos，hub 服务的 dataId）

```yaml
central:
  push:
    jpush:
      app-key: a1b2c3d4e5f6a7b8c9d0e1f2          # 极光控制台「应用设置」获取
      master-secret: 请使用 Nacos 加密配置项      # 配置加密（cipher）后填入
      apns-production: false                     # 测试环境 false；生产 true
      time-to-live: 86400
      qps-limit: 5.0
      connect-timeout: 5000
```

**环境变量等价形式**（Spring relaxed binding，容器化部署可用）：

```bash
CENTRAL_PUSH_JPUSH_APPKEY=...
CENTRAL_PUSH_JPUSH_MASTERSECRET=...
CENTRAL_PUSH_JPUSH_APNSPRODUCTION=false
CENTRAL_PUSH_JPUSH_TIMETOLIVE=86400
CENTRAL_PUSH_JPUSH_QPSLIMIT=5.0
CENTRAL_PUSH_JPUSH_CONNECTTIMEOUT=5000
```

优先级：环境变量 > Nacos > 代码默认值（Spring 标准优先级）。

### 2.3 装配行为（三种状态，启动期判定）

| 配置状态 | 行为 | 表现 |
|---|---|---|
| `app-key` 未配置 | **不装配** `JPushClient` | hub 正常启动；推送任务会因"通道未启用"失败/跳过（`23570` 语义） |
| `app-key` 配了、`master-secret` 缺失 | **启动快速失败**（`IllegalStateException`） | 启动报错并指明缺 masterSecret——这是设计行为（§11 快速失败），不要绕过 |
| 两者齐备 | 正常装配 | 推送可用 |

> 注：无论哪种状态**都不影响 hub 的消息中心、绑定等其他功能**——`PushSendManager` 通过 `ObjectProvider<JPushClient>` 拿客户端，未装配时优雅降级。

### 2.4 启动自检

部署后按序确认：

```bash
# ① 启动日志无 IllegalStateException（半配置快速失败）
# ② （已配密钥时）日志出现推送客户端装配/或直接发一次测试推送
# ③ 测试推送验证：走 push-test-verification.md §3.3 internal 接口发一条，设备收到即通道 OK
```

---

## 3. 推送行为与广播治理配置（P4 新增，均有代码默认值）

### 3.1 推送配置项

> 以下 6 项**均有代码默认值，Nacos 可覆盖**——不配置即按默认值运行，仅在需要调整行为时覆盖。

| 配置键 | 默认值 | 说明 | 所属场景 |
|---|---|---|---|
| `central.push.broadcast.allowed-sources` | `HUB,ADS` | 业务广播（MQ `pushMode=BROADCAST` / `/internal/push/broadcast`）**来源白名单**，逗号分隔；`sourceSystem` 不在白名单 → 进死信、报 **23572** | 广播治理（来源白名单） |
| `central.push.broadcast.rate-limit-hourly` | `6` | 同一来源每小时广播次数上限，超限报 **23573** | 广播治理（频控） |
| `central.push.broadcast.rate-limit-daily` | `20` | 同一来源每日广播次数上限，超限报 **23573** | 广播治理（频控） |
| `central.push.device.rate-limit-per-minute` | `10` | `register`/`unbind` 限流阈值（次数） | 绑定域限流（超限报 **23571**） |
| `central.push.device.rate-limit-window-seconds` | `60` | `register`/`unbind` 限流窗口（秒），与上一项配套（默认 10 次/分钟，IP + rid 维度） | 绑定域限流（超限报 **23571**） |
| `central.push.device.inactive-pool-out-days` | `180` | 出池天数：匿名/脱钩（`ACCOUNT_ID IS NULL`）且 `LAST_ACTIVE_TIME` 超该天数置 `STATUS=0`（物删另按 365 天口径，见 `push-refactor-design.md` §5.2） | 设备生命周期 |

配置示例（Nacos，hub 服务的 dataId，按需覆盖；不配则全按默认值）：

```yaml
central:
  push:
    broadcast:
      allowed-sources: HUB,ADS        # 业务广播来源白名单（越权 23572）
      rate-limit-hourly: 6            # 同来源每小时广播上限（超限 23573）
      rate-limit-daily: 20            # 同来源每日广播上限（超限 23573）
    device:
      rate-limit-per-minute: 10       # register/unbind 限流（超限 23571）
      rate-limit-window-seconds: 60   # 限流窗口（秒）
      inactive-pool-out-days: 180     # 匿名/脱钩设备出池天数
```

### 3.2 广播治理配置说明（业务广播；admin 广播不受治理）

- **来源白名单（23572）**：业务触发的广播（MQ `pushMode=BROADCAST` / `/internal/push/broadcast`）的 `sourceSystem` 须在 `central.push.broadcast.allowed-sources` 内（如 `HUB`/`ADS`/`MALL`/`EDU`）；越权**拒绝并进死信**、报 **23572**（`PUSH_BROADCAST_SOURCE_FORBIDDEN`），处理口径 = 联系管理员加白名单。
- **频控（23573）**：同一来源按每小时/每日限额（上表两参数）计数，超限**进死信 + 告警**、报 **23573**（`PUSH_BROADCAST_RATE_LIMITED`）——**不静默丢弃**，需人工介入（查死信/审计留痕后重投）。
- **admin 广播不受治理**：`/admin/push/broadcast`（运营后台）不走来源白名单与频控——**业务触发才管，admin 广播不受限**，靠权限点 `push:broadcast` + 二次确认管控。
- 每次广播留痕（操作人/来源/eventId/预估与实际设备数），供 23572/23573 排障与审计。

---

## 4. 网关路由配置（Nacos `central-gateway.yaml`，T-18）

| 路由 | 指向 | 鉴权要求 | 红线 |
|---|---|---|---|
| `/api/push/device/register`、`/api/push/device/unbind` | hub | **白名单（免登录放行）** | **这两条加白名单**：register 匿名入池（永不写账号字段）、unbind 脱钩留池（只清归属、`STATUS` 保持 1） |
| `/api/push/device/bind` | hub | 登录鉴权（`pmph_token`，保持现状） | **不得加白名单**（bind 走登录态，身份服务端计算）——否则未登录可绑错账号 |
| 其余 `/api/push/**` | hub | 登录鉴权（`pmph_token`） | **不得加白名单** |
| `/admin/push/**` | hub | 后台登录态 + 权限点 | 权限点编码待对齐（#24） |
| `/internal/push/**` | hub | **无代码鉴权** | **必须内网隔离，不得注册到公网命名空间** |

> 红线口径（反转旧版）：`/api/push/device/register`、`/api/push/device/unbind` **两条加白名单**（免登录）；`/api/push/device/bind` 及其余 `/api/push/**` **不得**加白名单（bind 走登录态，身份服务端计算）。

同时保留既有 `/hub/openapi/**`（开放接口，免登录态 + SM2 验签），本次未改。

**网关白名单配置示例**（Nacos `pmph.gateway.auth.white-list`，共 4 行条目——每条路径按 Ant 模式含 `/**/` 前缀各一条，与 `central-gateway` 的 `application.yml` 双写一致）：

```yaml
pmph:
  gateway:
    auth:
      white-list:
        # APP 推送设备注册/解绑：免登录（匿名入池/脱钩留池）；bind 仍走登录态鉴权
        - /api/push/device/register
        - /**/api/push/device/register
        - /api/push/device/unbind
        - /**/api/push/device/unbind
```

⚠️ **Nacos `pmph.gateway.auth.white-list` 为整表覆盖**：在 Nacos 配置该键会**整体顶掉**代码默认条目（`/auth/login`、`/auth/logout`、`/health`、`/actuator/**`、`/api/auth/impersonate/*`、`/api/app/version/check` 等，以及 Nacos 里已放行的 `/hub/openapi/**`）。必须整表搬迁**补齐原有条目**后再加新增 2 条（含 `/**/` 前缀共 4 行），否则既有免登录路径会全部被要求 `pmph_token`（商城开放接口全挂、register/unbind 调不通）。

---

## 5. MQ 连接与拓扑

### 5.1 连接（复用既有配置）

推送未新增 MQ 连接配置，沿用 hub 的 `spring.rabbitmq.*`（host/port/username/password/vhost，Nacos 已有）。**新增的只是拓扑对象**，由 hub 启动时自动声明：

| 业务 | 交换机（topic） | 队列 | 路由键 | 死信 |
|---|---|---|---|---|
| 消息投递事件 | `central.message.delivered.exchange` | `central.message.delivered.queue` | `central.message.delivered` | `central.message.delivered.dlx.exchange` / `.dlx.queue` |
| 会话失效事件 | `central.push.session.invalid.exchange` | `central.push.session.invalid.queue` | `central.push.session.invalid` | `central.push.session.invalid.dlx.exchange` / `.dlx.queue` |

> 名称由 `MqBizEnum` 前缀派生（`{prefix}.exchange/.queue/.dlx.*`），**代码固定**。外围（教育/商城）直接发 MQ 时必须用上表的交换机与路由键（见 `push-api-spec.md` §5）。

### 5.2 监听容器参数（代码固定）

两个监听器（`MessageDeliveredListener`、`SessionInvalidListener`）统一：MANUAL ack、`prefetch=1`、单消费者、`missingQueuesFatal=false`（MQ 未就绪不阻断启动）。失败消息 nack 进死信队列，人工从 `.dlx.queue` 排查重投。

---

## 6. 代码内固定参数（配置中心改不到，调整需发版）

| 参数 | 值 | 位置 | 说明 |
|---|---|---|---|
| 切片批大小 | 1000/批 | `PushSendManager.BATCH_SIZE` | 极光 registration_id 单批上限 |
| 发送重试 | 3 次（500ms×n 退避） | `PushSendManager.MAX_RETRY` | 仅超时/连接失败/5xx 重试 |
| 消费幂等 TTL | 24 小时 | `MessageDeliveredListener.IDEMPOTENT_TTL_HOURS` | Redis setnx，eventId 去重 |
| 定时消息扫描 | 每 30 秒 | `ScheduledMessageJob` cron | 到期消息 PENDING→SENT |
| 任务补偿扫描 | 每 1 分钟 | `PushTaskCompensateJob` cron | INIT 超 5 分钟重投 + 记录 90 天归档 |
| 设备归档 | 每天 3:00 | `PushDeviceArchiveJob` cron | 出池（匿名/脱钩 180 天不活跃，`inactive-pool-out-days` 可配）+ 物删（`STATUS=0` 且脱钩/活跃超 365 天）+ 疑似清单 |
| 极光端点 | `https://api.jpush.cn/v3/push` | `JPushClient.PUSH_ENDPOINT` | 固定 HTTPS |

---

## 7. 各环境配置建议

| 项 | 开发/联调 | 测试 | 生产 |
|---|---|---|---|
| `app-key` / `master-secret` | 测试极光应用 | 测试极光应用 | **生产极光应用**（与 App 正式包一致） |
| `apns-production` | `false` | `false`（iOS 测试包） | `true`（App Store 包） |
| `qps-limit` | 2~5（便于观察限速） | 5 | 按量级评估（广播量大可调高，注意极光配额） |
| `time-to-live` | 86400 | 86400 | 86400（如需离线补达更久，最大 259200） |
| 网关路由 | 内网全放 | 内网全放 | `/internal/push/**` 严格内网 |

⚠️ **测试/生产用不同极光应用**：两套 appKey 对应两套 rid 体系，测试数据的 rid 在生产应用下必然 7002——这正是 23568 告警要抓的"配置事故"。

---

## 8. 安全红线（配置相关）

1. `master-secret` **只存 Nacos 加密配置**（或环境变量密钥注入），不进代码库、不进镜像、不进日志。
2. `/internal/push/**` 不对外（无代码鉴权，全靠网络隔离）。
3. `/api/push/device/register`、`/api/push/device/unbind` **两条加网关白名单**（免登录；register 匿名入池永不写账号、unbind 脱钩留池只清归属）；`/api/push/device/bind` 及其余 `/api/push/**` **不得**加白名单（bind 走登录态，身份服务端计算，防止绑错账号）。
4. 日志脱敏：`registrationId` 不落明文（已按前 6+`***`+后 4 脱敏），tokenHash 只存哈希。

---

## 9. 常见问题

| 现象 | 原因 | 处理 |
|---|---|---|
| 启动报 `IllegalStateException` 提示 masterSecret | appKey 配了、masterSecret 缺 | 补齐密钥（设计行为，勿删除 appKey 绕过） |
| 服务正常但推送不生效 | appKey 未配置（客户端未装配） | 补 app-key + master-secret |
| iOS 测试包收不到、Android 正常 | `apns-production: true` 但用的开发证书 | 测试环境置 `false` |
| 推送报 7002 / 23568 告警 | rid 与 appKey 不是同一个极光应用（测试/生产混用、或 App 端 appKey 配错） | 核对两端 appKey 一致 |
| 发送被节流很慢 | `qps-limit` 小 | 按需调大；连续 429 说明超极光配额，回调该值 |
| 改了配置不生效 | `central.push.jpush.*` 在启动时装配 | 重启 hub（客户端 bean 启动期创建） |

---

## 10. 上线前配置自检清单

- [ ] Nacos 已配 `app-key` + `master-secret`（加密），且与 App 端 SDK 的 appKey **同一极光应用**
- [ ] 生产 `apns-production: true` / 测试 `false`，与 App 打包环境匹配
- [ ] 网关 3 条路由就位：`/api/push/**`（register/unbind 两条白名单、bind 及其余登录鉴权）、`/admin/push/**`、`/internal/push/**`（内网 only）
- [ ] 白名单两条路径就位：`/api/push/device/register`、`/api/push/device/unbind`（含 `/**/` 前缀共 4 行）；`/api/push/device/bind` 及其余 `/api/push/**` **未**加白名单
- [ ] Nacos 若覆盖 `pmph.gateway.auth.white-list`（整表覆盖），已补齐原有条目
- [ ] broadcast 来源白名单已确认：`central.push.broadcast.allowed-sources`（默认 `HUB,ADS`，越权 23572）
- [ ] 频控参数已确认：`rate-limit-hourly`（6）/ `rate-limit-daily`（20，超限 23573 进死信+告警）、`rate-limit-per-minute`（10）/ `rate-limit-window-seconds`（60，超限 23571）
- [ ] `spring.rabbitmq` 连接正常（hub 启动无 MQ 连接告警，或 `missingQueuesFatal=false` 下能自动恢复）
- [ ] 启动日志无 `IllegalStateException`
- [ ] 测试推送冒烟通过（见 `push-test-verification.md` L1/L2）

---

## 附：与其他文档的关系

| 文档 | 覆盖 |
|---|---|
| `app-push-design.md` §11/§13 | 配置项的设计依据（密钥、安全红线） |
| `push-api-spec.md` | 接口契约（配置生效后要调的接口） |
| `push-test-verification.md` | 配置生效的验证步骤 |
| `push-dev-tasks.md` T-01/T-18 | 配置的实现与落地任务 |
