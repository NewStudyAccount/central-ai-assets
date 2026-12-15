# central-bff-app 接口文档

> 服务：`central-bff/central-bff-app`（Spring Boot，端口 8209，网关外部路径前缀 `/app/api/**`）
> 定位：App 网关 BFF，聚合「消息中心 / 消息提醒 / 聚合搜索」三块前台能力。
> 更新时间：2026-12-15（依据代码梳理，源码为准）

---

## 1. 服务概览

### 1.1 模块结构

| 模块 | 包 | 说明 |
|---|---|---|
| 消息中心 | `com.pmph.central.bff.message` | 多来源消息聚合（教育 EDU + 商城 MALL），分页/计数/详情/已读 |
| 消息提醒 | 同上（reminder 子域） | hub 未读消息 → App 弹窗提醒，含已下发去重 |
| 聚合搜索 | `com.pmph.central.bff.search` | 多来源并行搜索（教育 10 类 + 政策 + 直播 + 商品），聚合/分类两种返回形状 |

### 1.2 调用拓扑（BFF 不直接连业务库）

```
App ── 网关(/app/api) ── central-bff-app
        ├── EduMessageFeignClient / EduAppSearchFeignClient ──► 教育平台（外部，Cookie pmph_token 鉴权）
        │       /a/course/v1/message/*、/a/course/v1/**（课程/书/作业/考试/笔记/课件/上课记录）
        ├── HubMessageFeignClient ──► central-service-hub /internal/message/**（本仓，PostgreSQL）
        ├── HubLiveSearchFeignClient ──► central-service-hub /api/live/session/page（直播场次）
        ├── MallProductSearchService(MallProductSearchFeignClient) ──► 商城服务（商品搜索）
        ├── HealthPolicyService(HealthFrontFeignClient) ──► 健康门户 RWS（政策列表）
        └── Redis（RedissonService）：未读计数缓存、提醒已下发去重
```

### 1.3 通用约定

- **身份**：一律从登录态取（`LoginUserContext` → accountId/nodeId），客户端不能传 accountId；消息接口未登录直接报 `UNAUTHORIZED`；聚合搜索非强制登录。
- **返回**：统一 `RspDataEntity<T>` 包装。
- **消息编号 messageKey**：`SOURCE:原系统ID`，SOURCE ∈ `EDU / MALL / HUB`（`MessageKeyUtils` 解析/生成）。
- **统一消息分类 category**：`ALL / COURSE / CLASS / HOMEWORK / ORDER / ACTIVITY / SYSTEM / OTHER`（ALL 仅作查询条件，不落类）。
- **跳转 linkType**：0 无跳转、1 原生路由、2 外部链接；不认识的值当 0。
- **降级**：多来源并行调用（线程池 + 超时），单来源失败不影响其它来源；消息接口以 `partial=true` 透出，搜索接口失败来源返回空分组。

---

## 2. 接口清单

| # | 方法 | 路径（网关 `/app/api` 前缀下） | 说明 | 控制器 |
|---|---|---|---|---|
| 1 | POST | `/message/page` | 消息分页列表（多来源聚合） | ApiMessageCenterController |
| 2 | POST | `/message/categoryCount` | 未读分类计数（角标） | ApiMessageCenterController |
| 3 | POST | `/message/detail` | 消息详情 | ApiMessageCenterController |
| 4 | POST | `/message/batchRead` | 批量标记已读（空=全部已读） | ApiMessageCenterController |
| 5 | POST | `/message/readAll` | 全部标记已读（batchRead 别名） | ApiMessageCenterController |
| 6 | POST | `/message/reminder/list` | 待弹消息提醒列表 | ApiMessageReminderController |
| 7 | POST | `/search` | 聚合搜索（各类型第一页分组） | ApiSearchController |
| 8 | POST | `/search/edu` | 教育平台聚合搜索（仅教育来源） | ApiSearchController |
| 9 | POST | `/search/list` | 分类搜索（单类型翻页） | ApiSearchController |

---

## 3. 接口详情

### 3.1 POST `/api/message/page` — 消息分页列表

