# userName / employeeNo 批量查询改造方案（账号管理分页列表）

> 服务：`central-service/central-service-user`
> 范围：仅 `POST /admin/user/account-list`（账号维度，`AccountListQueryDTO`），不动 `/admin/user/list`（自然人维度）
> 状态：**已实施并通过编译验证**（2026-12-15，分支 `feature_1215_search_account_list`）
> 关联文档：[admin-user-account-list-接口文档.md](./admin-user-account-list-接口文档.md)

---

## 1. 背景与需求

前端「账号」搜索条件通过入参 `userName` 传给后端，当前仅支持**单值模糊**查询。业务需要一次批量查询多个账号（批量粘贴场景），要求：

- **新增一个入参**承载批量账号（不改原 `userName` 语义，向后兼容）；
- 对账号列表 `POST /admin/user/account-list` 进行批量查询；
- **仅改造当前接口**，不涉及 `/admin/user/list` 等其它接口。

## 2. 现状分析（userName 现有查询链路）

链路：`AdminUserController#accountList` → `AdminUserQueryManager#prepareAccountListQuery` → `UserQueryMapper.xml#accountListFilter`。

| 环节 | 现状 |
|---|---|
| 入参 | `AccountListQueryDTO.userName: String`（"用户名（模糊）"） |
| 预处理 | 仅 `trim`；USER_NAME 为明文列，**不做 SM4 加密**（区别于 realName/mobile） |
| SQL | `AND a.USER_NAME LIKE '%' \|\| #{f.userName} \|\| '%'`（前后模糊，参数绑定防注入） |
| 空值 | `null`/空串不拼条件 |
| 叠加 | 与其它条件 AND；只查账号表 `USER_NAME`（登录账号），不查用户表 |
| 生效范围 | `accountListFilter` 被 `pageAccountList`（列表）与 `countAccountStatistics`（统计）**共用** |

**两个隐含特性**（改造需决策）：
1. LIKE 通配符未转义：输入 `%`/`_` 会当通配符（单值模糊下可算特性）；
2. 前置 `%` 不走索引，批量若做 N 个 OR LIKE 扫描代价成倍放大。

**对比**：`/admin/user/list` 的 `userName` 是双路模糊（用户表 `USER_NAME` LIKE **OR** EXISTS 绑定账号 `USER_NAME` LIKE），本方案明确不改。

## 3. 方案比选

| 方案 | 做法 | 评估 | 结论 |
|---|---|---|---|
| **A. 新增 `userNames: List<String>`** | 与现有 `accountIds/userIds/orgIds` 的"单值+复数列表"约定一致 | 契约清晰、类型安全、改动集中 3 处 | **采纳** |
| ├ A1. 批量**精确 IN** | `a.USER_NAME IN <foreach>` | 结果可控（不误伤 `user1`/`user11`）、可走索引、无通配符问题 | **采纳** |
| └ A2. 批量模糊 OR LIKE | N 个 `LIKE` OR 串联 | 与单值语义对称，但交叉命中膨胀、性能差 | 弃 |
| B. `userName` 传分隔符串由后端拆分 | 前端契约不动 | 无法区分含分隔符的单个账号，Swagger 契约弱 | 弃 |
| C. 独立批量查询接口 | 新端点 | 与列表筛选解耦，但改动面大，当前需求用不上 | 弃 |

**选型：方案 A1**。批量=精确 IN（与其它列表字段口径一致），单值 `userName` 保持模糊不变（完全向后兼容）。

## 4. 最终口径

| 决策点 | 口径 |
|---|---|
| 命名 | `userNames: List<String>`（对齐 `userIds/accountIds` 风格） |
| 匹配方式 | **精确 IN**（`a.USER_NAME IN`） |
| 上限 | **1000 条**（业务要求 1000；恰为 Oracle IN 表达式上限，不可再调大，超限 ORA-01795） |
| 超限行为 | 报 400 `userNames 数量超上限：1000`，**不静默截断** |
| 归一化 | trim → 去空 → 去重（保持传入顺序） |
| 空列表/全空格 | 视为不传，不拼条件（与单值空串行为对齐） |
| 与单值关系 | `userName`（模糊）与 `userNames`（精确）同传时取 **OR 并集**（组内 OR、组间 AND，2026-12-15 按前端实际场景确认调整，原 AND 交集弃用） |
| 影响范围 | 仅账号维度 DTO + `accountListFilter`；`/admin/user/list` 不动 |

