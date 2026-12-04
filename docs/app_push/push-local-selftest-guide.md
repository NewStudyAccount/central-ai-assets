# APP 推送本地自测指南（含测试 App 方案）

> 文档用途：代码完成后，开发在本地把推送全链路自己跑通一遍的操作手册。
> 编写日期：2026-12-02
> 前置：已申请极光测试应用（有 appKey / masterSecret）；`push-ddl.sql` 已执行；本指南重"跑通"，全量 AC 验证见 `push-test-verification.md`。
>
> 一句话路线：**先把后端链路用"伪造 rid"冒烟（不需要 App），再用最小测试 App 拿真 rid 验证真机送达**——两步合起来覆盖全部流程，App 侧只需要"显示 rid"一个功能，绑定/推送/解绑全在电脑上 curl 完成。

---

## 0. 自测总览

| 步骤 | 验证什么 | 需要什么 | 耗时 |
|---|---|---|---|
| ① 后端冒烟（无 App） | 配置装配、register/绑定 upsert、脱钩留池、任务/记录落库、失败告警链路 | 本地 hub + 中间件 + curl | 30 分钟 |
| ② 测试 App 拿 rid | 极光 SDK 注册成功（appKey/包名配置对） | Android 模拟器或真机 + 最小 App | 30 分钟 |
| ③ 真机全链路 | 通知栏真实送达、点击跳转、登出脱钩 | ②的 rid + 同一套后端 | 30 分钟 |
| ④ 高阶场景 | 广播、定时消息、MQ 直投、治理 Job | 同上 | 半天 |

①③④ 的断言与 SQL 在 `push-test-verification.md`；本指南聚焦"本地怎么把环境跑起来 + App 怎么弄"。

---

## 1. 前置准备清单

### 1.1 极光控制台（你已申请的测试应用）

| 检查项 | 要求 | 说明 |
|---|---|---|
| AppKey / MasterSecret | 已获取 | 「应用设置 → 应用信息」 |
| **Android 包名** | 与测试 App 的 `applicationId` **完全一致** | 极光应用创建时绑定包名；不一致 SDK 注册**拿不到 rid**（最常见坑） |
| iOS Bundle ID | 与测试 App 一致（做 iOS 才需要） | 另需上传 APNs **开发**证书（测试用） |
| 推送设置 | 默认即可 | 无需开 VIP（设备状态查询不接） |

### 1.2 后端环境（两种模式，选一）

**模式 A（推荐）：本地只起 hub，中间件复用测试环境**

| 组件 | 用法 |
|---|---|
| Oracle | 用测试库（先执行 `script/sql/push-ddl.sql`） |
| Redis / RabbitMQ / Nacos | 连测试环境 |
| hub | 本地启动 `central-service-hub`（`-Dspring.profiles.active=dev` 指向测试 Nacos），注册进测试注册中心 |
| 登录态 | 用测试环境的 user 登录接口拿 `pmph_token`（见 1.3） |

优点：不用装 Oracle/Redis/MQ；注意本地 hub 与测试 hub **同名服务冲突**——本地实例启动前确认测试环境 hub 是否会抢消费（同队列负载分流，自测建议错开或与团队打个招呼）。

**模式 B：全本地**（Docker 起 Redis + RabbitMQ + Nacos，Oracle 用测试库或本地 XE）：适合需要反复造数/重启的深测。

### 1.3 Nacos 配置（hub 的 dataId）

```yaml
central:
  push:
    jpush:
      app-key: <你的极光测试 AppKey>
      master-secret: <你的极光测试 MasterSecret>
      apns-production: false        # 测试必须 false
      qps-limit: 5.0
```

启动日志**不应出现** `IllegalStateException`（缺 masterSecret 的快速失败）。

### 1.4 拿一个登录 token（绑定接口要登录态）

只有 `bind` 走 `LoginUserContext`（**无登录态报 NOT_LOGGED_IN**）；`register`/`unbind` 是白名单接口，**无需 token**。token 头名 `pmph_token`：

```bash
# 任选一种登录方式拿 token（response.data 即 token，名称以实际为准）
curl -X POST 'http://<网关>/api/app/auth/login-by-sso-pwd' \
  -H 'Content-Type: application/json' \
  -d '{"account":"<测试账号>","password":"<密码>"}'
```

后续 `bind` 请求带 `-H 'pmph_token: <token>'`（`register`/`unbind` 不用带）。若本地链路拿不到 token（user 服务/SSO 不可达），可先用测试环境网关的 token 顶上，或先做 ①中的"无 App 冒烟"里不需要登录态的部分。

