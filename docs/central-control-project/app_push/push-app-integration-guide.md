# 真机 App 推送绑定实现指南（Android / iOS / 鸿蒙）

> 文档用途：App 端实现"极光注册 + 设备绑定/解绑 + 推送展示过滤"的代码级指南，配合契约文档使用。
> 编写日期：2026-12-02；修订：2026-12-03（新增 §1.1 绑定时序硬约束、时机⑧注、§5 ★自测项；register/bind 分工与代码、C4 两套过滤规则、登出预期改写——按 `push-refactor-analysis.md` 改造定案）
> 契约来源：`push-app-change-note.md`（接口契约 C1~C4，**字段与调用顺序以它为准**）、`push-app-worklist.md`（改造清单与时机矩阵）
> 本文定位：给 App 开发"照着写"的实现参考；接口字段不再重复定义，只写调用代码与时序。
>
> 一句话：**App 端只做五件事——①集成极光 SDK 拿 registrationId；②启动后调 `register` 入池（无需登录）；③登录后在 7 个时机调 `bind` 关联账号；④登出时先 unbind 再 logout；⑤收到推送按两套规则过滤（C4）。** 不做推送下发、不做绑定关系存储，那些都在中枢后端。

---

## 1. 实现总览与全局时序

| 模块 | 职责 | 本文章节 |
|---|---|---|
| SDK 初始化 + 拿 rid | 极光 SDK 注册（异步），拿到 `registrationId` | §2.1 / §3.1 |
| BindManager（建议封装） | 统一管理 register/bind/unbind/登出流程、失败重试、本地标记 | §2.2 |
| 时机挂载 | 7 个必须/建议时机调 bind（登录、换票、切机构、改密、强认证…） | §2.3 |
| 登出流程 | **先 unbind 再 logout**，顺序不能反 | §2.4 |
| 推送展示 | 通知点击跳转（route/bizId）+ C4 用户过滤 + 埋点 | §2.5 |
| 权限与厂商通道 | Android 13+ 通知权限；杀进程送达需厂商通道 | §2.6 / §2.7 |

```mermaid
sequenceDiagram
    participant App
    participant JPush as 极光 SDK
    participant Hub as 中枢后端
    App->>JPush: 启动初始化（异步注册）
    JPush-->>App: registrationId（回调/延迟获取）
    App->>Hub: （改造后）POST /api/push/device/register（匿名入池，无 token）
    App->>Hub: 登录成功 → POST /api/push/device/bind（pmph_token + rid）
    Hub-->>App: 200（upsert，幂等）
    Note over App,Hub: 换票/切机构/改密/强认证/权限开启/冷启动 → 重新 bind（同一接口）
    App->>Hub: 退出登录 → ① POST /api/push/device/unbind
    App->>Hub: ② POST /api/app/auth/logout（body 带 registrationId）
    App->>App: ③ 清理本地票据与缓存
```

> 混合栈（Flutter/RN/UniApp）提示：把 §2.2 的 BindManager 做成**原生插件**，JS 侧只发"登录成功/登出/切机构"等事件，网络调用留在原生层。

### 1.1 绑定时序硬约束（两条，违反 = 收不到推送）

> 适用背景：绑定/解绑接口白名单化后支持**匿名注册**（启动即入设备池，`push-refactor-analysis.md` §4/§7），但"设备入池"与"账号绑定"是两件事。以下两条是 App 端必须守住的时序：

| # | 硬约束 | 要求 | 违反后果 |
|---|---|---|---|
| **1** | **登录成功后必须再调一次带 `pmph_token` 的 bind** | 冷启动的匿名注册（调 `register`，只入设备池）**不能替代**它——账号归属只能由 `bind` 建立/刷新（register 永不写账号；bind 为登录态接口，登录后必调） | 设备停留在匿名行，账号定向消息（BY_MESSAGE / BY_ACCOUNT）**永远推不到**，且无报错、用户无感知 |
| **2** | **禁止在登录回调里同步读 `registrationId`** | rid 是极光 SDK **异步**注册的产物，登录完成时可能还没拿到；必须走「pendingBind + 延迟 3s/8s/15s 补调」兜底（§2.1/§2.2），rid 就绪的回调也要回头补调 `syncBind` | 拿到空 rid → 漏绑（该设备静默失联）或误传空值 |

