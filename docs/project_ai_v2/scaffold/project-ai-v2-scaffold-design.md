# project-ai-v2 脚手架改造设计（定稿）

> 文档用途：本次改造的**设计定稿**——决策已全部拍板，本文给出可直接实施的完整设计。决策过程与备选对比见 `project-ai-v2-scaffold-analysis.md`（§6 决策登记表）。
> 状态：**设计定稿**（决策登记表已全绿，定案日期 2026-12-07）
> 一句话：空仓 `project_ai_v2` 建成单仓 monorepo 脚手架——1 个统一认证中心（Spring Authorization Server，OAuth2.1/OIDC）+ 2 套业务系统（Spring Boot 资源服务器 + Vue3 SPA），MySQL 8 + MyBatis-Plus，SSO 全链路可跑。

---

## 1. 需求与响应

| # | 需求 | 设计响应（指向本文章节） |
|---|---|---|
| R1 | 空项目搭建脚手架工程（可运行骨架，不含业务） | → §2、§4、§9 |
| R2 | 前后端分离 | → §3.1、§4.4、§5 |
| R3 | 多个前后端系统 + 统一认证中心 | → §3.2、§4.1~4.3、§5 |

### 目标 / 非目标

**目标**（沿用分析稿 §1.2，按定案微调）
1. 1 个统一认证中心 + 2 套业务系统（各含前后端），SSO 端到端可跑通。
2. 前端：pnpm workspace monorepo，Vue3 + Vite + TS，共享包 `@projectai/*`。
3. 后端：Java 21 + Spring Boot 3，根 POM 统一版本矩阵，统一响应体/异常/鉴权骨架。
4. 标准化新系统接入路径（接入指南成篇）。
5. MySQL 8 + MyBatis-Plus 为默认数据栈；提供 docker-compose 与初始化 SQL。

**非目标（本期不做）**
- 不做业务功能，仅保留 `demo_item` 表 + 示例接口作为 MyBatis-Plus 接入示范桩。
- 不引入 K8s / 注册中心 / 分布式事务；CI/CD 仅预留说明。
- 不做移动端；不持久化 RSA 密钥对（见 §8 遗留）。

---

## 2. 与前版差异一览

| 维度 | 前版（现状） | 本改造 |
|---|---|---|
| 源码 | 零源码（仅 `.git`、`.idea`） | 3 个后端 + 2 个前端 + 3 个共享包 + 部署/脚本 |
| 认证 | 无 | 统一认证中心（OIDC 授权码 + PKCE），2 个 SPA 客户端 |
| 数据 | 无 | MySQL 8 三库：`auth_db` / `sys_a` / `sys_b`（含初始化 SQL） |
| 文档 | 无 | 根 README、各系统 README、接入指南 |
| 过程资产 | 无 | 资产仓 `docs/project_ai_v2/scaffold/` 分析稿 + 本定稿 |

---

## 3. 总体设计

### 3.1 目录与拓扑

```mermaid
graph TB
  subgraph FE["frontends/ (pnpm workspace)"]
    AWEB["system-a-web :5173"]
    BWEB["system-b-web :5174"]
  end
  subgraph PKG["packages/ (@projectai/*)"]
    AUTH["auth: OIDC 客户端封装"]
    API["api-client: axios + Bearer 注入"]
    UI["ui: 共享布局/组件"]
  end
  subgraph BE["backends/ (Maven 聚合)"]
    AUTHC["auth-center :9000 (Spring Authorization Server)"]
    SA["system-a service :9101 (资源服务器)"]
    SB["system-b service :9102 (资源服务器)"]
  end
  DB[("MySQL 8 :3306<br/>auth_db / sys_a / sys_b")]
  AWEB --> AUTH & API & UI
  BWEB --> AUTH & API & UI
  AUTH -->|"授权码+PKCE / token / JWKS"| AUTHC
  SA -->|"验签 JWKS"| AUTHC
  SB -->|"验签 JWKS"| AUTHC
  AUTHC --> DB
  SA --> DB
  SB --> DB
```

**目录骨架**（全部新建）：