**入参** `MessagePageQuery`（body，可空）：

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| category | String | 否 | 统一分类，不传=`ALL`。可选 ALL/COURSE/CLASS/HOMEWORK/ORDER/ACTIVITY/SYSTEM/OTHER，非法值报"不支持的消息分类" |
| isRead | Integer | 否 | 已读状态：不传全部，0 未读，1 已读 |
| keyword | String | 否 | 关键词（自动 trim） |
| pageNum | Integer | 否 | 页码，<1 按 1 |
| pageSize | Integer | 否 | 每页条数，默认 20，上限 50（`central.bff.message.page-size-max`），<1 按 20 |

**出参** `MessagePageVO`：

| 字段 | 类型 | 说明 |
|---|---|---|
| total | Long | 各来源命中总数之和 |
| page / size | Integer | 当前页 / 页大小 |
| hasMore | Boolean | `pageNum*size < min(total, maxFetchSize=2000)` |
| unreadTotal | Long | 未读总数（内部调 categoryCount 得出） |
| partial | Boolean | 任一来源失败或计数失败为 true |
| list | MessageItemVO[] | 当前页卡片（见 3.1.1） |

**MessageItemVO 字段**：`messageKey`（SOURCE:ID）、`source`（EDU/MALL）、`category`/`categoryName`、`subType`（EDU 取 bizType，MALL 取 msgType）、`extData`（来源扩展数据原文字符串，取不到为 null）、`title`、`summary`、`isRead`（0/1）、`publishTime`（yyyy-MM-dd HH:mm:ss，取 actualSendTime，缺省 createdTime）、`linkType`/`linkValue`、`buttonText`、`attachmentCount`。

**内部逻辑**：
1. 参数归一后计算 `fetchSize = min(pageNum*pageSize, 2000)` —— **全局分页**：每个来源取到全局偏移之前的全部记录，合并排序后截取当页（避免各来源各取第 N 页合并导致记录永久丢失）。
2. `CompletableFuture` 并行调用全部 `MessageSource.page`（消息线程池，单来源超时 `timeout-millis`，yml 配 3000ms），失败置 `partial=true` 并跳过该来源。
3. 合并排序：`publishTime` 倒序（null 最后），`messageKey` 倒序兜底；按 `(pageNum-1)*size` 全局偏移截取。
4. 内部再调 `categoryCount` 回填 `unreadTotal`。

**来源 A — EDU（EduMessageSource）** → 教育平台 `POST /a/course/v1/message/pageMessage`：
- 统一分类经 `edu-category-mapping` 映射到教育 msgType（CLASS→CLASS_ACTIVITY、COURSE→COURSE、HOMEWORK→TASK_EXAM、ACTIVITY→ACTIVITY、SYSTEM→SYSTEM）；一个分类对应多个 msgType 时逐个调用再合并；ALL 时单次不带 msgType。
- 教育接口单页有上限，按 `downstream-page-size=200` 分段拉取（pageNum 递增）直到取满 fetchSize。
- 教育侧对未知 msgType 静默降级为不过滤，BFF 按 `allowedTypes` 二次兜底过滤防串类。
- 跳转：`EduExtDataSupport` 按 bizType 拼 H5 链接（linkType=2），`extData` 结构为 `{accountId: {...}}` 取当前用户子对象：
  - MSG_TYPE_07（作业）→ qrType=answer、id=courseId、按钮"去作业"，追加 examTaskId；
  - MSG_TYPE_08（考试）→ qrType=answer、id=courseId、按钮"去考试"，追加 examId；
  - MSG_TYPE_06（答题）→ qrType=answer、id=classroomId、按钮"去答题"，追加 questionId；
  - MSG_TYPE_05（课堂）→ qrType=home、id=classroomId、按钮"查看"；
  - MSG_TYPE_09（上课）→ qrType=home、id=classroomId、按钮"去上课"；其余 bizType → 按钮"立即签到"。
  - URL 形如 `{h5-base-url}/student/home?qrType=&classCode=&nodeId=&id=&t=QZ|CRM&...`。

