# central-service-user 接口文档 — 账号管理分页列表

> 服务：`central-service/central-service-user`（Spring Boot + MyBatis-Plus，Oracle 方言 SQL）
> 接口：`POST /admin/user/account-list`（Controller 映射 `/admin/user` + `/account-list`）
> 定位：后台「账号管理」分页查询，**账号维度**（主表 `HUB_USR_TF_ACCOUNT`），区别于自然人维度的 `/admin/user/list`。
> 更新时间：2026-12-15（依据代码梳理，源码为准）

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| 方法 / 路径 | `POST /admin/user/account-list` |
| Content-Type | `application/json`（body 可空，不传按无条件查询） |
| Controller | `AdminUserController#accountList`（`com.pmph.central.user.controller.admin`） |
| 编排层 | `AdminUserQueryManager#pageAccountList`（只读用例，不持有事务） |
| SQL | `UserQueryMapper#pageAccountList` + `listLastLogins`（`UserQueryMapper.xml`） |
| 出参 | `RspDataEntity<IPage<AccountAdminListVO>>` |
| 权限 | 无 `@AdminModule` 权限点拦截（对比：写操作接口要求 `biz_user_list:*`）；`@StepLog` 记录调用日志 |
| 关联接口 | `/admin/account/statistics`（账号统计）复用同一筛选 SQL 片段 `accountListFilter`，请求体与本接口相同 |

---

## 2. 入参 `AccountListQueryDTO`（POST JSON body，整体可空）

### 2.1 查询条件

| 字段 | 类型 | 匹配方式 | 说明 |
|---|---|---|---|
| accountId | String | 纯数字 → `a.ID =` 精确；否则 `TO_CHAR(a.ID) LIKE %..%` | 账号 ID，模糊/精确自动判别 |
| accountIds | List\<Long> | `a.ID IN` | 批量精确；与 `accountId` 同时传入时 **AND 同时生效** |
| userId | Long | `a.USER_ID =` | 按绑定用户（自然人）精确匹配 |
| userIds | List\<Long> | `a.USER_ID IN` | 批量精确，与 `userId` AND 叠加 |
| userName | String | `a.USER_NAME LIKE %..%` | 登录账号，模糊（自动 trim） |
| userNames | List\<String> | `a.USER_NAME IN` | 登录账号**批量精确匹配**，上限 1000（超限 400；1000 为 Oracle IN 表达式上限）；trim/去空/去重，空列表视为不传；与 `userName` 同时传入时两者取 **OR 并集** |
| realName | String | SM4 加密后 `a.REAL_NAME = 密文` | 姓名**等值**（SM4 加密列无法模糊） |
| mobile | String | SM4 加密后 `a.MOBILE = 密文` | 手机号**等值**（同上） |
| employeeNo | String | `a.EMPLOYEE_NO LIKE %..%` | 学号/工号，模糊 |
| employeeNos | List\<String> | `a.EMPLOYEE_NO IN` | 学号/工号**批量精确匹配**，上限 1000（超限 400；1000 为 Oracle IN 表达式上限）；trim/去空/去重，空列表视为不传；与 `employeeNo` 同时传入时两者取 **OR 并集** |
| orgId / orgIds | Long / List\<Long> | `a.ORG_ID = / IN` | 所属机构（账号表 ORG_ID） |
| orgName | String | `o.ORG_NAME LIKE %..%` | 机构名称模糊（经 JOIN 机构表） |
| nodeId / nodeIds | Long / List\<Long> | `EXISTS(HUB_TF_ACCOUNT_ORG_NODE_ROLE r.NODE_ID =/IN ...)` | 所属院系 = 组织节点 ID，按角色关联行匹配 |
| nodeName | String | 上述 EXISTS 内 JOIN 节点表 `n.NODE_NAME LIKE %..%`（`n.DELETED=0`） | 院系名称模糊 |
| source / sources | Integer / List\<Integer> | `a.SOURCE = / IN` | 来源：1-院校导入、2-个人注册、3-管理员创建、4-SSO同步账号 |
| accountType / accountTypes | Integer / List\<Integer> | `a.ACCOUNT_TYPE = / IN` | 账号类型（字典 ACCOUNT_TYPE）：1-B端账号、2-C端账号 |
| roleType / roleTypeList | Integer / List\<Integer> | 按「最新添加」的角色匹配（见 2.3） | 角色类型：1-机构管理员、2-学院管理员、3-教师、4-学生、5-经销商、6-运营人员。非法值返回 400「角色类型 roleType 非法：x」 |
| isActivated | Boolean | `a.IS_ACTIVATED =` | 是否已激活 |
| loggedIn | Boolean | `true` → `EXISTS` 成功真实登录；`false` → `NOT EXISTS` | 是否登录过（真实登录口径见 2.3） |
| status / statuses | Integer / List\<Integer> | `a.STATUS = / IN` | 1-启用、2-禁用（冻结）、3-注销 |
| includeCancelled | Boolean | 默认 `a.STATUS != 3` | `true` 才包含注销账号；此时配合 `status=3` 可只查注销 |
| terminalType / terminalTypeList | String / List\<String> | 按最近一次登录记录的 `TERMINAL_TYPE` 精确匹配 | 字典值：pc_web / android / ios / pc_client / h5 / wechat_mp / wechat_miniapp / server |
| collegeId / collegeIds | Long / List\<Long> | `o.COLLEGE_ID = / IN` | 所属院校（兼容保留） |
| collegeName | String | `c.COLLEGE_NAME LIKE %..%` | 院校名称模糊（兼容保留） |
| createdTimeStart / createdTimeEnd | LocalDate | `a.CREATED_TIME` 闭区间 | 注册时间，yyyy-MM-dd；换算为 `[start 00:00:00, end+1 00:00:00)` |
| lastVisitTimeStart / lastVisitTimeEnd | LocalDate | 账号 `MAX(LOGIN_TIME)` 闭区间 | 最近访问时间，与列表展示值同口径 |
| pageNum | Integer | 默认 1（<1 兜底 1） | 页码 |
| pageSize | Integer | 默认 10（<1 兜底 10） | 每页条数（无上限截断） |