```
project_ai_v2/
├── README.md                     # 根 README：架构/端口/快速启动（对外主文档）
├── docs/integration-guide.md     # 新系统接入指南（对外交付）
├── pom.xml                       # Maven 聚合根（spring-boot-starter-parent）
├── package.json / pnpm-workspace.yaml / .gitignore
├── deploy/
│   ├── docker-compose.yml        # mysql:8 + 三库初始化挂载
│   └── sql/                      # 01-auth_db.sql / 02-sys_a.sql / 03-sys_b.sql
├── scripts/start-all.ps1         # 一键启动（检测 MySQL → 后端 → 前端）
├── scripts/smoke-sso.ps1         # SSO 冒烟（discovery/JWKS/401/登录页可达）
├── backends/
│   ├── auth-center/              # 认证中心（含内嵌登录页静态资源）
│   ├── system-a/                 # 业务系统 A 后端
│   └── system-b/                 # 业务系统 B 后端
├── frontends/
│   ├── system-a-web/             # 业务系统 A 前端 (Vue3 SPA)
│   └── system-b-web/             # 业务系统 B 前端 (Vue3 SPA)
└── packages/
    ├── auth/                     # @projectai/auth（oidc-client-ts 封装）
    ├── api-client/               # @projectai/api-client（axios + token 注入）
    └── ui/                       # @projectai/ui（共享布局/组件）
```

### 3.2 端口与命名约定

| 组件 | 坐标 | 说明 |
|---|---|---|
| auth-center | `http://localhost:9000` | OIDC issuer；登录页内嵌静态资源 |
| system-a service | `http://localhost:9101` | REST API |
| system-b service | `http://localhost:9102` | REST API |
| system-a-web | `http://localhost:5173` | 回调 `/callback` |
| system-b-web | `http://localhost:5174` | 回调 `/callback` |
| MySQL | `localhost:3306` | 库：`auth_db`、`sys_a`、`sys_b` |
| Maven 坐标 | groupId `com.projectai`，version `0.1.0-SNAPSHOT` | 包根：`com.projectai.authcenter/systema/systemb` |
| npm 包名 | `@projectai/auth`、`@projectai/api-client`、`@projectai/ui`、`@projectai/system-a-web`、`@projectai/system-b-web` | pnpm workspace `packages/*`、`frontends/*` |

### 3.3 核心不变量（红线）

> S4 逐条转 grep 验查；违例当场修代码，不改设计迁就代码。

1. **业务后端必须只靠 OIDC issuer + JWKS 验签**；业务侧**永不**出现登录接口、自签发令牌（`Jwts.builder`/本地 `/login`）代码。
2. **前端业务代码必须**经 `@projectai/auth` 与 `@projectai/api-client` 取/带令牌；**永不**手拼 `Authorization` 头（该字符串仅允许出现在 `packages/api-client`）。
3. **系统间必须**只走 Bearer 令牌化 HTTP 调用；**永不**共享 Cookie 会话或本地会话对象。
4. 数据库口令等凭据**必须**经环境变量/`application-local.yml` 注入；仓库内**仅允许** dev 示例默认值且标注 `仅供本地开发`。
5. `auth-center` 与业务系统的 JWT 验签**必须**只信同一 issuer（`http://localhost:9000`）；业务系统**永不**信任其他 issuer 的令牌。

---

## 4. 详细设计

### 4.1 auth-center（统一认证中心）

- 技术：Spring Boot 3 + `spring-security-oauth2-authorization-server` + Spring Security JDBC 用户体系。
- 端点：`/.well-known/openid-configuration`、`/oauth2/authorize`、`/oauth2/token`、`/jwks`、`/userinfo`、表单登录 `POST /login`（内嵌静态登录页，SSR 表单，不走 SPA——授权端点重定向链路最短、无回调套娃）。
- 客户端注册：`JdbcRegisteredClientRepository` + 启动时 `CommandLineRunner` **幂等注册**（库里没有才写入；避免手写 JSON 种子脆弱性）：

| client_id | 类型 | PKCE | redirect | scopes |
|---|---|---|---|---|
| `system-a-web` | public | 必须（S256） | `http://localhost:5173/callback` | `openid profile sys_a` |
| `system-b-web` | public | 必须（S256） | `http://localhost:5174/callback` | `openid profile sys_b` |