**来源 B — MALL（MallMessageSource）** → hub `POST /internal/message/page`（见 3.1.2）：
- `mall-category-mapping`：SYSTEM→MALL_SYSTEM；ORDER→MALL_ORDER/MALL_LOGISTICS；ACTIVITY→MALL_PROMOTION/MALL_COUPON；subType 透出原 msgType。
- 摘要：HTML 标签剥离后截 120 字。linkType=0（无跳转）。hub 单页封顶 200，同样分段拉取。

#### 3.1.2 hub 侧 `/internal/message/page` 的表与 SQL 逻辑（MessageQueryManager.pageList）

| 表 | 角色 | 关键条件/字段 |
|---|---|---|
| `HUB_MSG_TR_MESSAGE_USER` | 用户消息接收/已读子表（实体 HubMsgTrMessageOrgUser） | `USER_ID` = 当前用户、`IS_READ`（可选过滤）、`CREATED_TIME`=接收时间（排序倒序、also 作 publishTime） |
| `HUB_MSG_TF_MESSAGE` | 消息主表 | LEFT JOIN ON ID=MESSAGE_ID；`SEND_STATUS`=已发送(2)、`SEND_METHOD`=1 立即发送 或 =2 且 `SCHEDULED_TIME`<=now、`MSG_TYPE` IN（可选）、`TITLE`/`CONTENT` LIKE 关键词、`DELETED`=0 |
| `HUB_PRJ_td_app`（`HUB_PRJ_TD_APP`）+ `HUB_SYS_TD_DICT_ITEM` | 来源系统 appCode → 字典中文名 | 回填 sourceSystem 展示名 |

### 3.2 POST `/api/message/categoryCount` — 未读分类计数

**入参**：无（登录态取用户）。
**出参** `MessageCategoryCountVO`：`unreadTotal`（Long）、`categories[]`（category/categoryName/count，按枚举固定顺序，含 0 值分类）、`partial`（Boolean）。

**内部逻辑**：
1. Redis 缓存 `bff:message:unread:{accountId}`（TTL 30s，`unread-cache-ttl-seconds`），命中直接返回。
2. 未命中并行调各来源 categoryCount，按分类求和后写缓存。
   - EDU → `POST /a/course/v1/message/unread/categoryCount`：按 `categoryOfEduMsgType` 把教育 msgType 映射回统一分类求和。
   - MALL → hub `POST /internal/message/unread/category-count`（表：`HUB_MSG_TR_MESSAGE_USER`（user_id、is_read=0）⨝ `HUB_MSG_TF_MESSAGE`（send_status=SENT、send_method 立即/定时已到点），GROUP BY MSG_TYPE），结果只保留商城 5 类 msgType 并映射到统一分类。
3. **缓存失效**：batchRead/readAll 任一来源成功后删除该用户缓存。

### 3.3 POST `/api/message/detail` — 消息详情

**入参** `MessageDetailQuery`：`messageKey`（String，必填，格式 `SOURCE:ID`，如 `EDU:100001`）。
**出参** `MessageDetailVO`：`messageKey`、`source`、`category`/`categoryName`、`subType`、`title`、`content`、`publishTime`、`isRead`、`attachments[]`（fileName/fileUrl/fileSize）、`extData`、`linkType`/`linkValue`/`buttonText`、`blocks`（结构化内容块，商城订单消息用，当前恒空数组）。

**内部逻辑**：
1. `MessageKeyUtils.parse` 解析来源与 ID：格式错误/来源不支持/空值 → 参数错误。
2. 路由到对应 MessageSource.detail，返回 null → "消息不存在或已失效"。
   - EDU → `POST /a/course/v1/message/detail`（教育侧详情**不隐式已读**）；跳转按钮规则同 3.1（EduExtDataSupport）。
   - MALL → hub `POST /internal/message/detail`：**查询成功即自动已读**（`HUB_MSG_TR_MESSAGE_USER.IS_READ` 置 1、`HUB_MSG_TF_MESSAGE.READ_COUNT` +1），因此返回 isRead 恒为 1、linkType=0。
3. BFF 本身不改已读状态（"已读留在原系统，BFF 只做路由"）。

**hub 侧表**：`HUB_MSG_TF_MESSAGE`（主表）、`HUB_MSG_TF_MESSAGE_ATTACHMENT`（附件）、`HUB_MSG_TR_MESSAGE_USER`（已读回写）。