**叠加规则**：同名单值条件（如 `orgId`）与列表条件（如 `orgIds`）同时传入时**同时生效（AND）**；不同字段之间均为 AND。**例外**：`userName`+`userNames`、`employeeNo`+`employeeNos` 这两组同名条件同传时取 **OR 并集**（单值模糊命中或批量列表命中任一即返回），组内 OR、组间 AND。

### 2.2 内部字段（Manager 注入，调用方无需传）

`realNameCipher`、`mobileCipher`（SM4 密文）、`createdTimeFrom/To`、`lastVisitTimeFrom/To`（时间边界）、`accountIdExact`、`accountIdLike`、`roleTypes`、`includeDefaultStudentRole`、`terminalTypes` —— 由 `prepareAccountListQuery` 预处理填充。

### 2.3 关键口径

- **「最新添加」的角色**：`HUB_TF_ACCOUNT_ORG_NODE_ROLE` 按 `CREATED_TIME DESC, ID DESC` 取第一条（SQL 用 `ROW_NUMBER() OVER (PARTITION BY ACCOUNT_ID ...)` rn=1）。该行同时给出 `ROLE_TYPE`（角色）与 `NODE_ID`（所属院系）。
- **学生默认兜底**：账号**无任何角色记录**时展示为学生（roleType=4）。筛选 `roleType=4` 时按 `NOT EXISTS(角色行) OR 最新角色=4` 匹配，与展示口径一致；`roleTypeList` 含 4 时同理。
- **真实登录**：`LOGIN_STATUS=1` 且 `LOGIN_TYPE NOT IN (9,10,11)`（9-退出、10-续期、11-刷新票据均不算登录）。`loggedIn`、`lastVisitTime`、`terminalType` 均按此口径。
- **姓名/手机号**：库中为 SM4 密文，入参等值匹配（密文确定性加密），**不支持模糊**；出参解密为明文返回。
- **userName/userNames 与 employeeNo/employeeNos**：单值前后模糊（`LIKE %..%`，输入 `%`/`_` 会被当通配符）；批量**精确 IN**（整值匹配，避免 `user1` 误命中 `user11`）。同名单值与批量同传时取 **OR 并集**（组内 OR、组间 AND）。

