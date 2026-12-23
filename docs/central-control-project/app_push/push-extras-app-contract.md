# App 推送 extras 字段对接契约（现状版）

> 文档用途：给 App 端（Android / iOS）说明**当前线上代码实际下发**的推送报文结构，重点讲清极光 `extras` 里每个键的取值、出现条件，以及各业务链路的真实形态。  
> 核实口径：按 2026-12-23 中枢代码仓 `central-control-project`（commit `1a7d6b52`）的推送发送实现逐行核实，**不按设计稿推测**。  
> 读者：App 客户端（Android / iOS）、App 测试、后端联调  
> 相关文档：`push-app-integration-guide.md`（设备绑定/过滤实现）、`push-click-jump-app-guide.md`（点击跳转规划稿）、`push-app-change-note.md`（C1~C4 契约）  
> 一句话：**通知栏只展示 `title` + `content`；点击后的全部上下文都从 `extras` 取，而现状 `extras` 只有「4 个基础元数据 + 调用方 extParam + 设备/广播的 `audience`」，没有 `userId`，没有 `notification.android.intent`。**

---

## 1. 现状报文总览

服务端调极光 `POST https://api.jpush.cn/v3/push`，请求体固定为：

```json
{
  "platform": "all",
  "audience": { "registration_id": ["目标设备 rid 列表"] },
  "notification": {
    "android": {
      "title": "通知栏标题",
      "alert": "通知栏正文",
      "extras": { "...": "..." }
    },
    "ios": {
      "alert": { "title": "通知栏标题", "body": "通知栏正文" },
      "sound": "default",
      "extras": { "...": "..." }
    }
  },
  "options": {
    "sendno": 123456789,
    "time_to_live": 86400,
    "apns_production": true
  }
}
```

现状明确**没有**的东西（App 不要依赖）：

| 能力 | 现状 | 说明 |
|---|---|---|
| `notification.android.intent` / `uri_activity` | 无 | 点击跳转只能走 `extras`，`push-click-jump-app-guide.md` 属规划稿，代码未落地 |
| `extras.userId` | 无 | 服务端不注入该键（除非调用方在 extParam 里自己传） |
| 自定义消息体（`message` 字段） | 无 | 只有通知（notification），没有透传消息 |
| 大文本 / 样式字段 | 无 | 仅普通通知 |
| 通知栏以外的展示文字 | 无 | `title`、`content` 是仅有的两段文字 |

**展示文字规则：**

- `title`：通知标题，接口校验上限 128 字符。
- `content`：通知正文，服务端按 Java 字符数硬截断至 **500 字符**后下发；站内消息的正文可能是富文本 HTML，截断不会去标签，App 端展示时需自行容错（去标签或按纯文本展示）。
- Android 与 iOS 拿到的 `extras` 是**同一份**（同一 `Map` 写入两端），键值完全一致。

---

## 2. extras 通用结构

- 类型：扁平 `Map<String, String>`，**所有值都是字符串**，没有嵌套对象、没有数字/布尔类型；空值（null）可能原样出现在 JSON 中，App 解析需判空。
- 写入顺序（即覆盖顺序）：固定元数据 → 调用方 `extParam` → `audience`。
- 未知键：App 应忽略不认识的键，不能因多键报错。
- 固定键可能被调用方 `extParam` 里的同名键覆盖（`audience` 除外，它最后写、不可覆盖），客户端以 JSON 里实际值为准即可。

### 2.1 字段总表

| 键 | 类型 | 取值 / 格式 | 出现条件 | 说明 |
|---|---|---|---|---|
| `messageId` | string | 纯数字业务主键（如 `"900123456789"`） | 仅站内消息、运营广播、业务广播有；所有定向推送（admin/internal 按账号、按设备）均无 | 站内消息主键；广播时为广播新建的消息记录主键 |
| `msgType` | string | `"1"` 通知消息 / `"2"` 系统消息 | 有值才写（实际各链路恒有） | **只有站内消息**会出现 `"2"`，其余链路固定 `"1"` |
| `bizType` | string | 字典 `MSG_BIZ_TYPE` 的 code，最长 32（如 `"LIVE_REMIND"`） | 调用方/消息行有值才写 | 业务分类，可能为空则键不存在 |
| `sourceSystem` | string | 普通字符串，见 §2.2 | 非空才写 | 来源系统标识，**不是数字枚举** |
| `bizId` | string | 业务主键字符串（如 `"88001"`） | 仅 internal 按账号/按设备接口传了 `bizId` 时 | admin 定向接口无独立 `bizId` 入参，需自行放进 `extParam` |
| `audience` | string | `"device"` / `"broadcast"` | 仅按设备、广播链路 | 账号链路与站内消息**不带**此键；不可被 extParam 覆盖 |
| `route` | string | App 路由路径（如 `"live/detail"` / `"/pages/message/detail"`） | 调用方 `extParam` 传了才有 | 跳转目标页，非固定键 |
| 其他业务键 | string | 调用方自由定义 | 调用方 `extParam` 传了才有 | 无白名单、无长度校验，App 忽略未知键 |