### 3.4 POST `/api/message/batchRead` — 批量标记已读

**入参** `MessageBatchReadQuery`：`messageKeys`（String[]，可空；**不传或空数组 = 全部已读**）。
**出参** `MessageBatchReadVO`：`successCount`（Integer，已标记条数）、`failedSources`（String[]，失败来源编码）。

**内部逻辑**：
1. messageKey 按来源分组；空列表时对每个已注册来源以"全读"方式调用（原系统原生支持）。
2. 逐来源调用（单来源异常不中断其它来源，进 failedSources）：
   - EDU → `POST /a/course/v1/message/batchRead`，ID 按 `batch-read-size=100` 分批；空 = 教育侧全读。
   - MALL → hub `POST /internal/message/read/batch`：
     - `UPDATE HUB_MSG_TR_MESSAGE_USER SET IS_READ=1 WHERE USER_ID=? AND IS_READ=0 [AND MESSAGE_ID IN (...)]`（事务）；
     - 先查受影响记录按 messageId 分组，主表 `HUB_MSG_TF_MESSAGE.READ_COUNT` 按增量 `READ_COUNT = READ_COUNT + n` 累加。
     - 注意：空 ID 全读会覆盖该用户**全部 hub 消息**（含非商城来源），产品已确认。
3. 任一来源成功 → 删除未读计数缓存 `bff:message:unread:{accountId}`。

### 3.5 POST `/api/message/readAll` — 全部标记已读

无入参；等价 `batchRead` 不传 messageKeys，语义与出参同 3.4。

### 3.6 POST `/api/message/reminder/list` — 消息提醒

**入参** `ReminderListRequest`：`limit`（Integer，可空，默认 20，最大 50）。
**出参** `ReminderVO[]`：`messageId`、`type`（BFF 统一编码）、`typeName`、`title`、`content`、`linkType`、`linkValue`、`buttonText`、`receiveTime`（yyyy-MM-dd HH:mm:ss）。

**内部逻辑**：
1. 登录校验（accountId 为空 → 未登录 401）。
2. 查 hub `POST /internal/message/unread/list`（`HubMessageFeignClient.listUnread`）：
   - 入参：userId、bizTypes（配置 `central.bff.reminder.biz-types`，默认 MSG_TYPE_09/MSG_TYPE_06，为空则直接返回 []）、withinMinutes（`query-minutes=30`）、limit。
   - hub 表逻辑（MessageQueryManager.listUnread）：`HUB_MSG_TR_MESSAGE_USER`（USER_ID、IS_READ=0、未撤回 IS_WITHDRAWN=0 或 NULL、CREATED_TIME >= now-30min）⨝ `HUB_MSG_TF_MESSAGE`（SEND_STATUS=SENT、BIZ_TYPE IN、SEND_METHOD 立即/定时已到点、AUTH_START_TIME/AUTH_END_TIME 授权窗口内），按接收时间倒序，limit≤50，不计 count。字典 `MSG_TYPE`/`MSG_BIZ_TYPE` 补名称。
3. 提醒类型映射 `ReminderType`：hub bizType **MSG_TYPE_09**→CLASS（上课提醒，按钮"去上课"）、**MSG_TYPE_06**→ANSWER（答题提醒，按钮"去答题"）；未知 bizType 跳过。
4. **已下发去重**：`ReminderShownStore` 用 Redis `SETNX message:remind:shown:{userId}:{type}:{messageId}`（TTL `shown-minutes=40`）；非首次下发跳过该条（且**不标记已读**）；Redis 异常时放行（宁多勿漏）。
5. 跳转拼接 `ReminderLinkBuilder`（linkType=2）：`{h5-base-url}/student/home?...`
   - CLASS：`qrType=home&classCode={extData.classCode}&nodeId={登录nodeId}&id={extData.coursewareId}&t=CRM`；
   - ANSWER：`qrType=answer&classCode=&nodeId=&id={extData.classroomId}&questionId={extData.questionId}&t=QZ`；
   - extData 解析失败则只拼存在的参数；字段 URL 编码。
6. 商城消息不在本接口（提醒只查 hub 来源）。