## 5. 改造设计（3 个改动点）

### 5.1 入参 — `AccountListQueryDTO.java`

```java
@Schema(description = "用户名列表（精确匹配，批量查询，上限 1000；与 userName 同时传入时两者取 OR 并集）")
private List<String> userNames;
```

### 5.2 归一化 — `AdminUserQueryManager`

类顶部新增常量：

```java
/** 批量字符串条件上限（1000 为 Oracle IN 列表表达式上限，不可再调大） */
private static final int MAX_BATCH_IN_VALUES = 1000;
```

`prepareAccountListFilters`（与 accountId 解析、角色/终端校验同一预处理环节）新增调用；归一化抽为公共方法，批量字段复用：

```java
// 批量用户名/学号工号：trim/去空/去重后精确 IN；空集合视为不传；超上限拒绝（不静默截断）
f.setUserNames(normalizeBatchValues(f.getUserNames(), "userNames"));
f.setEmployeeNos(normalizeBatchValues(f.getEmployeeNos(), "employeeNos"));
```

```java
/** 批量字符串条件归一化：trim/去空/去重；空集合返回 null（视为不传）；超上限报 400（不静默截断）。 */
private static List<String> normalizeBatchValues(List<String> values, String fieldName) {
    if (values == null) {
        return null;
    }
    List<String> normalized = values.stream()
            .filter(StringUtils::isNotBlank)
            .map(String::trim)
            .distinct()
            .toList();
    if (normalized.size() > MAX_BATCH_IN_VALUES) {
        throw BizException.badRequest(fieldName + " 数量超上限：" + MAX_BATCH_IN_VALUES);
    }
    return normalized.isEmpty() ? null : normalized;
}
```

### 5.3 SQL — `UserQueryMapper.xml#accountListFilter`

紧随单值 `userName` 的 LIKE 条件之后：

```xml
<!-- 账号条件：单值模糊 与 批量精确 IN 同传时取 OR 并集；均无则不拼 -->
<if test="(f.userName != null and f.userName != '') or (f.userNames != null and f.userNames.size() &gt; 0)">
    AND (
    <trim prefixOverrides="OR ">
        <if test="f.userName != null and f.userName != ''">
            OR a.USER_NAME LIKE '%' || #{f.userName} || '%'
        </if>
        <!-- 批量用户名：精确 IN（Manager 已 trim/去空/去重） -->
        <if test="f.userNames != null and f.userNames.size() &gt; 0">
            OR a.USER_NAME IN
            <foreach collection="f.userNames" item="batchUserName" open="(" separator="," close=")">
                #{batchUserName}
            </foreach>
        </if>
    </trim>
    )
</if>
```

出参 `AccountAdminListVO`、分页、排序（`CREATED_TIME DESC, ID DESC`）均不涉及。

### 5.4 扩展：`employeeNos`（学号/工号批量，同口径追加）

追加需求：工号字段 `employeeNo` 与账号逻辑一致支持批量。口径与 `userNames` **完全一致**（批量精确 IN、上限 1000、超限 400、空列表视为不传、与单值同传取 OR 并集），差异仅字段与列名：

- 入参：`AccountListQueryDTO.employeeNos: List<String>`（单值 `employeeNo` 模糊语义不变）；
- 归一化：复用 5.2 的 `normalizeBatchValues`（错误信息按字段名区分，如「employeeNos 数量超上限：1000」）；
- SQL：条件挂 `a.EMPLOYEE_NO`，**仅加在 `accountListFilter`**（`userListFilter` 中的同名模糊条件未动，符合"仅当前接口"范围）。