两条合起来的完整时序：

```
App 启动 → 极光 SDK 异步拿 rid →（改造上线后）调 register 匿名入池（无 token，可收广播/广告）
   → 登录成功 → 带 token 调 bind 认领账号归属（rid 未就绪 → pendingBind，就绪后补调 syncBind）
   → 此后换票/切机构/改密/强认证/权限开启/冷启动 → 重复 bind（幂等，归属跟着刷新）
   → 登出 → 先 unbind 再 logout
```

- 约束 1 = §2.3 时机①（登录收口统一钩子）的**硬要求版**；匿名注册是改造后新增的时机⑧（见 §2.3 表下注），只做"设备入池"，永远不写账号。
- 约束 2 与 §2.1「不要在登录回调里同步读」、§2.2 的 pendingBind 兜底是同一件事，此处升格为硬约束：**补绑链路断了就是静默失联**，必须在自测清单里覆盖（§5 两条★用例）。

---

## 2. Android 实现

### 2.1 依赖、Manifest 与拿 rid

依赖与 Manifest 配置同 `push-local-selftest-guide.md` §2 方案 A（jpush 依赖 + `JPUSH_APPKEY` meta-data + `POST_NOTIFICATIONS` 权限），此处不重复。**`JPUSH_APPKEY` 必须与后端 `central.push.jpush.app-key` 是同一个极光应用**，否则发送报 7002。

拿 rid（SDK 注册是异步的，**不要在登录回调里同步读**）：

```java
public final class PushRid {
    /** 读取 rid；未注册完成返回 null。建议在启动后延迟重试（SDK 注册约 1~5 秒）。 */
    public static String get(Context ctx) {
        String rid = cn.jpush.android.api.JPushInterface.getRegistrationID(ctx);
        return (rid == null || rid.isEmpty()) ? null : rid;
    }
}
```

推荐用"延迟重试 + 待绑定标记"兜底（见 2.2）：`rid == null` 时不调 bind，置 `pendingBind=true`，由后续时机（或 Handler 延迟 3s/8s/15s 重试）补绑。

### 2.2 BindManager（建议封装成单例）

职责：把 rid 缓存、register/bind 幂等调用、失败退避重试、本地待绑定标记收在一处，启动与登录/换票等 7 个时机只调它的方法。

```java
public final class PushBindManager {
    private static final String SP = "push_bind";
    private static final String KEY_PENDING = "pending_bind";
    private static final String KEY_RID = "last_bind_rid";
    private static volatile PushBindManager s;

    public static PushBindManager get() { /* 双检索单例，略 */ }

    /** 时机⑧（改造后）：启动拿到 rid 即匿名入池（register，白名单接口、不带 token、永不写账号）。幂等。 */
    public void registerAtBoot(Context ctx) {
        String rid = PushRid.get(ctx);
        if (rid == null) {
            return;                                // rid 未就绪：rid 回调到达后再调一次
        }
        Http.post("/api/push/device/register")
             .body(deviceBody(rid, ctx))
             .retry(3, /* 退避 */ 1000, 5000, 15000)
             .enqueue();
    }

    /** 任意"绑定时机"都调它：已登录 + rid 就绪则 bind（账号关联），否则只置待绑定标记。幂等，重复调安全。 */
    public void syncBind(Context ctx) {
        String token = Session.token();          // 现有登录票据（pmph_token）
        String rid = PushRid.get(ctx);
        if (token == null || rid == null) {
            markPending();                        // 登录成功/rid 就绪的回调会再调本方法
            return;
        }
        Http.post("/api/push/device/bind")        // 登录态接口（保持现状，网关鉴权）：登录拦截器统一加 pmph_token 头
             .body(deviceBody(rid, ctx))          // 无登录态会被网关拦截，换票后重调（不降级匿名）
             .onSuccess(() -> { clearPending(); saveRid(rid); })
             .onFailure(() -> markPending())      // 失败不阻塞业务，退避重试
             .retry(3, /* 退避 */ 1000, 5000, 15000)
             .enqueue();
    }

    /** 退出登录第①步（推荐在 logout 之前调用；改造后非硬约束，见 §2.4）。 */
    public void unbindBeforeLogout(Context ctx, Runnable next) {
        String rid = PushRid.get(ctx);
        if (rid == null) { next.run(); return; }  // 无 rid 不阻断登出
        Http.post("/api/push/device/unbind")
             .body("{\"registrationId\":\"" + rid + "\"}")
             .always(next)                        // 失败也继续登出（后端 LOGOUT 事件兜底）
             .enqueue();
    }

    /** bind / register 共用请求体（服务端只认 registrationId/platform，身份列一律自行计算）。 */
    private static String deviceBody(String rid, Context ctx) {
        JSONObject body = new JSONObject();
        try {
            body.put("registrationId", rid);
            body.put("platform", "android");
            body.put("deviceId", DeviceId.get(ctx));   // Android ID / 伪 ID，排查用
            body.put("appVersion", BuildConfig.VERSION_NAME);
        } catch (JSONException ignore) { }
        return body.toString();
    }
    // markPending/clearPending/saveRid：SharedPreferences 读写，略
}
```