- 用户：`users`/`authorities` 表（MySQL 兼容 DDL 由 `spring.sql.init` 幂等创建），种子账号 `admin/admin123`（标注仅供本地开发）。
- 密钥：启动时生成 RSA 2048 临时 JWK（内存）。**生产须持久化 JWK**（§8 遗留），dev 下资源服务器实时拉 JWKS，重启后仍可验签。
- 会话：授权码流程服务端会话（HttpSession）；登出 `POST /logout` 清会话并回跳。

### 4.2 system-a / system-b service（资源服务器）

- 技术：Spring Boot 3 + `spring-boot-starter-oauth2-resource-server` + MyBatis-Plus + mysql-connector-j。
- 鉴权：`spring.security.oauth2.resourceserver.jwt.issuer-uri=http://localhost:9000`（自动拉 JWKS）。
- 授权规则：`/actuator/health` 匿名；`/api/**` 需认证且 **scope 限定**——system-a 要求 `sys_a`，system-b 要求 `sys_b`（`SecurityFilterChain` + `@PreAuthorize("hasAuthority('SCOPE_sys_a')")` 双层）。
- 统一响应体：`{code:0,message:"ok",data:...}`；异常经 `@RestControllerAdvice` 归一，401/403 由 Security 处理返回 JSON。
- 数据：`sys_a.demo_item` / `sys_b.demo_item`（`id, name, created_at`），`DemoItemMapper`（MyBatis-Plus `BaseMapper`）+ `DemoService` + `GET /api/demo/items`；`GET /api/me` 返回当前用户名与 scope。
- CORS：放行 `http://localhost:5173/5174`（开发直连兜底；主路径走 Vite 代理）。
- 配置：`application.yml` 默认 MySQL；`application-dev.yml`（H2 兜底 profile，仅供无 MySQL 环境冒烟，标注**非生产**）。

### 4.3 登录与令牌时序（SSO 主链路）

```mermaid
sequenceDiagram
  participant W as system-a-web(:5173)
  participant A as auth-center(:9000)
  participant S as system-a service(:9101)
  W->>W: 访问受保护页，本地无令牌
  W->>A: 302 /oauth2/authorize?client_id=system-a-web&code_challenge(PKCE)
  A->>A: 未登录 → 渲染登录页
  W->>A: POST /login(admin/…)
  A-->>W: 302 回跳 /callback?code=…
  W->>A: POST /oauth2/token(code+code_verifier)
  A-->>W: access_token(JWT RS256) + id_token
  W->>S: GET /api/demo/items  Authorization: Bearer …
  S->>A: GET /jwks（缓存）
  S-->>W: 200 {code:0,data:[…]}
```

### 4.4 前端（system-a-web / system-b-web + 共享包）

- 技术：Vue 3 + Vite + TS + vue-router + Element Plus + axios + oidc-client-ts。
- `@projectai/auth`：封装 `UserManager`（PKCE、`silent` 关闭），导出 `login/logout/getAccessToken/handleCallback`；令牌存 **memory + sessionStorage**（不落 localStorage）；401 统一触发重登。
- `@projectai/api-client`：axios 实例 + 请求拦截器注入 `Authorization: Bearer`（红线 2 唯一允许出现点）+ 响应拦截归一 `{code,message,data}` + 401 处理。
- `@projectai/ui`：`AppLayout`（顶栏：系统名/当前用户/登出）+ `PageHeader` 等最小组件。
- 应用结构：`src/{main.ts, router.ts, views/, stores?}`；路由：`/`（示例页，需登录）、`/callback`（OIDC 回调）、`/login`（触发授权跳转）。
- Vite 代理：`/api → http://localhost:9101/9102`（`server.port` 5173/5174）。

### 4.5 根工程与构建

- 根 `pom.xml`：`packaging=pom`，parent=`spring-boot-starter-parent`，`<modules>` 指向 `backends/*`，`<dependencyManagement>` 收敛 MyBatis-Plus、authorization-server 版本；统一编译命令 `mvn -q -DskipTests compile`。
- 根 `package.json` + `pnpm-workspace.yaml`：`packages/*`、`frontends/*`；脚本 `dev`、`build`、`typecheck`；共享包互相用 `workspace:*` 引用。
- `.gitignore`：`node_modules/`、`target/`、`dist/`、`.idea/`（不入库）、`*.local.yml`。
- 版本矩阵（定稿锁定，实施时按此取值，解析失败只允许小版本浮动）：