### 2.2 关键字段的取值枚举

**`msgType`**

| 值 | 含义 | 出现链路 |
|---|---|---|
| `"1"` | 通知消息 | 站内通知类消息；所有 internal 按账号/按设备、广播 |
| `"2"` | 系统消息 | 仅站内消息表中 `MSG_TYPE=2` 的消息 |

**`sourceSystem`**

| 链路 | 取值 |
|---|---|
| 站内消息（立即/定时） | 建消息时取请求头 `X-App-Id` 原值；缺失、为空或无 HTTP 上下文（定时任务等）取 `"HUB"` |
| admin 定向（按账号/按设备）、admin 广播 | 固定 `"HUB"` |
| internal 按账号/按设备 | 固定 `"HUB"` |
| internal 业务广播 | 请求体 `sourceSystem` 原样下发；须通过白名单校验（校验时去空格转大写，默认允许 `HUB`、`ADS`，可配置） |

> 注意：`HUB_MSG_TF_MESSAGE` 实体注释和 `MsgSourceSystemEnum` 仍写的「1-中枢后台 / 2-教育端」是陈旧口径；按现存落库代码，实际写入的是应用编码（`X-App-Id` 或 `HUB`），历史数据可能新旧混杂，**一律按字符串处理，不要 parseInt**。

**`audience`**

| 值 | 含义 | 客户端约定 |
|---|---|---|
| `"device"` | 按设备定向推送 | 直接展示，不做用户归属过滤 |
| `"broadcast"` | 运营/业务全量广播 | 直接展示，不做用户归属过滤 |
| （键不存在） | 账号消息（站内消息、按账号推送） | 按账号消息处理，见 §4 |

**`bizType` 已知取值**

- 直播预约开播提醒：默认 `"LIVE_REMIND"`（Nacos `central.live.reservation.remind.biz-type` 可改）。
- 其余业务：字典 `MSG_BIZ_TYPE` 中维护的 code，代码不枚举，以实际下发为准。

**`bizId` / `route` 已知取值**

- 直播预约开播提醒：`bizId` = 直播场次 `hubTaskId`（数字字符串）；`route` 仅当 Nacos `central.live.reservation.remind.route` 配了非空值才出现，默认不配（不跳转）。
- 其余由调用方传入。

---

## 3. 各业务链路 extras 实际形态

以下均为服务端真实会产出的形态，联调可用作断言样例。

### 3.1 站内消息（立即发送 / 定时到期）

```json
{
  "messageId": "900123456789",
  "msgType": "1",
  "bizType": "MSG_BIZ_TYPE_01",
  "sourceSystem": "HUB"
}
```

- `msgType` 若为 `"2"` 即系统消息；`bizType` 为空时该键不出现。
- **没有** `audience`、`route`、`bizId`、`userId`。点击后只能凭 `messageId` 拉站内消息详情。

### 3.2 internal 按账号（以直播预约开播提醒为例）

```json
{
  "msgType": "1",
  "bizType": "LIVE_REMIND",
  "sourceSystem": "HUB",
  "bizId": "88001",
  "route": "live/detail"
}
```

- `route` 未配置时整个键不出现（`bizId` 由接口 `bizId` 字段照常带出）。
- **没有** `messageId`、`audience`、`userId`——这类推送没有可过滤标识，客户端按普通通知展示。
- 调用方在 `extParam` 传入的其他键会平铺进来（如 `route`、`bizId` 之外的业务参数）。

### 3.3 internal 按设备 / admin 定向按设备

```json
{
  "msgType": "1",
  "bizType": "xxx",
  "sourceSystem": "HUB",
  "audience": "device",
  "bizId": "1023456789012345678",
  "route": "notice/detail"
}
```