要点：
- **register 与 bind 分工**：`register` 只入池（匿名，任何时候调都安全）；`bind` 是**唯一**的账号关联入口（**登录态接口**，必须在登录成功后带 `pmph_token` 调用）。**register 成功 ≠ 绑定成功**——只注册不绑定，账号定向消息永远收不到（§1.1 约束 1）。
- **不要做"已绑定就不调"的强判断**（接口幂等）；本地标记只用于失败重试去重。
- bind 失败**不得阻塞登录流程**——它是旁路请求；无登录态会被网关拦截，换票后重调。
- `pendingBind=true` 的补绑时机：冷启动、从后台回前台、rid 回调到达时；register 的"rid 未就绪补调"同理。

### 2.3 绑定时机挂载（7 个，对照契约 C1）

| # | 时机 | 挂载点（现有接口/回调） | 代码 |
|---|---|---|---|
| ① | 任一登录入口成功 | **所有**登录接口成功回调收口处（学号/SSO/验证码/一键登录/微信等） | `PushBindManager.get().syncBind(ctx)` |
| ② | 冷启动且本地有会话 | Application/启动流程 | 同上 |
| ③ | 换票成功 | `/refresh-access-token` 成功回调 | 同上 |
| ④ | 通知权限 由关→开 | `POST_NOTIFICATIONS` 授权回调 / 用户从设置开启后回前台 | 同上 |
| ⑤ | 修改密码成功 | `/edit-weak-password` 成功回调（**会重建会话**） | 同上 |
| ⑥ | 手机号强认证成功 | `/edit-strong-certify` 成功回调（**会重建会话**） | 同上 |
| ⑦ | 切换登录机构成功 | `/select-login-org` 成功回调 | 同上 |

**绝对不要**在"收到推送"时 bind（会把已解绑设备复活）；`/online-validate` 成功**不要**绑（只顺延不换票）。

> **改造上线后新增时机⑧：App 启动拿到 rid 后（无需登录）调 `register` 入设备池**（`POST /api/push/device/register`，匿名，永不写账号）——只保证未登录设备可收广播/广告/设备级消息。它**不替代**时机①（§1.1 约束 1）：登录成功后仍必须带 token 调 `bind`（`POST /api/push/device/bind`，账号关联），归属才会建立。

实现技巧：登录收口做**一处统一钩子**（`onSessionEstablished()`），①⑤⑥⑦ 全部走它——`push-app-worklist.md` §3 的 A2 结论（16 个会话端点只挂一处钩子）。

### 2.4 登出流程（推荐顺序：先 unbind 再 logout）

```java
// 用户点「退出登录」
PushBindManager.get().unbindBeforeLogout(ctx, () -> {
    // ② 登出（契约 C3：body 带 registrationId，缺失则解绑滞后但不报错）
    Http.post("/api/app/auth/logout")
         .body("{\"registrationId\":\"" + PushRid.get(ctx) + "\"}")
         .always(() -> {
             // ③ 清理本地票据、消息缓存、pendingBind 标记
             Session.clear();
         })
         .enqueue();
});
```