| 层 | 版本 |
|---|---|
| Java / Maven | 21 / 3.8.8 |
| Spring Boot | 3.3.x（spring-boot-starter-parent） |
| spring-security-oauth2-authorization-server | 1.3.x（与 Boot 3.3 的 Security 6.3 对齐） |
| mybatis-plus-spring-boot3-starter | 3.5.9 |
| mysql-connector-j / h2 | Boot BOM 管理 |
| Node / pnpm | ≥20 / ≥9（本机 22.22.1 / 12.4.2） |
| Vue / Vite / TS | 3.5.x / 5.4.x / 5.x |
| oidc-client-ts / axios / element-plus / vue-router | 3.x / 1.x / 2.x / 4.x |

---

## 5. 接口设计（摘要）

| # | 接口 | 鉴权 | 变化 |
|---|---|---|---|
| 1 | auth-center `/.well-known/openid-configuration`、`/jwks`、`/oauth2/*`、`/userinfo` | 匿名（标准端点） | 新增 |
| 2 | auth-center `GET /login`（页面）、`POST /login`、`POST /logout` | 会话 | 新增 |
| 3 | `GET /api/me`（两业务系统） | Bearer + scope | 新增 |
| 4 | `GET /api/demo/items` | Bearer + scope（`sys_a`/`sys_b`） | 新增 |
| 5 | `GET /actuator/health` | 匿名 | 新增 |

**统一响应体**：`{"code":0,"message":"ok","data":…}`；错误时 `code≠0`。
**错误码**：脚手架期仅约定 `0` 成功；HTTP `401/403/500` 由框架层返回，业务码段 `1xxxxx` 留给后续业务（接入指南注明）。

---

## 6. 数据模型

| 库 | 表 | 关键列 | 说明 |
|---|---|---|---|
| `auth_db` | `users` | `username` PK, `password`, `enabled` | 登录账号（BCrypt） |
| `auth_db` | `authorities` | PK(`username`,`authority`) | 角色 `ROLE_USER`/`ROLE_ADMIN` |
| `auth_db` | `oauth2_registered_client` 等 SAS 三表 | 按 SAS 官方 DDL | 由 `JdbcRegisteredClientRepository` + 幂等 Runner 写入 |
| `sys_a` | `demo_item` | `id` AI PK, `name`(100), `created_at` | MyBatis-Plus 示范桩，种子 2 行 |
| `sys_b` | `demo_item` | 同上 | 同上 |

- DDL 全部 `CREATE TABLE IF NOT EXISTS`，幂等可重跑；初始化脚本挂载到 docker-entrypoint-initdb.d。
- 规模预期：脚手架级（行数个位数）；索引仅主键 + `authorities` 复合键。

---

## 7. 安全设计

| 红线/风险 | 设计响应 |
|---|---|
| 授权码拦截 | public 客户端强制 PKCE（S256），`requireProofKey=true` |
| 令牌混用 | scope 按系统隔离（`sys_a`/`sys_b`），资源服务器双重限定（链路 + 方法级） |
| XSS 偷令牌 | 令牌存 memory + sessionStorage；模板无 `v-html` 用户输入 |
| 凭据入库 | 口令走环境变量；种子密码仅 dev 且文档标注；BCrypt 存储 |
| CORS 宽开 | 仅放行两个前端 origin（`5173/5174`） |
| 重启验签失效 | 资产服务器 issuer-uri 实时拉 JWKS（缓存），临时 JWK 不影响 dev 联调 |

---

## 8. 兼容性与迁移

| 对象 | 影响 | 处理 |
|---|---|---|
| 存量数据 | 无（空仓） | — |
| 旧版本调用方 | 无 | — |
| 发布顺序 | — | auth-center → 两个 service → 两个 web（`scripts/start-all.ps1` 已按此序） |
| 回滚 | — | 单提交粒度 `git revert`；无状态服务可直接停启 |
| 遗留（显式不做） | ① RSA JWK 未持久化（生产必须持久化）② MySQL docker 路径本机无 Docker 未实测 ③ 刷新令牌/登出联动（front-channel logout）未启用 | 写入 README「生产化清单」 |