---

## 2. 测试 App 方案（你可单独建的最小 App）

**核心思路：App 只做一件事——注册极光 SDK 并把 registrationId 显示出来。绑定/解绑/推送全部在电脑上 curl 完成，App 不写任何网络请求代码。** 最小 App 约 20 行业务代码。

### 方案 A（推荐）：最小 Android 测试 App

**① 建工程**：Android Studio → New Project → Empty Activity，`applicationId` 填**极光控制台绑定的包名**（如 `com.test.jpushdemo`），minSdk 21+。

**② 加依赖**（`app/build.gradle`，SDK 版本以极光官网当前为准）：

```gradle
dependencies {
    implementation 'cn.jpush.android:jpush:5.2.0'   // 版本号查极光官网"Android SDK 集成指南"
}
```

**③ Manifest**（`src/main/AndroidManifest.xml`，SDK 5.x 自动初始化，无需手动 init）：

```xml
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>  <!-- Android 13+ 通知权限 -->

<application ...>
    <meta-data android:name="JPUSH_APPKEY" android:value="<你的极光测试 AppKey>"/>
    <!-- SDK 通过 manifest 合并自动注册 JPushInitProvider，无需额外配置 -->
</application>
```

**④ 显示 rid**（`MainActivity.java` 核心逻辑）：

```java
// Android 13+ 先申请通知权限（否则通知栏不展示）
if (Build.VERSION.SDK_INT >= 33) {
    requestPermissions(new String[]{"android.permission.POST_NOTIFICATIONS"}, 1);
}
// rid 注册是异步的，延迟几秒再取
new Handler(Looper.getMainLooper()).postDelayed(() -> {
    String rid = cn.jpush.android.api.JPushInterface.getRegistrationID(this);
    ((TextView) findViewById(R.id.tvRid)).setText(rid.isEmpty() ? "未注册，稍后重试" : rid);
}, 5000);
```

**⑤ 拿 rid 的两个途径**：界面直接显示；或 `adb logcat | grep -i registration`（JPush SDK 注册成功会打日志）。

**⑥ 运行环境**：**Android 模拟器即可注册拿 rid**（极光自建通道不依赖厂商通道）；但要验证"通知栏真实送达 + 杀进程后仍能收到"，用**真机**（杀进程后的送达依赖厂商通道，需在极光后台配厂商通道，自测阶段可不配，验证前台/后台存活时的送达即可）。

**⑦ 绑定（电脑上做，App 不用写）**：

```bash
curl -X POST 'http://<网关>/api/push/device/bind' \
  -H 'Content-Type: application/json' -H 'pmph_token: <token>' \
  -d '{"registrationId":"<App显示的rid>","platform":"android","appVersion":"1.0.0","deviceId":"local-test-01"}'
```

> iOS 方案：真机（模拟器收不到 APNs）+ 开发证书 + `apns-production: false`，其余同上。鸿蒙需鸿蒙 SDK，本次自测可跳过。

### 方案 B：极光官方 Demo

极光官网「SDK 下载」有 Android Demo 工程/示例 APK，改成你的 appKey 编译运行即可拿 rid，省去写代码。适合快速验证"包名/appKey 配置是否正确"。

### 方案 C：不建 App（后端冒烟，今天就能做）

**rid 在绑定域只是个字符串**——用任意值冒充，除"真机收到"外全链路都能验；`register` 入池与脱钩（`unbind`/LOGOUT）同样可用伪 rid 验证：

```bash
# ① register 匿名入池（白名单，无 token；伪造 rid 直接入池，body 传 accountId 也会被忽略）
curl -X POST 'http://<网关>/api/push/device/register' \
  -H 'Content-Type: application/json' \
  -d '{"registrationId":"fake-rid-local-0001","platform":"android","appVersion":"1.0.0","deviceId":"local-test-01"}'
# 断言：HUB_PUSH_TD_DEVICE 出现匿名行——STATUS=1、ACCOUNT_ID 为空（账号列全空）

# ② bind 认领（带 token；匿名行归属当前账号）
curl -X POST 'http://<网关>/api/push/device/bind' \
  -H 'Content-Type: application/json' -H 'pmph_token: <token>' \
  -d '{"registrationId":"fake-rid-local-0001","platform":"android"}'
# 断言：ACCOUNT_ID 由空变当前账号（认领），仍 1 行、STATUS=1

# ③ unbind 脱钩（白名单，无 token）
curl -X POST 'http://<网关>/api/push/device/unbind' \
  -H 'Content-Type: application/json' \
  -d '{"registrationId":"fake-rid-local-0001"}'
# 断言：账号列清空、UNBIND_TIME 有值、STATUS 仍 1（脱钩留池——广播仍收、账号定向停）

# ④ 发推送：极光会拒绝这个 rid（1011 目标不存在）；若上一步已 unbind，先重新 bind 认领再发
curl .../internal/push/send-by-accounts -d '{"accountIds":[<你的accountId>],"title":"冒烟","content":"验证链路"}'
```