> **推荐先 unbind 再 logout**：改造后 unbind 已进白名单（不依赖登录态），顺序不再是硬约束，但保持该顺序对老版本仍必要（老版本 unbind 要登录态，反过来票据已失效会被网关拦截）；且 logout 带 `registrationId` 的 LOGOUT 事件是服务端解绑兜底。unbind 失败不阻断登出（后端有 LOGOUT 事件 + 归档兜底）。**解绑 = 脱钩账号，广播/广告仍会继续下发**（R3）。

### 2.5 推送展示：点击跳转 + C4 两套过滤规则

推送 extras 由后端统一下发（含 `audience`、`messageId`、`userId`、`route`、`bizId`）。收到推送（含通知栏点击冷启动）按**消息类别**分两套规则（改造后口径，先于任何展示/跳转）：

| 类别 | 判别 | 行为 |
|---|---|---|
| 账号消息 | extras 带 `userId`/`messageId`（无 `audience` 标记） | 按本地登录用户过滤（下图 C4 分支） |
| 设备/广播消息 | extras 带 `audience=device\|broadcast` | **不过滤直接展示**（登录与否都展示），建议走独立通知渠道 |

```java
// 通知到达/点击回调（极光 NotificationService 或自定义 Receiver）
Bundle extras = ...;                       // 极光 extras
String audience = extras.getString("audience");

// —— 规则一：设备/广播消息（广告、全局事件）→ 直接展示 ——
if ("device".equals(audience) || "broadcast".equals(audience)) {
    show(extras);                          // 建议独立通知渠道，与账号消息视觉区分
    Router.navigate(extras.getString("route"), extras.getString("bizId"));
    return;
}

// —— 规则二：账号消息 → C4 按本地登录用户过滤 ——
String pushUserId = extras.getString("userId");
if (pushUserId != null && !pushUserId.isEmpty()) {
    String localUserId = Session.userId();
    if (localUserId == null) {
        discard(extras);                   // 静默丢弃：不弹通知、不进通知栏、不写本地列表
        return;
    }
    if (!pushUserId.equals(localUserId)) {
        discard(extras);
        Track.event("push_discard_mismatch", Map.of(   // 埋点必须上报
            "messageId", extras.getString("messageId"),
            "pushUserId", pushUserId,
            "hasLocalUser", true,
            "platform", "android",
            "appVersion", BuildConfig.VERSION_NAME));
        return;
    }
}
// 正常展示；点击时按 route/bizId 跳转
Router.navigate(extras.getString("route"), extras.getString("bizId"));
```

「静默丢弃」= 不弹通知、不进通知栏、不写本地消息列表、不变角标（消息仍可在消息中心列表接口拉到，丢弃安全）。注意：**解绑/登出后广播/广告仍会到达并展示**（解绑只是脱钩账号，设备仍在池），账号消息才会停——这是预期行为，不是 bug。

### 2.6 权限与通知开关

- Android 13+：首次启动/首次登录前申请 `POST_NOTIFICATIONS`；用户从设置开启后回前台 → 触发时机 ④ 重绑。
- 通知被禁止时 bind 仍然成功（后端记录在），但推不到；所以时机 ④ 很重要。

### 2.7 杀进程送达（厂商通道）——上线必配

仅靠极光长连接，**App 被杀后收不到推送**。要杀进程送达需在极光后台 + App 集成厂商通道 SDK（华为/小米/OPPO/vivo/荣耀），这是客户端 + 运维联合项（`push-peripheral-worklist.md` §6）。自测阶段可不配，验证前台/后台存活送达即可；**上线前必须配**，否则"测试好好的、上线全收不到"。

---

## 3. iOS 实现要点