---

## 3. 出参

### 3.1 外层包装

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "records": [ /* AccountAdminListVO[] */ ],
    "total": 1234,
    "size": 10,
    "current": 1,
    "pages": 124
  }
}
```

`data` 为 MyBatis-Plus `IPage`：`records` 当前页行、`total` 总条数、`size` 页大小、`current` 当前页、`pages` 总页数。分页由 MyBatis-Plus 分页插件自动 count + limit（SQL 本身只查 ID）。

### 3.2 `AccountAdminListVO` 行字段

| 字段 | 类型 | 说明 |
|---|---|---|
| accountId | Long | 账号 ID |
| userName | String | 登录账号（null 兜底空串） |
| accountType / accountTypeName | Integer / String | 账号类型 1-B端、2-C端；名称取数据字典 ACCOUNT_TYPE，查不到兜底返回字典值本身 |
| realName | String | 姓名（SM4 解密明文，取账号表） |
| mobile | String | 手机号（**明文返回**） |
| employeeNo | String | 学号/工号 |
| roleType / roleName | Integer / String | 最新添加角色；无角色记录兜底学生(4)；roleName 取 `RoleTypeEnum` 描述（null 兜底空串） |
| orgId / orgName | Long / String | 所属机构（账号 ORG_ID → 机构表；orgName null 兜底空串） |
| nodeId / nodeName | Long / String | 所属院系（最新角色行的 NODE_ID → 节点表；nodeName null 兜底空串） |
| collegeName | String | 所属院校（机构 COLLEGE_ID → 院校表，兼容保留） |
| source / sourceName | Integer / String | 来源 1-院校导入、2-个人注册、3-管理员创建、4-SSO同步账号；名称取 `AccountSourceEnum` |
| createdTime | String | 添加时间 `yyyy-MM-dd HH:mm:ss`（账号创建时间） |
| isActivated / activatedTime | Boolean / String | 是否激活 / 激活时间（`yyyy-MM-dd HH:mm:ss`） |
| lastVisitTime | String | 最近访问时间（最近一次真实登录时间） |
| terminalType / terminalTypeName | String / String | 访问终端字典值 / 名称（字典 TERMINAL_TYPE） |
| status | Integer | 账号状态：1-启用、2-禁用（冻结）、3-注销 |

> 无登录记录的账号：`lastVisitTime`、`terminalType`、`terminalTypeName` 为 null；`userName`、`orgName`、`nodeName`、`roleName` 保证为空串而非 null。

---

## 4. 处理逻辑（Controller → Manager → SQL）

```
AdminUserController#accountList
  └─ AdminUserQueryManager#pageAccountList
       1. 分页兜底：pageNum 默认 1、pageSize 默认 10
       2. prepareAccountListQuery 预处理
       3. UserQueryMapper#pageAccountList  —— 分页主查询（只 SELECT a.ID，ORDER BY a.CREATED_TIME DESC, a.ID DESC）
       4. 空结果直接返回；否则按当页 accountIds 批量回填
       5. 组装 AccountAdminListVO 返回 IPage
```

**预处理（prepareAccountListQuery）**：
1. 各明文字段 trim（userName / employeeNo / orgName / nodeName / collegeName / terminalType）。
2. `realName`、`mobile` → SM4 加密写入 `realNameCipher`、`mobileCipher`（等值匹配用）。
3. 日期 → 时间边界：`[start 当天 00:00:00, end 次日 00:00:00)`，注册与最近访问两组。
4. `accountId`：纯数字 → `accountIdExact` 精确；否则 `accountIdLike` 模糊。
5. `userNames` / `employeeNos`：trim → 去空 → 去重；空列表置 null（不拼条件）；超 1000 条报 400「<字段名> 数量超上限：1000」（不静默截断）。
6. `roleType` 经 `RoleTypeEnum` 校验（非法 400）→ `roleTypes`，含学生(4) 时置 `includeDefaultStudentRole`；`roleTypeList` 逐项校验（非法 400）。
7. `terminalType` 归一为 `terminalTypes` 列表。

**分页主查询（pageAccountList SQL）**：
```sql
SELECT a.ID FROM HUB_USR_TF_ACCOUNT a
LEFT JOIN HUB_USR_TD_ORGANIZATION o ON o.ID = a.ORG_ID AND o.DELETED = 0
LEFT JOIN HUB_USR_TD_COLLEGE c     ON c.ID = o.COLLEGE_ID AND c.DELETED = 0
WHERE a.DELETED = 0
  [AND a.STATUS != 3]                -- includeCancelled != true 时
  <accountListFilter>                -- 全部筛选条件（含 EXISTS 子查询）