---

## 9. 实施拆分

| 阶段 | 内容 | 依赖 | 可并行 |
|---|---|---|---|
| P1 | 根骨架：`.gitignore`、根 `pom.xml`、`package.json`、`pnpm-workspace.yaml`、`deploy/`（compose+SQL）、`scripts/`、根 README 初稿 | 无 | ❌（P2~P4 的前置） |
| P2 | `backends/auth-center` 全量（含登录页静态资源、JDBC 用户、幂等客户端注册） | P1 | ✅ 与 P3、P4 |
| P3 | `backends/system-a` + `backends/system-b`（资源服务器 + MyBatis-Plus + demo 桩） | P1 | ✅ 与 P2、P4 |
| P4 | `packages/{auth,api-client,ui}` + `frontends/{system-a-web,system-b-web}` | P1 | ✅ 与 P2、P3 |
| P5 | 统一构建（`mvn compile` + `pnpm -r build`）、红线 grep 验查、SSO 冒烟（dev-H2 profile） | P2、P3、P4 | ❌ |
| P6 | 文档定稿（根 README、各系统 README、接入指南）+ 口径 grep review | P5 | ❌ |

**实施规则**：并行子代理文件集互斥、不跑构建；主会话统一编译 + `git diff` review；共享文件（根 pom/README/脚本）由主会话先改。

---

## 10. 文档修订清单

| 类别 | 文档 | 修订内容 | 完成 |
|---|---|---|---|
| 对外交付 | 代码仓 `README.md` | 架构图、端口表、快速启动（MySQL/docker-compose/dev-H2 两路径）、目录说明、生产化清单 | ☐ |
| 对外交付 | 代码仓 `docs/integration-guide.md` | 新系统接入五步法：建库 → 后端模板 → 前端模板 → 注册客户端 → 验收清单 | ☐ |
| 对外交付 | `backends/*/README.md`、`frontends/README.md` | 各系统启动/配置/端口一句话版 | ☐ |
| 内部 | 资产仓分析稿/定稿 | 状态与路标回写、完成项打勾 | ☐ |
| 内部 | OpenSpec change 四件套 | proposal/specs/design/tasks 派生并 validate 通过 | ☐ |

---

## 11. 测试要点（红线对应优先）

1. `mvn -q -DskipTests compile` exit 0；`pnpm -r build` exit 0。
2. 红线 1~5 的 grep 验查全过（见 §3.3）。
3. dev-H2 profile 下 `smoke-sso.ps1`：discovery 200、JWKS 200、`/api/demo/items` 无令牌 401、登录页 200。
4. 有 MySQL 时：docker-compose 起库 → `start-all.ps1` → 浏览器完成 system-a-web 登录 → 看到 demo 列表 → system-b-web 免登（SSO）——**本机无 Docker，列为遗留验证项**。

---

## 附：决策记录

| # | 决策 | 结论 | 定案日期 |
|---|---|---|---|
| 1 | 后端技术栈 | Java 21 + Spring Boot 3 | 2026-12-07 |
| 2 | 前端技术栈 | Vue3 + Vite + TS | 2026-12-07 |
| 3 | 统一认证方案 | Spring Authorization Server（OAuth2.1/OIDC，授权码+PKCE） | 2026-12-07 |
| 4 | 仓库组织形态 | 单仓 monorepo（backends/ + frontends/ + packages/） | 2026-12-07 |
| 5 | 预置系统规模 | 认证中心 + 2 套业务系统 | 2026-12-07 |
| 6 | 数据库与 ORM | MySQL 8 + MyBatis-Plus（dev-H2 仅兜底冒烟） | 2026-12-07 |
| 7 | （工程惯例定案）组件库/路由/令牌存储 | Element Plus、vue-router4、memory+sessionStorage | 2026-12-07 |
| 8 | （工程惯例定案）认证中心登录页形态 | 内嵌静态表单页，不建独立 SPA | 2026-12-07 |