### 3.7 POST `/api/search` — 聚合搜索

**入参** `SearchRequest`（body，可空）：

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| keyword | String | 否* | 空白时不访问上游，groups=[]；超长（>50）报"关键词过长" |
| types | String[] | 否 | 只查这些类型；不传/空=全部。编码同 SearchModule，未知编码报参数错误，重复去重 |
| size | Integer | 否 | 每模块预览条数，默认 10，上限 20 |

**出参** `SearchResultVO`：`groups[]`（SearchGroupVO）。
**SearchGroupVO**：`type`、`typeName`（分组标题）、`total`、`page`、`size`、`hasMore`、`list[]`（SearchItemVO）。
**SearchItemVO（卡片外壳，各类型相同）**：`type`、`typeName`、`itemId`、`title`、`cover`、`summary`、`badge`、`tags[]`、`linkType`（0/1/2）、`linkValue`、`buttonText`（有才画按钮，与卡片同跳转）、`data`（类型专有字段对象，按 type 解析）。

**内部逻辑**：
1. keyword 归一（trim、空 → groups=[]）；构建 `SearchQuery`（携带登录态 userId/accountId/roleType/nodeId/orgId，未登录全 null）。
2. 可见来源过滤：未登录剔除需登录类型（loginRequired）；学生剔除 teacherOnly，教师剔除 studentOnly。
3. types 过滤（去重、校验），各来源**并行**查第一页（`searchExecutor`，超时 `central.bff.search.timeout-millis=4000`），单来源失败/超时 → 该组空分组（不报错）。
4. 按 `SearchModule` 固定顺序收成 groups：教师课程、学生课程、书、作业（教师/学生）、考试（教师/学生）、笔记、课件（教师/学生）、政策、直播、商品、活动。没有命中或未接入的类型不出现。

**类型编码 SearchModule**：

| code | typeName | 登录要求 | 来源 |
|---|---|---|---|
| TEACHER_COURSE / STUDENT_COURSE | 课程 | 需登录 | 教育平台 |
| BOOK | 书 | 需登录 | 教育平台 |
| TEACHER_HOMEWORK / STUDENT_HOMEWORK | 作业 | 需登录 | 教育平台 |
| TEACHER_EXAM / STUDENT_EXAM | 考试 | 需登录 | 教育平台 |
| NOTE | 笔记 | 需登录 | 教育平台 |
| TEACHER_COURSEWARE / STUDENT_CLASSROOM | 课件 | 需登录 | 教育平台 |
| POLICY | 政策 | 免登录 | 健康门户 RWS |
| LIVE | 直播 | 免登录 | hub `/api/live/session/page` |
| PRODUCT | 商品 | 免登录 | 商城服务 |
| ACTIVITY | 活动 | 免登录 | **未接入**（不会出现在结果） |

**各来源数据面**：
- **教育（EduSearchSource，10 类）** → `EduAppSearchFeignClient`：
  - 课程 `POST /a/course/v1/course/page`（教师）/`/a/course/v1/course/studentCourse/page`（学生），参数 pageNum/pageSize/courseName；
  - 书 `/a/course/v1/textBook/allTextBook`；作业 `/a/course/v1/examTask/teacher/list|student/myTaskList`（pageNo/pageSize/name）；考试 `/a/course/v1/exam/teacher/list|student/myExamList`；笔记 `/a/tools/v1/note/noteList`（page/size）；课件 `/a/course/v1/courseware/page`（QueryString，parentId=0、nodeId 必传）；学生课件查上课记录 `/a/classroom/v1/manager/student/classroomList`（仅 coursewareName，无分页）。
  - 列表字段名差异：IPage 用 `records`、作业/考试用 `list`、上课记录直接是数组；total 取 `data.total`，缺省按条数兜底。