预期：任务/记录照常落库，`RECORD.ERROR_CODE` 记 1011 类失败并出 `[PUSH-ALARM]` 日志——这恰好验证了 T-09 的失败处理链路。**到这一步为止不需要极光 SDK，只需要密钥配置正确。**

---

## 3. Happy Path 脚本（30 分钟跑通全流程）

> 用方案 A 的真 rid；每步的详细断言 SQL 见 `push-test-verification.md` 对应小节。

| # | 操作 | 命令/动作 | 预期 |
|---|---|---|---|
| 1 | 启动 hub | 本地 `CentralHubServiceApplication` | 无 `IllegalStateException`，Nacos 注册成功 |
| 2 | App 装上拿 rid | 方案 A，界面显示 rid | rid 非空（包名/appKey 对） |
| 3 | 绑定 | curl `bind`（带 token） | 成功；`HUB_PUSH_TD_DEVICE` 1 行 `STATUS=1` |
| 4 | 定向推送 | curl `/internal/push/send-by-accounts`（`accountIds`=你的账号） | **真机通知栏收到**；TASK/RECORD 各 1 行；设备 `LAST_PUSH_SUCCESS_TIME` 回写 |
| 5 | 广播 | 后台接口 `broadcast/preview` → `broadcast` | 真机收到；TASK `TASK_TYPE=BROADCAST`；收件人表 0 新增 |
| 6 | 定时消息 | 调 `outsiderCreate` 传 `sendMethod=2` + `scheduledTime=当前+2分钟`（示例见 `edu-message-integration.md` §6.2） | 创建时不推；到点 ≤1 分钟真机收到 |
| 7 | 幂等 | 同一 `eventId` 直投 MQ 两次（命令见 `push-test-verification.md` §4.3） | 只推一次 |
| 8 | 解绑（脱钩） | curl `unbind`（rid，无 token） | 账号列清空、`UNBIND_TIME` 有值、`STATUS` 仍 1；账号定向推送收不到、广播仍能收到 |
| 9 | 登出脱钩 | 重新 bind 后调 `/api/app/auth/logout`（body 带 `registrationId`） | 设备脱钩留池（LOGOUT 链路：账号列清空、`STATUS` 仍 1） |
| 10 | 治理 Job | 造数 SQL（`push-test-verification.md` §5.4）+ 等补偿 Job 一轮（1 分钟） | INIT 超时任务被重投、90 天记录被删 |
| 11 | register 匿名入池 | curl `POST /api/push/device/register`（无 token，伪造 rid）→ `bind` 认领 → `unbind` 脱钩（命令见方案 C） | 匿名行 `ACCOUNT_ID` 为空入池 → 认领变当前账号 → 脱钩清账号列、`STATUS` 仍 1 |
| 12 | BY_DEVICE 直投 | 直投 MQ `pushMode=BY_DEVICE` + `registrationIds`（命令见 §4；`deviceIds` 变体同法） | 命中设备收到；extras 带 `audience=device`；TASK `TASK_TYPE=EVENT` |
| 13 | BROADCAST 直投 | 直投 MQ `pushMode=BROADCAST` + `sourceSystem=HUB/ADS`（命令见 §4） | 全量收到（含匿名/脱钩设备）；extras 带 `audience=broadcast`；白名单外来源进死信报 **23572**、超频（6 次/时、20 次/日）报 **23573** |

---

## 4. MQ 直投模拟（不依赖外围系统）