ORDER BY a.CREATED_TIME DESC, a.ID DESC
```
只取 ID；姓名/手机号/学号等展示字段在 Java 层用实体回填（实体经 `Sm4StringTypeHandler` 透明解密）。

**批量回填（当页 accountIds）**：
1. `accountService.listByIds` → 账号实体（userName / realName / mobile / employeeNo / accountType / source / createdTime / isActivated / activatedTime / status / orgId）。
2. `loadOrgs`：ORG_ID → `HUB_USR_TD_ORGANIZATION`；`loadCollegeNames`：机构 COLLEGE_ID → `HUB_USR_TD_COLLEGE`。
3. `latestRoleRowMap`：一次查出该批账号全部角色行，内存按 `CREATED_TIME、ID` 升序排序后取每组最后一条 = 最新添加（空值排最前，规避 Oracle DESC 下 NULL 优先）。该行带出 `ROLE_TYPE` 与 `NODE_ID`；`loadNodeNames` 补节点名称。
4. `listLastLogins`：每账号最近一次真实登录（`ROW_NUMBER() PARTITION BY ACCOUNT_ID ORDER BY LOGIN_TIME DESC, ID DESC` rn=1）→ 最近访问时间 + 终端。
5. 字典映射：`accountTypeName`（ACCOUNT_TYPE）、`terminalTypeName`（TERMINAL_TYPE）走 `DictHolder`；`sourceName` 走 `AccountSourceEnum`；`roleName` 走 `RoleTypeEnum`。
6. 兜底：无角色记录 → roleType=4/学生；userName / orgName / nodeName / roleName 为 null 置空串。

---

## 5. 涉及的表

| 表 | 角色 | 关键字段 / 过滤条件 |
|---|---|---|
| `HUB_USR_TF_ACCOUNT` | **主表**（账号，实体 HubUsrTfAccount） | `DELETED=0`；`STATUS`（默认 `!=3` 排除注销）、`ID`、`USER_ID`、`USER_NAME`(LIKE)、`REAL_NAME`(SM4 等值)、`MOBILE`(SM4 等值)、`EMPLOYEE_NO`(LIKE)、`ORG_ID`、`SOURCE`、`ACCOUNT_TYPE`、`IS_ACTIVATED`、`CREATED_TIME`(排序/区间)、`ACTIVATED_TIME` |
| `HUB_USR_TD_ORGANIZATION` | 机构（LEFT JOIN，`o.ID=a.ORG_ID AND o.DELETED=0`） | `ORG_NAME`(LIKE)、`COLLEGE_ID`(过滤)；回填 orgId/orgName |
| `HUB_USR_TD_COLLEGE` | 院校（LEFT JOIN，`c.ID=o.COLLEGE_ID AND c.DELETED=0`） | `COLLEGE_NAME`(LIKE)；回填 collegeName |
| `HUB_TF_ACCOUNT_ORG_NODE_ROLE` | 账号-机构节点-角色关联（**无 DELETED 列**，不过滤逻辑删除） | `ACCOUNT_ID`、`NODE_ID`（=院系）、`ROLE_TYPE`、`CREATED_TIME`/`ID`（定「最新添加」）；筛选用 EXISTS + ROW_NUMBER，展示用全量捞取内存取最新 |
| `HUB_USR_TD_ORGANIZATION_NODE` | 组织节点/院系（`n.DELETED=0`） | `NODE_NAME`(LIKE)；回填 nodeName |
| `HUB_USR_TF_LOGIN_LOG` | 登录日志 | `LOGIN_STATUS=1`、`LOGIN_TYPE NOT IN (9,10,11)`（真实登录）；`LOGIN_TIME`/`ID`（最近一次登录：终端、最近访问时间）、`TERMINAL_TYPE`（终端筛选/回填）、`ACCOUNT_ID` |

**字典 / 枚举**（非业务表，用于名称映射与值域校验）：

| 来源 | 值域 |
|---|---|
| 数据字典 `ACCOUNT_TYPE`（DictHolder） | 1-B端账号、2-C端账号 |
| 数据字典 `TERMINAL_TYPE`（DictHolder） | pc_web / android / ios / pc_client / h5 / wechat_mp / wechat_miniapp / server |
| `RoleTypeEnum`（Java 枚举） | 1-机构管理员、2-学院管理员、3-教师、4-学生、5-经销商、6-运营人员 |
| `AccountSourceEnum`（Java 枚举） | 1-院校导入、2-个人注册、3-管理员创建、4-SSO同步账号 |
| `AccountStatusEnum`（Java 枚举） | 1-启用、2-禁用（冻结）、3-注销 |

---

## 6. 请求 / 响应示例

**请求**（查某机构下已激活、学生角色、按创建时间倒序）：

```json
POST /admin/user/account-list
{
  "orgId": 1001,
  "roleType": 4,
  "isActivated": true,
  "pageNum": 1,
  "pageSize": 20
}
```

批量账号/学号工号精确查询（`userNames` / `employeeNos`，各 ≤1000 个）：

```json
POST /admin/user/account-list
{
  "userNames": ["s20240001", "s20240002", "t10086"],
  "employeeNos": ["20240001", "20240002"],
  "pageNum": 1,
  "pageSize": 20
}
```

**响应**：

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "records": [
      {
        "accountId": 20001,
        "userName": "s20240001",
        "accountType": 1,
        "accountTypeName": "B端账号",
        "realName": "张三",
        "mobile": "13800000000",
        "employeeNo": "20240001",
        "roleType": 4,
        "roleName": "学生",
        "orgId": 1001,
        "orgName": "某某大学",
        "nodeId": 3001,
        "nodeName": "计算机学院",
        "collegeName": "某某大学",
        "source": 1,
        "sourceName": "院校导入",
        "createdTime": "2026-09-01 10:20:30",
        "isActivated": true,
        "activatedTime": "2026-09-02 08:00:00",
        "lastVisitTime": "2026-12-14 21:15:02",
        "terminalType": "pc_web",
        "terminalTypeName": "PC网页",
        "status": 1
      }
    ],
    "total": 1,
    "size": 20,
    "current": 1,
    "pages": 1
  }
}
```