- **政策（PolicySearchSource）** → `HealthPolicyService.listPolicies()`（健康门户 RWS 全量列表）：**不支持关键词查询**，服务端拉全量（内存缓存 `policy-cache-seconds=60`）后按标题内存过滤。
- **直播（LiveSearchSource）** → hub `POST /api/live/session/page`（LiveSessionQueryManager，表 `HUB_LIVE_RESERVATION`/`HUB_LIVE_TASK`/`HUB_LIVE_ROOM`/`HUB_LIVE_RECORD`；已取消不展示、回放过期不展示）。
- **商品（ProductSearchSource）** → `MallProductSearchService.search`（商城 Feign）；跳转地址由 `central.bff.search.product.link-template` 生成（`{itemId}` 替换为商品 ID），linkType 默认 2（外链）。

**data 专有字段（按 type）**：`BookSearchData`（主编 editor、isbn/eisbn、publishTime、resourceId、bookName…上游原文透传）、`CourseSearchData`（term、createdName、courseName、courseStatistic、nodeId…）、`HomeworkSearchData`（taskId、status ONGOING/NOT_STARTED/FINISHED、score、publishTime、teacherName、startTime、courseId、classId…）、`ExamSearchData`、`NoteSearchData`（含 NoteHighlightVO 高亮）、`CoursewareSearchData`、`PolicySearchData`、`LiveSearchData`、`ProductSearchData`（price/marketPrice/shopName…）、`ActivitySearchData`。完整字段见《APP搜索/01_前台字段》。

### 3.8 POST `/api/search/edu` — 教育平台聚合搜索

**入参** `EduSearchRequest`：`keyword`、`size`（同 3.7 语义；**不开放 types**）。
**出参** `SearchResultVO`（同 3.7）。
**内部逻辑**：服务端固定 types=教育 10 类（EDU_TYPES），复用 3.7 流程；不查政策/直播/商品/活动；这 10 类均需登录，**未登录时 groups=[]**。

### 3.9 POST `/api/search/list` — 分类搜索

**入参** `SearchListRequest`：

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| keyword | String | 否* | 空白 → list=[]、total=0 |
| type | String | **是** | SearchModule 编码，未知/未接入报参数错误 |
| page | Integer | 否 | 默认 1，<1 按 1 |
| size | Integer | 否 | 默认 10，上限 20 |

**出参** `SearchListVO`：`type`、`typeName`、`total`、`page`、`size`、`hasMore`、`list[]`（SearchItemVO，同 3.7）。
**内部逻辑**：定位单来源查当页；未登录且该类型需登录 → 空页；来源失败/无命中 → list=[]、total=0；翻页保持 keyword/type 不变 page+1。卡片字段与聚合搜索一致。

---

## 4. 涉及数据表与存储汇总

### 4.1 BFF 直接存储（仅 Redis，无业务库）

| Key | 写入点 | TTL | 用途 |
|---|---|---|---|
| `bff:message:unread:{accountId}` | MessageCenterManager | 30s | 未读分类计数缓存，已读后删除 |
| `message:remind:shown:{userId}:{type}:{messageId}` | ReminderShownStore（SETNX） | 40min | 提醒已下发去重 |

### 4.2 hub（central-service-hub，PostgreSQL）

| 表 | 用途 | 被哪些接口用到 |
|---|---|---|
| `HUB_MSG_TF_MESSAGE` | 消息主表（MSG_TYPE、BIZ_TYPE、TITLE、CONTENT、EXT_DATA、SEND_STATUS、SEND_METHOD、SCHEDULED_TIME、AUTH_START/END_TIME、ACTUAL_SEND_TIME、READ_COUNT、SOURCE_SYSTEM…） | message/page、categoryCount、detail、batchRead、reminder/list |
| `HUB_MSG_TR_MESSAGE_USER` | 用户消息接收/已读表（USER_ID、MESSAGE_ID、IS_READ、IS_WITHDRAWN、CREATED_TIME=接收时间） | 同上（全部） |
| `HUB_MSG_TF_MESSAGE_ATTACHMENT` | 消息附件 | message/detail |
| `HUB_MSG_TR_MESSAGE_ORG_SCOPE` / `HUB_MSG_TR_MESSAGE_RESOURCE_SCOPE` / `HUB_MSG_TR_MESSAGE_ORG_ROLE` | 发送范围（机构/资源目录/角色） | 后台侧详情（App 接口不直接用） |
| `HUB_MSG_IDEMPOTENT` | 消息写入幂等 | 写入链路（商城经 `/openapi/v1/message/outsiderCreate` 落表） |
| `HUB_PRJ_TD_APP` + `HUB_SYS_TD_DICT_ITEM` / `HUB_SYS_TD_DICT_TYPE` | 来源 appCode→字典名、MSG_TYPE/MSG_BIZ_TYPE 字典 | page、detail、categoryCount、reminder |
| `HUB_LIVE_TASK` / `HUB_LIVE_ROOM` / `HUB_LIVE_RESERVATION` / `HUB_LIVE_RECORD` | 直播任务/房间/预约/回放 | search（LIVE 组） |