```xml
<!-- 学号/工号条件：单值模糊 与 批量精确 IN 同传时取 OR 并集；均无则不拼 -->
<if test="(f.employeeNo != null and f.employeeNo != '') or (f.employeeNos != null and f.employeeNos.size() &gt; 0)">
    AND (
    <trim prefixOverrides="OR ">
        <if test="f.employeeNo != null and f.employeeNo != ''">
            OR a.EMPLOYEE_NO LIKE '%' || #{f.employeeNo} || '%'
        </if>
        <!-- 批量学号/工号：精确 IN（Manager 已 trim/去空/去重） -->
        <if test="f.employeeNos != null and f.employeeNos.size() &gt; 0">
            OR a.EMPLOYEE_NO IN
            <foreach collection="f.employeeNos" item="batchEmployeeNo" open="(" separator="," close=")">
                #{batchEmployeeNo}
            </foreach>
        </if>
    </trim>
    )
</if>
```

## 6. 影响面

| 接口 | 影响 |
|---|---|
| `POST /admin/user/account-list` | 新增 `userNames`、`employeeNos` 入参，其余行为不变 |
| `POST /admin/account/statistics` | 与列表**共用同一 DTO 与 `accountListFilter`**，自动获得批量能力；其契约本就是"请求体与 account-list 相同"，口径保持一致 |
| `POST /admin/user/list`（及按用户统计） | **不受影响**（`UserListQueryDTO`/`userListFilter` 未动） |
| 其它写操作接口 | 不涉及（只读查询改造） |

## 7. 边界与异常

1. 传 1001 条 → 400「<字段名> 数量超上限：1000」；恰好 1000 条放行（Oracle IN 边界值可用）。
2. `[]`、`null`、全空格/空串列表 → 不拼条件，等同全量（与单值空串行为一致，调用方注意）。
3. 重复值、首尾空格 → 自动去重/trim，不影响结果。
4. 含 `%`/`_` 的账号名：批量精确 IN 能准确命中（单值模糊路径行为不变，通配符仍生效）。
5. 单值+批量同传为 **OR 并集**：如 `userName="user"` + `userNames=["a","b"]`，结果是「名字含 user **或** 属于 a/b」的并集；跨维度（账号×工号）之间仍为 AND。ID 类单值+列表（accountIds 等）保持 AND 交集不变。
6. 空结果集正常返回空页，不报错。

## 8. 验证

已执行：
- Mapper XML 解析合法（`minidom.parse` 通过）；
- `mvn compile -pl central-service/central-service-user -am -DskipTests` **通过**（两次改动后各验证一次）。

建议功能回归（联调/测试环境）：
- [ ] 单值 `userName` 模糊回归不受影响；
- [ ] `userNames`/`employeeNos` 批量精确命中/不命中；
- [ ] 单值+批量同传 **OR 并集**正确（userName+userNames、employeeNo+employeeNos）；
- [ ] 空列表、全空格、重复值、1001 条超限 400、恰好 1000 条放行（两个字段各验）；
- [ ] 含 `%`/`_` 账号名批量可命中；
- [ ] `/admin/account/statistics` 传 `userNames` 后计数与列表 `total` 一致。

## 9. 交付记录

| 项 | 记录 |
|---|---|
| 代码 | `3d471bb8`（userNames 批量精确查询）+ `ac31276f`（上限 500→1000）+ `c3b740a3`（employeeNos 同口径批量，归一化抽公共方法）+ `f1cdfc9b`（单值+批量同传改 OR 并集），分支 `feature_1215_search_account_list`，**均待推送**（远端 `rwgit.renweishe.com` 凭证未配置） |
| 接口文档 | [admin-user-account-list-接口文档.md](./admin-user-account-list-接口文档.md)，资产仓 `a66d399` + `6ce590b`（已推送） |
| 请求示例 | `POST /admin/user/account-list` body：`{"userNames": ["s20240001","t10086"], "employeeNos": ["20240001","20240002"], "pageNum": 1, "pageSize": 20}` |