---

## 7. 边界与注意点

1. **注销账号**默认查不出；`includeCancelled=true` 才包含，此时 `status=3` 可只查注销。
2. **单值 + 列表条件叠加**：ID 类（accountId/accountIds、userId/userIds、orgId/orgIds 等）为 **AND 交集**——如同时传 `accountIds=[1,2]` 与 `accountId="3"`，结果为空（两个条件都要满足）；字符串批量组（userName/userNames、employeeNo/employeeNos）为 **OR 并集**，同传时命中任一即返回。
3. **姓名/手机号只能等值**（SM4 密文匹配），传部分姓名/号段查不到。
4. **角色口径**：`roleType` 过滤的是「最新添加」角色，不是历史任一角色；无角色记录账号展示为学生，且 `roleType=4` 筛选包含它们。
5. **`roleType` / `roleTypeList` 非法值**（不在 1-6）直接 400：`角色类型 roleType 非法：x`。
6. **手机号明文返回**（管理后台场景），调用方注意脱敏展示。
7. **分页无 pageSize 上限截断**，前端需自行限制；大页码下 `TO_CHAR(a.ID) LIKE`、`ROW_NUMBER` 子查询会放大扫描量。
8. 本接口**无业务权限点**（`@AdminModule`）拦截，仅受后台登录态保护；写操作类接口才有 `biz_user_list:*` 权限点。
9. 统计接口 `POST /admin/account/statistics` 与本接口共用 `accountListFilter`，筛选口径完全一致，可对照使用。