- 必带 `audience: "device"`；`bizId`（仅 internal 接口有独立入参）、`route` 视调用方是否传入；**无 `messageId`**。

### 3.4 运营广播（admin `/admin/push/broadcast`）

```json
{
  "messageId": "900123456790",
  "msgType": "1",
  "bizType": "xxx",
  "sourceSystem": "HUB",
  "audience": "broadcast"
}
```

- 广播会新建一条消息记录用于追溯，所以带 `messageId`；`extParam` 传了也会平铺进来。

### 3.5 业务广播（internal `/internal/push/broadcast` 或 MQ）

```json
{
  "messageId": "900123456791",
  "msgType": "1",
  "bizType": "xxx",
  "sourceSystem": "ADS",
  "audience": "broadcast"
}
```

- `sourceSystem` 为请求/事件里的来源标识（受白名单约束）；其余同运营广播。

---

## 4. App 端处理约定（按现状）

### 4.1 点击跳转

1. 取 `extras.route`：
   - 有值 → 按 App 路由表跳转，携带 `extras.bizId`（可能为空，按目标页要求容错）。
   - 无值 → 若有 `extras.messageId`，进入消息详情页（由详情接口按 messageId 查完整内容）；两者都没有 → 不跳转或仅打开首页/消息列表，按产品约定。
2. 值一律按字符串读取；`route` 目前服务端不做格式规范化，App 侧自行兼容有无前导 `/`。

### 4.2 展示/过滤

现状 `extras` **没有 `userId`**，因此不能按既有规划稿的「`extras.userId` 与本地 userId 比对」实现 C4：

| extras 特征 | 现状建议处理 |
|---|---|
| `audience` = `device` / `broadcast` | 直接展示，不做用户过滤 |
| 无 `audience`，且带 `messageId`（站内消息） | 视为账号消息；如需归属校验，可在点开详情时按 `messageId` 查详情判断是否有权访问，或按产品现有策略展示 |
| 无 `audience`、无 `messageId`（internal 按账号，如开播提醒） | 直接展示（定向由服务端按账号完成） |

> 若后续服务端补 `userId` 或 `notification.android.intent`，会另行更新本文档；在收到明确通知前，App 不要按 `push-app-change-note.md` / `push-click-jump-app-guide.md` 中的规划字段开发。

### 4.3 容错要求

- 所有键都可能缺失：先判空再解析，不能因缺 `route`/`bizType`/`bizId` 崩溃。
- 所有值均为字符串；不要按数字枚举强转 `sourceSystem`、`msgType`。
- 忽略不认识的键；不要假设 `extras` 只有固定几个键。
- `title` / `content` 可能含 HTML 片段（站内消息正文为富文本），通知栏展示异常时由 App 侧做纯文本化处理。

---

## 5. 与既有文档的口径差异（必读）

| 项目 | 既有文档（`push-app-change-note.md` / `push-click-jump-app-guide.md`） | 本次核实的代码现状 |
|---|---|---|
| `extras.userId` | 规划新增，用于 C4 过滤 | **未实现**，服务端不注入 |
| `notification.android.intent` | 规划新增，Android 组件直跳 | **未实现**，报文无此字段 |
| 按账号消息是否有 `messageId` | 文档示例带 `messageId` | 站内消息有；internal 按账号（如开播提醒）**无** |
| `sourceSystem` | 有文档按 1/2/3 等数字枚举描述 | 现状为应用编码字符串（`X-App-Id` 或 `"HUB"`） |
| 富文本 `content` | 未提及 | 正文可能带 HTML 标签，且被截断至 500 字符 |

以本表右侧「代码现状」为准；规划内容的落地时间以后端通知为准。

---

## 6. 联调自测清单

- [ ] 站内通知消息（`msgType="1"`）、站内系统消息（`msgType="2"`）分别能展示、点击可用 `messageId` 查详情
- [ ] 直播预约开播提醒：`bizId` 有值、`route` 未配时不崩溃；配了 `route` 后能直达目标页
- [ ] 按设备推送：`audience=device` 不触发任何用户过滤
- [ ] 运营广播 / 业务广播：`audience=broadcast` 直接展示
- [ ] 构造缺少 `route`、`bizId`、`bizType` 的推送，App 不崩溃
- [ ] 未知 extras 键（如业务自定义键）不影响解析
- [ ] `content` 含 HTML 的站内消息，通知栏展示可接受
