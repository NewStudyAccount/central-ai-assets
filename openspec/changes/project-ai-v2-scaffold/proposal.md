# Proposal：project-ai-v2 空项目脚手架（前后端分离 + 多系统 + 统一认证中心）

## Why

`project_ai_v2` 是零源码空仓库，需要一次性建立可运行的多系统工程基线：前后端分离、多套业务系统并存、共享统一认证中心实现 SSO，避免各系统各自造登录轮子、后续逐个返工。

## What Changes

- 新建单仓 monorepo 脚手架：`backends/`（3 个 Spring Boot 服务）+ `frontends/`（2 个 Vue3 SPA）+ `packages/`（3 个共享包）+ `deploy/`、`scripts/`、根 README 与接入指南。
- 新建统一认证中心 `auth-center`：Spring Authorization Server（OAuth2.1/OIDC，授权码 + PKCE），内嵌登录页，JDBC 用户与客户端存储，MySQL 8 数据栈。
- 新建业务系统 `system-a`、`system-b` 后端：资源服务器验签（JWKS）+ 按系统隔离的 scope（`sys_a`/`sys_b`）+ MyBatis-Plus demo 桩接口。
- 新建 `system-a-web`、`system-b-web` 前端：共享 `@projectai/auth`（oidc-client-ts）、`@projectai/api-client`（Bearer 注入）、`@projectai/ui`，完成 SSO 回调链路。
- 新建部署与验证资产：`deploy/docker-compose.yml` + 三库初始化 SQL、`scripts/start-all.ps1`、`scripts/smoke-sso.ps1`。
- 不做业务功能实现、不做 CI/CD 落地、不持久化 RSA 密钥（列为生产化遗留）。

## Capabilities

### New Capabilities

- `project-ai-v2-auth-center`: 统一认证中心行为——OIDC 发现端点、表单登录/登出、授权码 + PKCE 令牌签发、JWKS 公开、客户端与用户存储。
- `project-ai-v2-resource-access`: 业务后端资源访问行为——JWT 验签只信统一 issuer、按系统 scope 隔离授权、统一响应体、匿名健康检查、MyBatis-Plus demo 数据读取。
- `project-ai-v2-spa-sso`: 前端 SSO 行为——未登录跳授权、回调换取令牌、Bearer 自动注入、401 重登、登出清态。
- `project-ai-v2-scaffold-ops`: 脚手架运行行为——目录与命名约定、依赖就绪检测、一键按序启动、SQL 幂等初始化、SSO 冒烟验收、新系统接入路径。

### Modified Capabilities

（无——本仓库尚无既有 specs 基线）

## Impact

- 新增代码：`backends/{auth-center,system-a,system-b}`、`frontends/{system-a-web,system-b-web}`、`packages/{auth,api-client,ui}`、根构建文件（`pom.xml`、`package.json`、`pnpm-workspace.yaml`）。
- 新增接口：OIDC 标准端点（`/.well-known/openid-configuration`、`/oauth2/*`、`/jwks`、`/userinfo`）、`GET /login` 页面、`POST /logout`、各业务系统 `GET /api/me`、`GET /api/demo/items`、`GET /actuator/health`。
- 依赖：Spring Boot 3.3.x、spring-security-oauth2-authorization-server 1.3.x、MyBatis-Plus 3.5.9、MySQL 8、Vue3/Vite/TS、oidc-client-ts、Element Plus。
- 文档：代码仓根 `README.md`、`docs/integration-guide.md`、各系统 README；过程文档见资产仓 `docs/project_ai_v2/scaffold/`。

> 完整决策与设计：[project-ai-v2-scaffold-analysis.md](../../../../docs/project_ai_v2/scaffold/project-ai-v2-scaffold-analysis.md)（分析稿/决策登记表）、[project-ai-v2-scaffold-design.md](../../../../docs/project_ai_v2/scaffold/project-ai-v2-scaffold-design.md)（设计定稿，实施期唯一事实源）。