| 项 | 做法 |
|---|---|
| SDK | 极光 iOS SDK（CocoaPods），`JPUSHAppKey` 与后端同一应用；**Bundle ID 必须与极光控制台一致** |
| 注册 | `JPUSHService.registerForRemoteNotifications` + `setupWithOption`；`didRegisterForRemoteNotificationsWithDeviceToken` 回调里上报 deviceToken，极光换取 `registrationId` |
| 拿 rid | 监听极光通知 `kJPFNetworkDidLoginNotification` 后读 `registrationID`（同样异步，勿同步读） |
| 注册/绑定 | `register`（启动匿名入池，同 Android）+ `bind`（登录后账号关联）：与 Android 完全一致的 REST 调用（`platform` 传 `ios`，`deviceId` 可用 IDFV），7 个时机、登出顺序同 §2.3/§2.4 |
| 通知授权 | `UNUserNotificationCenter` 申请；授权状态变化回调触发时机 ④ |
| 点击/过滤 | `UNUserNotificationCenterDelegate` 的 `didReceiveNotificationResponse` 里先跑两套过滤规则（同 §2.5 逻辑），再按 route/bizId 跳转 |
| 证书 | 测试包=开发证书，App Store 包=生产证书；`apns_production` **由后端配置控制**（测试环境 false），APP 不传。联调收不到先查这个环境错配 |

---

## 4. HarmonyOS 要点

极光鸿蒙 SDK 的支持度与厂商通道**待确认**（`push-app-worklist.md` §11）。确认可行后：`platform` 传 `harmony`，`deviceId` 用 ODID，绑定/登出/过滤逻辑与 Android 相同。在确认前，鸿蒙端可先只做绑定（保证数据在），推送展示后补。

---

## 5. 自测清单（App 开发自验，联调前）

- [ ] 冷启动 → rid 非空（logcat 看极光注册日志）→ bind 成功（后端 `HUB_PUSH_TD_DEVICE` 有行）
- [ ] 登录/退出/换账号登录 → 设备归属跟着变（换账号覆盖同一行）
- [ ] 切机构后 bind → 后端 `ORG_ID/ORG_CODE` 已刷新
- [ ] 改密码/强认证后 → 重新 bind（`TOKEN_HASH` 不失配）
- [ ] **退出登录**：**账号消息**不再来（unbind 脱钩生效），**广播/广告仍会来**（改造后预期，见 §1.1/R3）；同账号另一设备不受影响。改造后 unbind 已进白名单，"先 unbind 再 logout"不再是硬约束（登出带 rid 的 LOGOUT 事件是服务端兜底），老版本维持原顺序
- [ ] 双设备同账号：A 登出 B 仍能收推送
- [ ] Android 13+ 拒绝通知权限 → 收不到；开启后重绑 → 能收到
- [ ] 杀进程（Android 无厂商通道时收不到属预期；配好厂商通道后能收到）
- [ ] 收到**别的用户**的推送（伪造 extras）→ 静默丢弃 + `push_discard_mismatch` 埋点上报
- [ ] 点击通知 → 按 route/bizId 正确跳转
- [ ] ★**时机⑧**：启动（未登录）→ `register` 入池成功（后端设备行 `ACCOUNT_ID` 为空）；发起广播 → 未登录设备能收到
- [ ] ★**约束 1**（§1.1）：匿名注册后登录 → 带 token bind 认领成功（后端该行 `ACCOUNT_ID` 由空变账号）；只匿名注册不登录 → 收不到该账号的定向消息（预期）
- [ ] ★**约束 2**（§1.1）：模拟"登录瞬间 rid 未就绪"（首装断网/慢网）→ pendingBind 在 rid 就绪后补绑成功，设备表最终有行

后端侧联调配合见 `push-test-verification.md` §3.1（绑定 8 用例）与 `push-local-selftest-guide.md` 第 3 节（Happy Path）。

---

## 附：与其他文档的关系

| 文档 | 覆盖 |
|---|---|
| `push-app-change-note.md` | **接口契约**（C1~C4 字段、调用顺序、过滤规则的权威定义） |
| `push-app-worklist.md` | 改造项清单、绑定时机矩阵、三端差异、排期 |
| `push-api-spec.md` | 服务端视角的接口规范（字段表/错误码） |
| `push-local-selftest-guide.md` | 最小测试 App 与本地自测 |
| `push-peripheral-worklist.md` | 厂商通道/极光控制台等外围配置 |