> 另有 `HUB_MSG_TF_MESSAGE_RECEIVE`（MessageQueryMapper 后台两段式查询用），与 `HUB_MSG_TR_MESSAGE_USER` 并存，App 内部接口走后者。

### 4.3 外部系统（表不在本仓）

| 系统 | 接口族 | 说明 |
|---|---|---|
| 教育平台 | `/a/course/v1/message/*`、`/a/course/v1/**`、`/a/tools/v1/note/*`、`/a/classroom/v1/**` | 消息（EDU 来源）与教育 10 类搜索；鉴权 Cookie `pmph_token`（EduTokenCaptureFilter 透传） |
| 商城 | 商品 search/list/info | 搜索 PRODUCT 组；商城消息经 hub openapi 写入 hub 消息表 |
| 健康门户 RWS | 政策列表 | 搜索 POLICY 组，全量拉取内存过滤 |

---

## 5. 关键配置（`central.bff.*`）

| 配置 | 默认值 | 说明 |
|---|---|---|
| message.timeout-millis | 6000（yml 覆盖 3000） | 单来源调用超时 |
| message.page-size-max | 50 | 消息分页上限 |
| message.max-fetch-size | 2000 | 全局分页单次最大拉取量 |
| message.downstream-page-size | 200（封顶 200） | 下游分段拉取页大小 |
| message.unread-cache-ttl-seconds | 30 | 未读计数缓存 |
| message.batch-read-size | 100 | 已读分批大小 |
| message.h5-base-url | https://sc.renweishe.com/h5_app | 教育消息跳转 H5 前缀 |
| message.edu-category-mapping | CLASS→CLASS_ACTIVITY, COURSE→COURSE, HOMEWORK→TASK_EXAM, ACTIVITY→ACTIVITY, SYSTEM→SYSTEM | 统一分类↔教育 msgType |
| message.mall-category-mapping | SYSTEM→MALL_SYSTEM, ORDER→MALL_ORDER/MALL_LOGISTICS, ACTIVITY→MALL_PROMOTION/MALL_COUPON | 统一分类↔商城 msgType |
| reminder.biz-types | MSG_TYPE_09, MSG_TYPE_06 | 向 hub 查询的业务类型 |
| reminder.query-minutes | 30 | 提醒查询时间窗 |
| reminder.shown-minutes | 40 | 已下发去重缓存时长 |
| reminder.h5-base-url | https://sc.renweishe.com/h5_app | 提醒跳转 H5 前缀 |
| search.timeout-millis | 4000 | 单来源搜索超时 |
| search.default-size / max-size | 10 / 20 | 每模块预览条数 |
| search.max-keyword-length | 50 | 关键词长度上限 |
| search.policy-cache-seconds | 60 | 政策全量列表内存缓存 |
| search.product.link-type / link-template | 2 / `https://sc.renweishe.com/mall-pre/mobile/pages/product/index?id={itemId}` | 商品跳转 |

---

## 6. 错误与降级约定

| 场景 | 行为 |
|---|---|
| 消息接口未登录 | 401 未登录 |
| messageKey 格式错/来源不支持 | 参数错误 |
| 消息详情查不到 | "消息不存在或已失效" |
| 单消息来源调用失败/超时 | 该来源跳过，`partial=true`，其余照常 |
| 单搜索来源失败/超时 | 该分组返回空分组，其余照常 |
| category/搜索 type 未知编码 | 参数错误 |
| 关键词超长（搜索） | 参数错误"关键词过长" |
| Redis 不可用 | 未读缓存穿透重查；提醒去重放行（宁多勿漏） |