```bash
# BY_ACCOUNT 直投（路径 B，不入消息表）
rabbitmqadmin -H <mq-host> -u <user> -p <pwd> publish \
  exchange=central.message.delivered.exchange \
  routing_key=central.message.delivered \
  payload='{"eventId":"local-test-0001","pushMode":"BY_ACCOUNT","accountIds":["<你的accountId>"],"sourceSystem":"EDU","msgType":"1","bizType":"EDU_NOTICE","title":"MQ直投测试","content":"仅通知栏","sendMethod":1,"actualSendTime":"2026-12-02 17:00:00"}'

# BY_DEVICE 直投（维度一：registrationIds，目标二选一必填）
rabbitmqadmin -H <mq-host> -u <user> -p <pwd> publish \
  exchange=central.message.delivered.exchange \
  routing_key=central.message.delivered \
  payload='{"eventId":"local-by-device-0001","pushMode":"BY_DEVICE","registrationIds":["<rid>"],"sourceSystem":"MALL","msgType":"1","bizType":"DEVICE_NOTIFY","title":"BY_DEVICE直投","content":"设备定向","sendMethod":1,"actualSendTime":"2026-12-03 10:00:00"}'

# BY_DEVICE 变体（维度二：deviceIds，服务端换算为 rid；与 registrationIds 二选一，不要同时传）
rabbitmqadmin -H <mq-host> -u <user> -p <pwd> publish \
  exchange=central.message.delivered.exchange \
  routing_key=central.message.delivered \
  payload='{"eventId":"local-by-device-0002","pushMode":"BY_DEVICE","deviceIds":["local-test-01"],"sourceSystem":"MALL","msgType":"1","bizType":"DEVICE_NOTIFY","title":"BY_DEVICE直投(deviceIds)","content":"设备定向","sendMethod":1,"actualSendTime":"2026-12-03 10:00:00"}'

# BROADCAST 直投（全量广播：sourceSystem 须在白名单 central.push.broadcast.allowed-sources 内，默认 HUB,ADS）
rabbitmqadmin -H <mq-host> -u <user> -p <pwd> publish \
  exchange=central.message.delivered.exchange \
  routing_key=central.message.delivered \
  payload='{"eventId":"local-bcast-0001","pushMode":"BROADCAST","sourceSystem":"HUB","msgType":"1","bizType":"ACTIVITY","title":"BROADCAST直投","content":"全量触达","sendMethod":1,"actualSendTime":"2026-12-03 10:00:00"}'
# 注：sourceSystem 白名单外（如 "XXX"）→ 进死信（central.message.delivered.dlx.*）报 23572；
#     同来源超频（默认 6 次/小时、20 次/日，键 push:bcast:h/d）→ 进死信+告警报 23573

# LOGOUT 事件直投（模拟登出脱钩）
rabbitmqadmin ... publish \
  exchange=central.push.session.invalid.exchange \
  routing_key=central.push.session.invalid \
  payload='{"eventType":"LOGOUT","eventId":"local-logout-0001","accountId":<id>,"registrationId":"<rid>"}'
```

---

## 5. 常见坑速查

| 现象 | 原因 | 处理 |
|---|---|---|
| App 拿不到 rid（一直空） | 包名与极光控制台不一致；AppKey 配错；无网络 | 核对 `applicationId` = 控制台包名；看 logcat 注册日志 |
| bind 报 NOT_LOGGED_IN | 没带 `pmph_token` / token 失效 | 重新登录拿 token |
| 通知栏没弹（推送任务却 SUCCESS） | Android 13+ 没给通知权限；App 被杀（模拟器无厂商通道） | 前台状态试；授通知权限；真机验证 |
| iOS 收不到 | `apns-production` 用了 true（测试包是开发证书）；模拟器 | 置 `false`，用真机 |
| 报 23568 / 7002 告警 | App 的 appKey 与后端配置不是同一个极光应用 | 两端统一 |
| 发送很慢 | `qps-limit=5` 的节流 | 属预期；要快调大 |
| 改了密钥不生效 | 配置启动时装配 | 重启 hub |

---

## 附：与其他文档的关系

| 文档 | 用途 |
|---|---|
| `push-test-verification.md` | 全量 AC 验证用例与断言 SQL（本指南第 3 步每步的详细断言） |
| `push-config-guide.md` | 配置项详解与排障 |
| `push-api-spec.md` | 各接口字段与示例 |
| `edu-message-integration.md` §6 | 定时消息/直投 MQ 的完整 JSON 示例 |

---

## 修订记录

| 日期 | 版本 | 说明 |
|---|---|---|
| 2026-12-03 | v1.1 | 按 `push-refactor-design.md` 升版：用例 8 改"脱钩留池"口径，冒烟流程补 register/认领/脱钩（伪 rid 可验），新增 BY_DEVICE/BROADCAST 直投示例 |
