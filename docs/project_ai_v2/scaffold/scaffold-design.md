# 脚手架改造设计（定稿）：多系统前后端分离 + 统一认证中心（微服务架构）

> 文档用途：本次改造的**设计定稿**——决策已全部拍板（登记表 15/15 全绿；D16 消息中间件为 2026-12-07 组件补全时增补、分析稿 §6 登记表待同步），本文给出可直接实施的完整设计。决策过程与备选对比见 `scaffold-analysis.md`（§6 决策登记表）。
> 状态：**设计定稿**（决策登记表 15/15 全绿，定案日期 2026-12-07；2026-12-07 按 D9–D15 增补回写；2026-12-07 补齐 §3.2 微服务治理组件行与 Nacos 3.x 端口口径；2026-12-07 补齐 §3.2 令牌/数据/消息队列组件行并增补 D16；2026-12-07 增补 §4.7 后端架构设计；2026-12-07 §4.6 升级为整体工程文件结构设计；2026-12-07 系统自治重构：取消 shared/，各后端系统内置 api/common/framework/gateway/service 模块（按需裁剪），服务名收敛为系统名；2026-12-07 架构再修订：auth-center 降为单模块（统一认证保留）、**取消统一网关**（Nginx 直连，D5/D12 修订）；2026-12-07 模块职责定稿：service=具体业务模块、新增 server=启动模块（部署单元））
> 一句话：单仓 monorepo 微服务脚手架——**Spring Boot 3.5.x + Spring Security 6.5.x + SAS 1.5.8** 认证中心（Nacos 注册发现），Nginx 统一入口**直连各系统**（无统一网关，D5 修订），2 个 Vue3 前端 + 2 个 Spring Boot 资源后端按统一规范接入；refresh token 采用 **L1 扩展点自建**（generator 放行 + 轮换 + 8h），DPoP 与链路追踪预留演进。

---

## 1. 需求与响应

| # | 需求 | 设计响应（指向本文章节） |
|---|---|---|
| R1 | 空项目脚手架工程（可复制骨架） | → §3 总体结构与组件版本、§4.7 后端架构、§4.6 工程规范与单系统模板、§9 实施拆分 |
| R2 | 前后端分离 | → §3 拓扑、§4.5 统一规范、§5 接口设计 |
| R3 | 多个前后端系统（可扩展） | → §4.3 业务系统、§4.6 复制清单、§9 P5/P6、§7 红线（新增系统零改认证中心） |
| R4 | 统一认证中心 | → §4.1 认证中心、§4.2 入口与接入、§6 数据模型、§7 安全设计 |
| （新增口径） | 微服务架构（D12） | → §3 架构图（Nacos 注册发现）、§4.2 Nginx 直连路由、§9 P0 启动顺序 |

### 目标 / 非目标

（沿用分析稿 §1.2，按定案微调）
- 目标：认证中心 + 2 后端 + 2 前端本机可跑通；Nacos 注册发现的微服务骨架；统一 API 响应体/错误码/鉴权头；新系统"复制模板 + 注册接入"即可扩展；对外接入文档优先交付。
- 非目标：真实业务功能、K8s/集群/灰度、细粒度 RBAC、CI/CD、第三方登录、**链路追踪/指标体系（D15 预留演进）**、**DPoP（D11 预留演进）**。
- **实施前置条件**：本机安装 **MySQL 8.x、Redis 7.x、Nginx stable、Nacos、Kafka 4.x（KRaft 单机）**（D5/D6/D12/D16 引入，本机原缺失；覆盖分析稿风险 R-1 的原缓解建议）。

---

## 2. 与前版差异一览

| 维度 | 前版（现状） | 本改造 |
|---|---|---|
| 仓库 | 空仓，零代码零提交 | 单仓 monorepo：2 前端 + 2 后端 + 认证中心（单模块）+ SQL/脚本/文档；**无共享包、无统一网关**——各后端系统内置 `api/common/framework/gateway` 等模块（按需），系统自治 |
| 后端版本 | 无 | **Spring Boot 3.5.x + Spring Security 6.5.x + SAS 1.5.8**（D9 改口径定案；Boot 4.x/SS 7.x 退出） |
| 认证 | 无 | SAS 独立认证中心，OIDC 标准（授权码 + PKCE）；refresh token **L1 扩展点自建**（D10） |
| 拓扑 | 无 | 浏览器 → Nginx(:80) **直连** → auth-center(:9000) / console(:8081) / portal(:8082)（无统一网关，D5 修订） |
| 微服务治理 | 无 | **Nacos 注册发现**（D12）：三 Java 服务注册；无统一网关后路由由 Nginx 承担，注册发现定位降级为健康可见/未来服务调用备用 |
| 数据/消息 | 无 | MySQL `scaffold_auth`（用户/客户端/授权元数据）+ Redis（会话/令牌元数据/登出广播）；数据访问 MyBatis-Plus（D13）；Kafka 4.x KRaft 单机（D16，基础设施就位、业务暂不消费） |
| 规范 | 无 | 统一响应体、错误码段、Bearer 鉴权头、端口分配表、接入步骤文档 |
| 可观测性 | 无 | 本期不做（D15），三方案对比见 §12 演进路径 |

---

## 3. 总体设计

### 3.1 运行时架构（微服务形态）

```mermaid
flowchart LR
    B[浏览器] --> N[Nginx :80 统一入口]
    N -->|静态资源 /console /portal| FW[console-web / portal-web]
    N -->|/oauth2 /jwks /.well-known /login| A[auth-center :9000<br/>SAS 1.5.8 · 自带登录页]
    N -->|/api/console/**| C[console :8081]
    N -->|/api/portal/**| P[portal :8082]
    A -. 注册/心跳 .-> NC[(Nacos :8848)]
    C -. 注册/心跳 .-> NC
    P -. 注册/心跳 .-> NC
    A --> M[(MySQL 3306<br/>scaffold_auth)]
    A --> R[(Redis 6379)]
    C --> R
    P --> R
    FW -. PKCE 授权码 .-> A
    C & P -. JWKS 本地验签 .-> A
```

- **启动顺序（P0 脚本固化）**：MySQL → Redis → **Nacos** → **Kafka** → auth-center → console / portal → 前端（dev 直启或 Nginx 托管）→ Nginx。
- **Nacos 本地要点**：单机模式、无 docker 可跑（官方 zip 发行版，3.x 需 JDK 17+）；Server API `8848`，**客户端 gRPC 端口 = 8848+1000/1001（9848/9849）必须同时开放**；3.x 控制台为独立端口、默认 `8080`（统一网关取消后无端口冲突，保持默认）——Windows 防火墙放行 8848/9848/9849 是 P0 检查项（版本口径见 §3.2）。
- **Kafka 本地要点**：KRaft 单机（无 ZooKeeper，`kafka-storage.sh format` 后直启）、Broker 端口 `9092`；本期基础设施就位、无业务生产/消费（D16，组件口径见 §3.2）。
- **令牌流**：前端经授权码 + PKCE 在认证中心登录 → 取 JWT（含 audience）→ `Authorization: Bearer` → Nginx 透传 → 资源后端**缺令牌前置过滤 + 本地 JWKS 验签**。

### 3.2 组件版本表（D9/D12 定案；patch 版本实施时锁定）

| 类别 | 组件 | 版本 | 锁定方式/依据 |
|---|---|---|---|
| 语言/构建 | Java / Maven | **21 (LTS)** / 3.8.8 | 本机已装（21.0.7；满足 Boot 3.5 对 Maven ≥3.6.3） |
| | Node / pnpm | 22 LTS / 12.4.2 | 本机已装 |
| 后端 | **Spring Boot** | **3.5.x**（最新补丁；已核 3.5.14/2026-04） | Maven Central metadata；实施时定点 |
| | Spring Security | 6.5.x | 随 Boot BOM |
| | **Spring Authorization Server** | **1.5.8** | Maven Central 已核（`spring-security-oauth2-authorization-server`）；⚠️ 原仓库已归档，1.5.x 为末代线（风险见 §7） |
| | Spring Cloud | **2025.0.x** train（已核 2025.0.2/2026-05；SCA 依赖底座） | `spring-cloud-dependencies` BOM；⚠️ Spring Cloud Gateway 已随"无统一网关"定案**取消**（D5 修订，见 §4.2）；实施时核对官方 compatibility 矩阵 |
| | 数据访问 | **MyBatis-Plus 3.5.x**（D13） | 实施时锁定 |
| | 驱动 / 连接池 / Redis 客户端 | mysql-connector-j 9.x / HikariCP（Boot 默认）/ Lettuce | 随 Boot BOM |
| | 通用（JSON / 参数校验） | Jackson / `spring-boot-starter-validation` | 随 Boot BOM |
| | 测试 | JUnit 5 / spring-security-test / Mockito | 随 Boot BOM；§11-1 RT 轮换单测依赖 |
| 令牌与安全 | **令牌格式 / 签名** | **JWT，RS256（RSA ≥2048）+ JWKS** | SAS `JwtGenerator` 签发 → Nginx 透传 → 资源端缺令牌过滤 + 本地验签 + aud（红线 4）；密钥对首启生成入库（§4.1）；形态口径见下注 |
| | JWT 库 | **Nimbus JOSE+JWT**（`spring-security-oauth2-jose`） | 随 Boot BOM 零显式定版；**不得**混引第二套 JWT 库（jjwt / auth0 等），验签栈唯一 |
| | 密码哈希 | BCrypt（`spring-security-crypto`） | 随 Boot BOM；红线 6 |
| 微服务治理（D12） | **Spring Cloud Alibaba** | **2025.0.0.0**（2025.0.x 线） | SCA 官方版本说明已核：2025.0.0.0 ↔ SC 2025.0.x + Boot 3.5.x；⚠️ 2025.1.x 为 Boot 4 线，**不得**混用；BOM `spring-cloud-alibaba-dependencies` 显式 import |
| | Nacos 客户端（`spring-cloud-starter-alibaba-nacos-discovery`） | 随 SCA BOM（配套 Nacos client 3.0.3） | 三 Java 服务共用同一 starter；**不得**绕过 SCA 自引裸 `nacos-client` |
| | **Nacos Server** | **3.3.x**（主线稳定，实施时锁定 ≥3.3.1；如需严格同版可回退官方配套基线 3.0.3） | 官方 release 锁定；server 用官方 zip 单机模式；3.x 需 JDK 17+（Java 21 满足）；3.x 控制台为独立端口（默认 8080，统一网关取消后无端口冲突） |
| | Spring Cloud LoadBalancer | 4.x（随 SC 2025.0.x BOM） | `spring-cloud-starter-loadbalancer`；原 `lb://` 路由已取消，本期仅作服务间调用预留（无消费方可不引），实施时随 train 定点 |
| | Spring Boot Actuator | 随 Boot BOM | `/actuator/health` 健康检查 + 优雅停机（Nacos 心跳/下线、P7 冒烟依赖）；仅暴露 health |
| 消息中间件（D16） | **Apache Kafka**（Server） | **4.x**（KRaft 单机、无 ZooKeeper；已核 4.3.x/2026-09，实施时锁定最新补丁） | 默认 MQ 定案（D16）；Broker 需 JDK 17+（Java 21 满足）；官方 zip / docker 均可；**备选对比**：RabbitMQ 4.x（低延迟任务分发/复杂路由/死信更顺手）、RocketMQ 5.3.1（事务消息、SCA 2025.0.0.0 配套）——Kafka 以事件回放/多下游独立消费/日志栈统一胜出 |
| | 客户端 | spring-kafka 3.3.x + kafka-clients 3.8.x（均随 Boot BOM） | `org.springframework.kafka:spring-kafka`；⚠️ spring-kafka 4.x / kafka-clients 3.9+ 需 `spring-kafka.version`/`kafka.version` 覆盖并先核兼容（Boot 4 线，勿混用）；本期依赖就位、无业务生产/消费 |
| 前端 | Vue / vue-router / Pinia | 3.5.x / 4.x / 3.x | 实施时 `npm view` 锁定 |
| | Vite / TypeScript | Node 22 兼容的最新稳定线 / 5.x | 实施时 `npm view` 锁定 |
| | axios / OIDC 库 | 1.x / **`oauth4webapi`**（D14，封装于各前端 `lib/auth`） | 实施时锁定 |
| | Lint | ESLint 9.x（flat config）+ Prettier | 根目录统一配置 |
| 数据/中间件 | MySQL | Server **8.x**；库 `scaffold_auth` UTF8MB4（§6） | D6 本机安装时定 |
| | Redis | Server **7.x+**；会话 / 登录限流 / 登出广播（§4.1/§7），key 前缀 `scaffold:` | D6 本机安装时定 |
| 入口 | Nginx | stable 线 | 本机安装时定（D5） |

**依赖管理（BOM import 顺序，微服务版本对齐的根）**：Maven 父 pom 取 `spring-boot-starter-parent:3.5.x`，`dependencyManagement` 依次 import `spring-cloud-dependencies:2025.0.x` → `spring-cloud-alibaba-dependencies:2025.0.0.0`；SAS 1.5.8 不受 BOM 管理，显式定版。**Boot / Spring Cloud / SCA 三线必须同线对齐**（3.5.x ↔ 2025.0.x ↔ 2025.0.0.0）；Boot 4 线组件（SC 2025.1.x、SCA 2025.1.x、spring-kafka 4.x）本期一律**不得**引入。

**令牌形态口径（"JWT 或更好的"）**：本期定案普通 **JWT（RS256 + JWKS 本地验签，无状态）**；**"更好" = DPoP 绑定令牌（RFC 9449）**——proof 将令牌绑定到客户端密钥，XSS 窃走即作废，SAS 已内置 `DPoPProofVerifier`，按 D11/§12 开关式接入。对比否决项：opaque token 需回查 introspection 端点、破坏资源端无状态（与通道②定案冲突）；PASETO 框架生态小、SAS 无原生支持。

**演进预留组件（本期不引入，仅登记去向）**：

| 组件 | 去向 / 备注 |
|---|---|
| OpenFeign（服务间调用） | §12（D12 c/d 档）；出现跨服务调用时引入 |
| 熔断限流：Resilience4j 或 Sentinel | §12；与 SCA 生态对齐时优先 Sentinel（SCA 2025.0.0.0 配套 1.8.9） |
| Nacos Config（配置中心） | §12（D12 c 档）；复用同一 Nacos Server，**零新增部署** |
| 事件驱动/异步解耦（Kafka 生产消费模板、本地消息表/事务消息 + 对账兜底） | §12（D16 演进项）；Kafka 基础设施已就位，业务接入按需 |
| 链路追踪：Micrometer Tracing + Zipkin → SkyWalking agent | §12（D15）三方案对比，演进顺序 ①→② |
| DPoP 前端密钥对 / proof 生成 | §12（D11）；SAS 已内置 `DPoPProofVerifier` |
| springdoc-openapi（在线 API 文档/调试 UI） | 本期接入文档手写（D8）；仅 dev 环境可选引入，**不得**作为对外契约源 |

**锁定规则（红线）**：所有 patch/次版本**必须**在实施时经 Maven Central / npm registry 实时查询后定点写入，**不得**凭记忆填版本；微服务三线（Boot/SC/SCA）与 Nacos client/server 配套关系变更时**必须**先核官方 compatibility 矩阵再改本表。

### 3.3 核心不变量（红线）

1. 业务后端（`backend/*`）**必须不得**存储用户密码、**必须不得**签发任何令牌；密码与签发**永不**出现在认证中心以外的模块（S4 转 grep 验查项）。
2. 新增第 N 个系统**必须**只通过"认证中心注册客户端 + 复制工程模板"接入，**永不**要求修改 `auth-center` 代码。
3. 所有 HTTP 接口**必须**返回统一响应体 `{code, message, data}`；**永不**裸抛堆栈或返回非契约结构。
4. 资源后端**必须**校验令牌签名与 audience，**不得**只解码不验签，**不得**信任入口层（Nginx/前置过滤）单独作为唯一鉴权依据。
5. 前端**必须不得**存储用户密码；access/refresh token 只存内存（不落 localStorage）。
6. 密码学**必须**使用框架/标准库（BCrypt、RSA 签名），**永不**自造算法。
7. **对公开客户端放宽 refresh token 发放的自定义 `OAuth2TokenGenerator` 全库仅此一处**；轮换（`reuseRefreshTokens=false`）**必须**保持开启，**不得**在任何环境关闭（S4 转 grep 验查项）。
8. 组件版本**必须**实施时在线锁定（§3.2 规则），**不得**凭记忆填写。

---

## 4. 详细设计

### 4.1 认证中心 `auth-center`（Spring Boot 3.5.x + SAS 1.5.8）

**技术组成**：`spring-boot-starter-oauth2-authorization-server`（SAS 1.5.8，BOM 未管理时显式定版）+ `spring-boot-starter-data-redis` + MyBatis-Plus（D13）+ Nacos discovery client。端口 `9000`，注册至 Nacos（服务名 `auth-center`）。

**协议端点**：`/.well-known/openid-configuration`、`/oauth2/authorize`、`/oauth2/token`、`/oauth2/jwks`、OIDC userinfo、RP-initiated logout；登录页自托管（表单 POST `/login`）。

**SAS 提供（零自研）与自建边界**：

| SAS 框架提供 | 本项目自建 |
|---|---|
| 授权码、PKCE S256 校验、token/jwks/discovery 端点、refresh 轮换与重放拒绝、DPoP 校验器 | 登录页 UI + `AuthenticationProvider`（user 表 + BCrypt）；客户端/用户种子数据；RSA 密钥对首启生成入库；Redis 会话集成；登录限流（Redis 计数）；**L1 自定义 token generator（D10，见下）** |

**refresh token 策略（D10 定案：L1 扩展点自建）**：

- **问题**：SAS 1.5.8 源码 `OAuth2RefreshTokenGenerator#isPublicClientForAuthorizationCodeGrant` 对"授权码流程 + 认证方式 `none`（公开客户端）"返回 null——即**不给 SPA 发 refresh token**（gh-297 的少数派保守默认）。刷新端无此检查，轮换机制本身对公开客户端畅通。
- **依据**：IETF [RFC 10017《OAuth 2.0 for Browser-Based Applications》](https://datatracker.ietf.org/doc/html/rfc10017) §6.3 将"浏览器 OAuth 客户端（公开客户端持 refresh token）"列为与 BFF 并列的三种 BCP 模式之一；§4 确认授权码+PKCE+refresh token 为浏览器应用最佳实践；主流 IdP（Auth0/Okta/Keycloak/Cognito/Azure AD）对 SPA 均发 refresh token 并默认轮换。本方案**偏离 SAS 一家默认、不偏离标准**。
- **做法（官方扩展点）**：auth-center 注册自定义 `OAuth2TokenGenerator` bean（组合 JwtGenerator + AccessTokenGenerator + **自定义 RefreshTokenGenerator**，后者仅去掉"公开客户端×授权码"分支的拦截，约 30 行）；客户端种子数据注册 `authorization_code` + `refresh_token` 两个 grant type；`TokenSettings.reuseRefreshTokens=false`（轮换）。
- **约束（红线 7）**：该自定义全库仅此一处；轮换必开；须配单测覆盖（§11-1）。
- **令牌参数**：access token **30min**、refresh token **8h**（轮换）、ID token 30min。
- **DPoP（D11 预留演进）**：本期不启用；SAS 已内置 `DPoPProofVerifier`，后续按 §12 演进路径接入。

**各系统与认证中心的关联（三层）**：

| 层 | 机制 | 落点 |
|---|---|---|
| ① 注册时（静态关联） | 新系统在 `oauth2_registered_client` 加一条记录（client_id/redirect_uri 白名单/aud/grant types） | 种子 `sql/seed.sql`；**零改认证中心代码**（红线 2） |
| ② 登录时（动态授权） | 授权码 + PKCE：前端 `lib/auth` 走 discovery → 登录页（SSO 由认证中心 Session 决定是否免登）→ 换码取 token | 前端只认 issuer 地址，不硬编码端点 |
| ③ 调 API 时（验签关联） | 资源后端 `issuer-uri` 自动发现 JWKS → 本地验签 + aud 校验 | 后端零手工密钥分发 |

**三通道凭证表**：通道① 浏览器↔认证中心 = Session Cookie（SSO 根基）；通道② 浏览器↔业务后端 = `Authorization: Bearer`（无状态，D 定案否决 Cookie/BFF）；通道③ 机密客户端↔认证中心 = client_secret（本项目仅服务端对端场景预留，SPA 不持有密钥）。

**SSO**：同域不同路径部署（`/console`、`/portal` 共享认证中心 Session Cookie）；切换系统时授权请求发现 Session 存活即免登发码。

### 4.2 统一入口 Nginx（无统一网关，直连各系统）

> 2026-12-07 修订（D5）：按"每个系统独立运行"口径**取消 Spring Cloud Gateway**——统一网关只是看似全局的一层运行时依赖；路由与接入收口由 Nginx + 各系统自身完成。**除认证中心（自带登录页），其余系统均为前后端分离。**

- Nginx（`:80`）为**唯一入口**：托管两前端构建产物（`/console/`、`/portal/`，SPA fallback），按路径前缀**直连**各系统端口；**不做**业务逻辑、**不做**令牌裁决。
- **路由表（`nginx.conf`）**：

| 路径前缀 | 目标 |
|---|---|
| `/console/**`、`/portal/**` | 前端构建产物（SPA fallback） |
| `/.well-known/**`、`/oauth2/**`、`/jwks`、`/login`、`/logout` | `auth-center :9000`（SAS 端点 + 自托管登录页） |
| `/api/console/**` | `console :8081` |
| `/api/portal/**` | `portal :8082` |

- **缺令牌前置过滤下沉各系统**：各系统接入层（`xxx-gateway` filter / framework Security）自查"有无令牌"（缺 → 统一 401 响应体）并**本地 JWKS 验签 + aud 校验**（红线 4 裁决不变）。
- **多实例扩展**：Nginx upstream 组（同系统多端口）做负载均衡；服务间调用出现时再用 Nacos/Feign（§12）。
- dev 阶段：前端 Vite proxy 直连各系统端口（或经 Nginx）。
- **实施前置**：本机安装 Nginx。

### 4.3 业务系统（2 前端 + 2 后端，微服务形态）

| 系统 | 前端 | 后端 | 端口 | Nacos 服务名 |
|---|---|---|---|---|
| console（管理端） | `frontend/console-web`（Vue3+Vite+TS） | `backend/console/`（多模块资源服务，部署单元 console-server） | 5173 / 8081 | `console` |
| portal（门户端） | `frontend/portal-web` | `backend/portal/`（多模块资源服务，部署单元 portal-server） | 5174 / 8082 | `portal` |

- 后端均含：`oauth2-resource-server`（issuer-uri + aud 校验）+ Nacos discovery + MyBatis-Plus（本期无业务表，依赖就位）。
- 两系统数据/启动/代码完全独立，**零共享代码**（系统自治口径，风险 R-4 由结构根除）；跨系统一致性只靠 §4.5 契约。

### 4.4 系统内模块与契约（系统自治口径，无 `shared/`）

> 2026-12-07 修订：取消 `shared/` 目录——公共能力下沉到各后端系统内部模块（**按需创建**），跨系统只共享**契约**（§4.5 响应体/错误码 + OIDC 流程），**不共享代码**（微服务自治：允许重复实现，拒绝跨系统代码耦合）。

**系统内标准模块（"如果服务确认需要"的操作化）**：

| 模块 | 职责 | 何时建 |
|---|---|---|
| `xxx-common` | `Result<T>`、异常、错误码常量、工具（**契约实现落点**） | 必建（红线 3） |
| `xxx-framework` | 技术横切配置：Security 资源服务聚合（issuer-uri + aud）、MyBatis-Plus、Redis、Nacos | 接入 ≥1 个中间件即建 |
| `xxx-gateway` | 接入层：Controller、缺令牌前置过滤（`filter/`）、出入参 dto（HTTP 相关，**不写业务**）（统一网关已取消，此即系统唯一接入层 §4.2） | 必建（服务入口） |
| `xxx-api` | 对外契约：出入参 DTO + 接口定义（前端 `types/` 对齐、未来跨系统调用对齐） | 有外部消费方即建 |
| `xxx-service` | **具体业务模块**：业务逻辑、service/mapper/entity（`mq/` 预留位同此层，D16） | 有业务即建 |
| `xxx-server` | **启动模块**：`XxxApplication`、`application.yml`、打包装配（**唯一可部署 jar**）；只装配，不写业务/接口 | 必建（系统启动入口） |

**本期落位**：

| 系统 | api | common | framework | gateway | service | server | 说明 |
|---|---|---|---|---|---|---|---|
| `auth-center` | — | — | — | — | — | — | **单模块**（整体只有一个认证功能，不拆模块）：登录页 + provider/generator/key/mapper 全在 `com.scaffold.auth` 包内（⚠️红线 7 落点） |
| `console` / `portal` | ✅（hello 契约） | ✅ | ✅ | ✅ | ✅（hello 业务） | ✅ | 模板参考系（六件套全链路示范） |

**前端同口径**：`shared-api`/`shared-auth` 取消，各前端自带 `src/lib/{api,auth}`（同 `oauth4webapi` 流程、同 Result 契约）；**允许实现重复，禁止跨系统共享前端代码**；token 只存内存（红线 5）不变。登录封装出现 N 份拷贝是系统自治的**有意取舍**；第三系统出现且实现趋同时再评估抽 npm 私有包（§12 演进）。

**契约一致性硬约束**：各系统独立实现响应体/错误码/401 形状，但必须与 §4.5 **逐字段一致**——实施时以契约测试/冒烟比对兜底（§11-2）。

### 4.5 统一规范（红线 3 落地）

- 响应体 `{ "code": 0, "message": "ok", "data": ... }`；错误码段：`0` 成功；`1xxxxx` 参数/通用；`2xxxxx` 认证；`3xxxxx` 授权；`9xxxxx` 系统；业务段 `40xxxx`（console）、`50xxxx`（portal）——新增模块**必须**申请新段，**不得**复用他段。
- 本契约是跨系统的**唯一共享物**：各系统在 `xxx-common` 独立实现，形状/码段**逐字段一致**，**不得**跨系统共享代码（§4.4 系统自治口径）。
- 鉴权头 `Authorization: Bearer <jwt>`，全系统唯一。
- 端口/服务名分配表**必须**写入根 README；新增系统**必须**登记，**不得**冲突。

### 4.6 工程文件结构与目录规范（整体树 + 单系统切片模板）

> 整体工程文件结构如下（⚠️ 标注为红线/约束落点；构建产物 `target/`、`dist/`、`node_modules/` 一律不入库）。

```
project_ai_v2/
├── README.md                    # 总入口：端口/Nacos 服务名分配表（§4.5）、技术栈版本表、目录说明（§10 对外交付）
├── pom.xml                      # Maven 父：modules = auth-center、backend/console（聚合）、backend/portal（聚合）；统一 BOM（§3.2）
├── package.json                 # pnpm workspace 根：dev / build / lint（pnpm -r）
├── pnpm-workspace.yaml          # frontend/*（无 shared 包，系统自治 §4.4）
├── tsconfig.base.json           # 前端 TS 基座（各包 extends）
├── .editorconfig / .gitignore   # 忽略 target/、dist/、node_modules/、logs/、.env.local、*.log
│
├── auth-center/                 # 认证中心 :9000（单模块 Spring Boot，Nacos 服务名 auth-center；整体只有一个认证功能不拆模块，全项目唯一自带登录页的系统）
│   ├── pom.xml
│   └── src/
│       ├── main/java/com/scaffold/auth/
│       │   ├── AuthApplication.java
│       │   ├── config/          # SecurityConfig、SAS 定制、RedisConfig、MybatisPlusConfig
│       │   ├── auth/
│       │   │   ├── provider/    # AuthenticationProvider（user 表 + BCrypt）
│       │   │   ├── generator/   # ⚠️ 自定义 OAuth2TokenGenerator（红线 7 全库唯一）
│       │   │   └── key/         # RSA 密钥对首启生成入库（⚠️源码无私钥串）
│       │   ├── web/             # LoginController（表单 POST /login）
│       │   ├── service/ + impl/
│       │   ├── mapper/ + entity/ # user、oauth2_registered_client、oauth2_authorization（§6）
│       │   └── dto/
│       ├── main/resources/
│       │   ├── application.yml  # 端口 9000、spring.application.name=auth-center
│       │   └── static/login.html # 登录页（表单 POST + 原生 JS，零新增依赖）
│       └── test/java/           # RT 轮换 / 重放拒绝单测（§11-1）
│
├── backend/                     # 业务系统：每系统一个 Maven 聚合，结构镜像（模块按需裁剪，§4.4）
│   ├── console/                 # console 系统（Nacos 服务名 console :8081，部署单元 console-server）
│   │   ├── pom.xml              # 聚合 pom
│   │   ├── console-api/         # 契约：出入参 DTO + 接口定义（前端 types/ 对齐）
│   │   ├── console-common/      # Result/异常/错误码/常量（契约实现）
│   │   ├── console-framework/   # Security 资源服务（issuer-uri+aud）/MyBatis-Plus/Redis 配置
│   │   ├── console-gateway/     # 接入层：HelloController + filter/（缺令牌前置过滤）+ dto/（⚠️不写业务）
│   │   ├── console-service/     # 具体业务模块：impl/（hello 业务）+ mapper/entity（⚠️过滤下推 SQL）+ mq/（D16 预留位）
│   │   └── console-server/      # 启动模块：ConsoleApplication + application.yml + 打包装配（唯一可部署 jar，只装配不写业务）
│   └── portal/                  # portal 系统（同构，Nacos 服务名 portal :8082）
│
├── frontend/                    # pnpm workspace：每系统一个包，结构镜像
│   ├── console-web/             # :5173，@scaffold/console-web
│   │   ├── package.json         # 外购依赖：vue、axios、oauth4webapi（零内部包依赖，系统自治）
│   │   ├── vite.config.ts       # dev proxy → gateway :8080
│   │   ├── tsconfig.json / index.html
│   │   ├── .env.development / .env.production  # VITE_ISSUER、VITE_API_BASE（前端只认 issuer 地址）
│   │   └── src/
│   │       ├── main.ts、App.vue
│   │       ├── router/index.ts
│   │       ├── views/           # LoginView.vue、HomeView.vue
│   │       ├── lib/
│   │       │   ├── api/         # request.ts（axios + Result 解包 + 401 跳登录）、hello.ts（→ /api/console/**）
│   │       │   └── auth/        # oauth4webapi 授权码+PKCE 封装、token-memory.ts ⚠️红线 5（各前端自带，不共享）
│   │       ├── stores/          # auth.ts（Pinia，token 内存态 ⚠️红线 5）
│   │       └── types/           # Result<T> 等契约类型（与 console-api 模块对齐）
│   └── portal-web/              # :5174，@scaffold/portal-web（同构，自带 lib/ 不引用他系统）
│
├── nginx/
│   └── nginx.conf               # :80 唯一入口：SPA fallback（/console、/portal）+ 按路径直连各系统（路由表 §4.2）
│
├── sql/
│   ├── schema.sql               # scaffold_auth 三张表（§6，UTF8MB4）
│   └── seed.sql                 # 用户/客户端种子（幂等可重放；⚠️红线 2 的数据面——新系统只在此加一行）
│
├── scripts/
│   ├── start-all.ps1            # 启动序：MySQL→Redis→Nacos→Kafka→auth-center→console/portal→前端→Nginx
│   ├── stop-all.ps1             # 逆序停止
│   └── smoke-test.ps1           # 全链路冒烟（§11-2）
│
└── docs/                        # 仅使用/接入文档（D8；过程文档不入代码仓）
    ├── getting-started.md       # 环境前置 + 一键启动 + 冒烟（§10）
    └── auth-integration-guide.md # 新系统接入六步 + 红线 + RT 策略 + 演进路径（§10）
```

**文件结构约定**：
- **产物不入库**：`target/`、`dist/`、`node_modules/`、`logs/`、`.env.local` 进 `.gitignore`；仓库只收源码与配置。
- **命名一致**：`spring.application.name` = Nacos 服务名 = **系统名**（console / portal / auth-center），Nginx 路由表按系统名登记端口；模块名 `xxx-<职责>`；Java 包 `com.scaffold.<sys>.<模块>`（auth-center 单模块为 `com.scaffold.auth`）；前端包 `@scaffold/<name>`。
- **配置落点唯一**：Java 侧只写 `application.yml`，前端只写 `.env.*` + `vite.config.ts`；密钥/口令零硬编码（§7），演示口令仅 `sql/seed.sql` + README。
- **结构镜像 + 模块按需**：`backend/*` 彼此同构、`frontend/*` 彼此同构、单系统前后端纵向对齐——复制即扩展（红线 2 的结构兑现）；系统内模块按 §4.4 裁剪，**不得**建无消费方的空壳模块。
- **分支/提交**：`master`，首个提交在 P0 完成后；单提交粒度可回滚（§8）。
- **Lint**：ESLint 9 flat config + Prettier 统一放根目录；后端 checkstyle 宽松基线。

**单系统纵向切片模板（以 console 为例，R3 的可复制单元）**：

```
backend/console/（Maven 聚合）                       frontend/console-web/
├─ pom.xml（聚合）                                   src/
├─ console-api/       契约 DTO + 接口定义             ├─ main.ts、App.vue、router/index.ts
├─ console-common/    Result·异常·错误码·常量          ├─ views/  LoginView.vue, HomeView.vue
├─ console-framework/ Security(issuer+aud)·MP·Redis   ├─ lib/api/  request.ts, hello.ts
├─ console-gateway/   Controller+filter(缺令牌过滤)    └─ lib/auth/ oauth4webapi 封装, token-memory.ts（红线 5）
├─ console-service/   具体业务（hello）+ mapper/entity（⚠️过滤下推 SQL）
└─ console-server/    启动模块（Application+yml+打包，只装配不写业务）
依赖：内部模块 + oauth2-resource-server、nacos-discovery、mybatis-plus   依赖：vue、axios、oauth4webapi、pinia（零内部包依赖）
```

**新系统接入 = 复制 6 步（红线 2 的操作化）**：

| # | 动作 | 是否碰认证中心 |
|---|---|---|
| 1 | 复制 `frontend/console-web` → `xxx-web`，改名改端口（自带 `lib/`，零外部前端依赖） | ❌ |
| 2 | 复制 `backend/console/` → `backend/xxx/`，改模块名/包名/Nacos 服务名，按需裁剪模块（§4.4） | ❌ |
| 3 | `oauth2_registered_client` 加 1 条（client_id/redirect_uri/aud/grant types） | ✅ **只加一行数据** |
| 4 | 申请 1 个新 aud + 1 段错误码（40xxxx/50xxxx 后新段） | ❌ 不碰代码 |
| 5 | Nginx 路由表加 1 行 `/api/xxx/**` → `xxx:<port>`（§4.2） | ❌ 不碰认证中心 |
| 6 | 端口/服务名分配表登记 | — |

### 4.7 后端架构（全服务通用：分层 / 模块依赖 / 核心流程）

> 本节是全服务通用的后端架构约定，4.1–4.4 为各模块细节、4.6 为目录落地；只使用 §3.2 已定组件，**不引入新组件**。

**① 模块依赖（系统内 Maven DAG 单向；系统之间零代码依赖）**：

```mermaid
flowchart BT
    subgraph SYS[任一业务系统内部（console / portal 同构；auth-center 单模块除外）]
        API[xxx-api<br/>契约 DTO + 接口定义]
        SRVX[xxx-server<br/>启动装配：Application/yml/打包]
        GWX[xxx-gateway<br/>接入层：Controller/Filter]
        SVC[xxx-service<br/>具体业务：service/mapper/entity]
        FWX[xxx-framework<br/>横切配置：Security/MP/Redis/Nacos]
        CMX[xxx-common<br/>Result·异常·错误码·工具]
    end
    SRVX --> GWX
    SRVX --> SVC
    GWX --> SVC
    GWX --> CMX
    SVC --> FWX
    SVC --> API
    FWX --> CMX
```

- 系统内部依赖单向：`xxx-server → xxx-gateway → xxx-service → xxx-framework → xxx-common`；`xxx-server` **只做装配**（唯一可部署 jar）；`xxx-api` 为纯契约（POJO/接口，零依赖）。
- 系统之间**零代码依赖**：只经 HTTP 契约（§4.5 响应体/错误码 + OIDC 流程）——取消 shared/ 后的一致性机制就是"**契约共享、实现重复**"。
- **无统一网关**（2026-12-07 取消，§4.2）：缺令牌前置过滤下沉各系统 `xxx-gateway.filter/`；Nginx 直连各系统端口；各系统**不依赖**任何其他系统（红线 1/2 的结构保证，auth-center 同理）。

**② 统一内部分层（每个服务相同；gateway 为 Filter 形态例外）**：

```mermaid
flowchart LR
    C["接入层 · Controller<br/>参数校验 + 包装 Result&lt;T&gt;"] --> S["业务层 · Service 接口+Impl<br/>业务编排 + 事务边界"] --> M["数据层 · Mapper / Redis<br/>MyBatis-Plus BaseMapper"]
    X["横切 · xxx-common / xxx-framework<br/>Result · 全局异常 · 错误码 · Security 聚合 · 日志"] -.织入.-> C
    X -.-> S
    X -.-> M
```

**分层硬约束**（S4 可抽查）：
1. Controller 只做参数校验（`spring-boot-starter-validation`）+ 调 Service + 包装 `Result<T>`，**不写业务、不直接查库**；
2. Service 只做业务编排与事务边界，**不接触** HttpServletRequest/Response；
3. Mapper 只做数据访问（BaseMapper + 条件构造器），过滤条件**下推到 SQL**，**不得**全表捞出后内存过滤；
4. entity 只在数据层流转，出参/入参一律 DTO（校验注解打在 DTO 上）；
5. 响应体、异常、错误码、鉴权配置的**形状/码段**必须与 §4.5 **逐字段一致**（实现在各系统 `xxx-common`/`xxx-framework`；**不得**跨系统共享代码、**不得**自定义形状——红线 3 的契约面）。

**③ 包结构规范（`com.scaffold.<sys>.<模块>`，与 §4.6 树一致）**：

```
com.scaffold.<sys>.api/         # 契约：dto/、contract/（纯 POJO/接口，零依赖）
com.scaffold.<sys>.common/      # result/、exception/、constants/、util/（契约实现）
com.scaffold.<sys>.framework/   # security/（资源服务聚合）、mybatis/、redis/、config/
com.scaffold.<sys>.gateway/     # 接入层：controller/、dto/、filter/（缺令牌前置过滤）、config/
com.scaffold.<sys>.service/     # 具体业务：impl/、mapper/、entity/、mq/（D16 预留位）
com.scaffold.<sys>.server/      # 启动模块：XxxApplication + 装配（yml 在 resources/；只装配不写业务）
```

- 分层硬约束（②）在模块内继续适用：controller 只调 service、service 不碰 HTTP、mapper 过滤下推 SQL。
- auth-center 为单模块例外（不拆模块）：`com.scaffold.auth` 包内 auth/{provider,generator,key}、web/、service/、mapper/、config/ 平铺；⚠️红线 7 落点 `auth/generator/`；登录页在 `resources/static/`。

**④ 核心流程**：

```mermaid
sequenceDiagram
    participant FW as 前端 lib/auth（自带）
    participant A as auth-center
    participant API as console / portal（资源服务）
    FW->>A: GET /oauth2/authorize（PKCE S256，经 Nginx）
    A-->>FW: 登录页 → POST /login（BCrypt + Redis 限流）
    A-->>FW: 授权码（绑定 code_challenge）
    FW->>A: POST /oauth2/token（code + code_verifier）
    A-->>FW: AT（JWT 30min）+ RT（8h，轮换）
    FW->>API: GET /api/console/**（Bearer，经 Nginx 直连）
    API->>API: 前置过滤：有无令牌（无 → 统一 401）
    API->>API: JWKS 本地验签 + aud 校验
    API-->>FW: Result&lt;T&gt;
    Note over FW,A: 刷新：POST /oauth2/token（refresh_token）→ 新 AT + 新 RT；旧 RT 重放 → invalid_grant
```

| 流程 | 关键裁决点 | 落点 |
|---|---|---|
| 登录发令牌 | PKCE S256 校验 → 自定义 generator 放行公开客户端 RT（全库唯一，红线 7） | auth-center：web/ → auth/generator/ |
| API 调用 | 各系统自查"有无令牌"（缺 → 统一 401）；**签名与 aud 裁决在资源后端本地**（红线 4） | 各系统 xxx-gateway.filter/ + xxx-framework Security 聚合 |
| 令牌刷新 | 轮换必开；旧 RT 重放 → `invalid_grant`（§11-1） | auth-center token 端点 |
| 异常收敛 | 业务/校验异常 → 全局异常处理器 → `{code, message}`（码段 §4.5）；鉴权失败 → 统一 401/403；未知异常 → `9xxxxx` 且**不泄堆栈**（红线 3） | 各系统 xxx-common（形状逐字段一致） |

**⑤ 配置架构**：

| 层 | 内容 |
|---|---|
| 依赖/版本 | 父 pom + BOM 三级 import（§3.2 依赖管理），版本零散声明**不允许** |
| 服务配置 | `spring.application.name` = Nacos 服务名 = 系统名（三处**必须**一致）；端口按 §4.5 分配表，Nginx 路由表按此登记 |
| 资源服务配置 | `issuer-uri` + `aud` 两行接入（xxx-framework 聚合默认值），零手工密钥 |
| profile | 默认 `dev`（本机 MySQL/Redis/Nacos/Kafka）；`prod` 只留空壳占位 |
| 敏感项 | 演示口令仅 `sql/seed.sql` + README 标注；源码零硬编码（§7 grep 验查） |

**⑥ 可扩展性落点**：新系统后端接入 = 复制 `backend/console/` 整聚合改名/服务名 + Nginx 路由加一行（§4.6 六步）——**零共享代码使复制零外部牵连**，分层结构与验签链路原样复用（红线 2 的结构兑现）。

**⑦ 演进位（只留位、不实现）**：`xxx-service.mq/`（D16 Kafka）；OpenFeign + 熔断（§12）；Nacos Config（§12）；MDC traceId（D15 链路追踪）——演进代码按层落位，**不得**破坏上述分层与依赖方向。

---

## 5. 接口设计（摘要）

> 字段级契约见 `docs/` 接入文档（S5 交付）。

| # | 接口 | 鉴权 | 变化 |
|---|---|---|---|
| 1 | `GET /.well-known/openid-configuration`、`/oauth2/jwks` | 公开 | 新增 |
| 2 | `GET /oauth2/authorize`、`POST /oauth2/token` | PKCE + client 凭证（公开客户端 `none`） | 新增（含 refresh_token 轮换，见 §4.1） |
| 3 | `POST /login`（自托管登录表单） | 公开（CSRF 保护） | 新增 |
| 4 | `GET /api/console/**` | Bearer JWT（aud 含 console） | 新增 |
| 5 | `GET /api/portal/**` | Bearer JWT（aud 含 portal） | 新增 |
| 6 | 统一 401/403 响应体 | — | 新增（各系统前置过滤与资源层共用） |

**错误码**：见 §4.5 码段表；新增段登记在根 `README.md`。

---

## 6. 数据模型

MySQL 库 `scaffold_auth`（UTF8MB4）；Redis 默认库 0，key 前缀 `scaffold:`；**Nacos 注册数据存于 Nacos 自身（内存/内置 Derby），不落本项目库**。

| 表 | 用途 | 关键列/索引 |
|---|---|---|
| `user` | 登录用户（仅 auth-center 读写密码） | `id` PK、`username` 唯一索引、`password`(BCrypt)、`enabled`、`created_at` |
| `oauth2_registered_client` | 接入系统注册（SAS 标准结构） | `id` PK、`client_id` 唯一索引、`redirect_uris`、`client_name` |
| `oauth2_authorization` | 授权/令牌元数据（SAS 标准结构；RT 轮换在此更新） | `state`/`code` 索引、`access_token_expires_at` |

- **规模预期**：脚手架量级（用户 <100、客户端 <10），无分表分库。
- **生命周期**：演示数据随 `sql/seed.sql` 可重建；**重启不清库**（D6 定案持久化）。
- 数据访问统一 **MyBatis-Plus**（D13）；业务系统本期不建表（新增业务表在各 `backend/*/sql/` 自收并登记）。

---

## 7. 安全设计

| 红线/风险 | 设计响应 |
|---|---|
| 密码泄露面 | 密码只存 `user` 表且仅 auth-center 读；业务后端 grep 验查不得出现密码字段/BCrypt 依赖（红线 1） |
| 令牌伪造 | RSA + JWKS 分发，资源端本地验签 + aud 校验；永不 HS256 共享密钥给资源端（红线 4） |
| 开放重定向 | `redirect_uri` 白名单精确匹配，未命中即拒绝 |
| PKCE | 公开客户端**必须** `S256` + `requireProofKey`（防 PKCE 降级） |
| **refresh token 策略偏离官方默认（D10/L1）** | 依据 RFC 10017 §6.3（三模式并列）与主流 IdP 默认；缓解：**轮换必开**（`reuseRefreshTokens=false`，旧 RT 重放 → invalid_grant）、RT TTL 8h、token 只存内存（红线 5/7）；**自定义 generator 全库唯一**（红线 7，grep 验查） |
| XSS 窃取令牌 | 短寿命 AT（30min）+ RT 轮换 + CSP/SRI（接入指南给前端基线）；**DPoP 预留演进**（D11，§12） |
| 暴力登录 | Spring Security + Redis 计数限流（同账号 5 次/5 分钟锁定，演示参数） |
| 演示弱口令 | `admin/admin123` 仅限本地，README 显著标注；**不得**用于共享环境 |
| 密钥硬编码 | 密钥对入库自动生成；grep 验查源码无私钥串 |
| **依赖线风险（D9）** | SAS 1.5.x 为末代线（原仓库归档，仅安全补丁）：锁定 1.5.8 + 关注 Spring 安全公告；升级路径见 §12 |

---

## 8. 兼容性与迁移

| 对象 | 影响 | 处理 |
|---|---|---|
| 存量数据 | 无（空仓空库） | `sql/schema.sql` + `seed.sql` 一次初始化 |
| 旧版本调用方 | 无 | — |
| 发布顺序 | — | MySQL/Redis/**Nacos** → auth-center → 业务后端 → gateway → 前端 → Nginx（P0 脚本固化） |
| 回滚 | — | git revert 单提交粒度；SQL 幂等可重放 |

---

## 9. 实施拆分

| 阶段 | 内容 | 依赖 | 可并行 |
|---|---|---|---|
| P0 | 环境与中间件：安装/验证 MySQL、Redis、**Nacos（zip 单机，放行 8848/9848/9849，控制台默认 8080）**、**Kafka（KRaft 单机，端口 9092）**、Nginx；`sql/schema.sql`+`seed.sql`；根 README 端口/服务名表 | 无 | ✅ 与 P1/P2 |
| P1 | 后端骨架：Maven 父 pom + 各系统聚合 pom + 最小模块集（`xxx-common`/`xxx-framework`/`xxx-gateway`）与统一契约（响应体/异常/错误码，§4.5） | 无 | ✅ 与 P0/P2 |
| P2 | 前端骨架：pnpm workspace 根 + 各前端 `lib/{api,auth}`（oauth4webapi 封装）+ Lint 统一配置 | 无 | ✅ 与 P0/P1 |
| P3 | `auth-center`：SAS 全端点 + MySQL 客户端/用户 + Redis 会话 + 登录页 + **L1 自定义 generator（放行+轮换）+ Nacos 注册** | P0、P1 | |
| P4 | 各系统接入层：缺令牌前置过滤 + 统一 401（原网关职责下沉，§4.2）；Nginx 路由表初稿 | P1、P0 | |
| P5 | `console`、`portal` 系统：六件套（api/common/framework/gateway/service/server）+ aud 校验 + 演示 API + Nacos 注册 | P1、P3（验签联调） | ✅ 两系统互斥并行 |
| P6 | `console-web`、`portal-web`：页面 + 自带 `lib/auth` 登录 + 调演示 API | P2、P3、P4、P5 | ✅ 两系统互斥并行 |
| P7 | `nginx/` 配置 + `scripts/start-all.ps1`（含 Nacos/**Kafka** 启动序）、`smoke-test.ps1` 全链路冒烟 | P0–P6 | |
| P8 | 红线 grep 验查（含红线 7 自定义点唯一性）+ 统一编译（`mvn -q package`、`pnpm -r build`）+ **版本兼容核对**（SCG train 矩阵、SAS 1.5.8 与 Boot 3.5）+ diff review | P7 | |

**实施规则**（本流程默认）：并行子代理文件集互斥、不跑构建；主会话统一编译 + diff review。

---

## 10. 文档修订清单

> S5 据此逐份升版，完成打勾；**对外交付文档优先**。

| 类别 | 文档 | 修订内容 | 完成 |
|---|---|---|---|
| 对外交付 | `README.md`（代码仓根） | 总览、端口/**Nacos 服务名**分配表、技术栈版本表、目录说明 | ☐ |
| 对外交付 | `docs/getting-started.md`（代码仓） | 环境前置（MySQL/Redis/**Nacos/Kafka**/Nginx 安装与端口放行）+ 一键启动 + 冒烟步骤 | ☐ |
| 对外交付 | `docs/auth-integration-guide.md`（代码仓） | **新系统接入指南**（§4.6 六步）+ 红线 + **refresh token 策略说明（L1/轮换/8h）** + **演进路径小节（DPoP、链路追踪三方案对比、BFF 备选）** | ☐ |
| 内部 | 本定稿 `scaffold-design.md` | 实施中端口/参数微调回写 | ☐ |
| 内部 | change `tasks.md` | 逐条勾选（随 S4/S5） | ☐ |

---

## 11. 测试要点

1. **RT 轮换（红线 7 验证）**：换码取得 RT → 刷新得新 AT+新 RT → **重放旧 RT → `invalid_grant`**；且轮换全程无 `reuseRefreshTokens=true` 配置残留。
2. **全链路冒烟**：`scripts/smoke-test.ps1`——按 P0 序启动全栈 → admin 登录 → console API 200 → 同一登录态访问 portal 免重登（SSO）→ 未带令牌调 API 得统一 401 响应体。
3. **aud 隔离**：持仅含 console aud 的令牌调 portal API → 403（红线 4）。
4. **Nacos 注册可见（降级定位）**：停掉 console 实例 → Nacos 控制台实例变不健康/被剔除（Nginx 直连路由不受注册影响）；重启后恢复（P7 冒烟项）。
5. **可扩展性**：按 §4.6 六步复制第三系统（不改 auth-center 代码）→ 登录与调用成功（红线 2）。
6. **红线 grep**：业务后端无密码存储/无令牌签发；前端无明文密钥/无 localStorage 存 token；源码无硬编码私钥；**自定义 generator 全库唯一**（红线 1/5/6/7）。
7. **编译门**：`mvn -q -DskipTests package` 与 `pnpm -r build` 全绿；版本与 §3.2 表一致（红线 8）。
8. **重定向安全**：未注册 redirect_uri 被拒绝。

---

## 12. 演进路径（D11/D15/D9 预留，本期不做）

| 项 | 现状 | 演进动作 | 触发条件 |
|---|---|---|---|
| **DPoP（D11）** | 未启用 | SAS 已内置 `DPoPProofVerifier`：前端生成密钥对、token 端点带 proof、资源端校验 `cnf.jkt`；开关式接入 | 对 XSS 窃 token 有硬性防护要求 |
| **链路追踪（D15）** | 本期不做 | 方案对比：**① Micrometer Tracing + Zipkin**（Boot 官方一等公民，zipkin.jar 单进程无 docker 可跑，trace+指标同体系，UI 基础）→ **② SkyWalking**（javaagent 零代码侵入，拓扑/告警/日志关联强，国内生产标配，OAP+UI+存储 3 进程）→ **③ Jaeger+OTel**（CNCF 标准、OTLP 原生，只管 trace）。**①→② 为低风险单向升级**（去 zipkin 依赖 + 启动脚本加 agent，服务代码零改动），故建议演进顺序 ①→② | 多服务联调定位困难/需要告警 |
| **BFF 备选** | 否决（D 会话口径：前后端分离+无状态） | 若安全基线提升：按 RFC 10017 §6.1 评估 BFF（令牌出浏览器）；影响 §3 拓扑与 §4.1 通道② | 安全评审要求令牌不进浏览器 |
| **SAS 版本线（D9）** | 1.5.8 末代线 | 关注 Spring 安全公告；若生态迁移（Boot 4/SS 7）再评估 SAS 7.x 线 | Boot 4 成为主流后 |
| **配置中心/Feign/熔断（D12 c/d 档）** | 仅注册发现 | Nacos 配置能力启用（改 bootstrap 配置）；服务间调用出现时再引 OpenFeign+Resilience4j | 服务数 >3 或出现跨服务调用 |
| **消息队列（D16）** | Kafka 4.x KRaft 就位，无业务接入 | 生产/消费模板（spring-kafka）+ 幂等消费（msgId 去重）+ 本地消息表/事务消息对账兜底 | 出现跨服务事件通知 / 削峰 / 异步解耦 |

---

## 附：决策记录

| # | 决策 | 结论 | 定案日期 |
|---|---|---|---|
| D1 | 后端技术栈 | Java 21 + Spring Boot 3.x | 2026-12-07 |
| D2 | 前端技术栈 | Vue3 + Vite + TS（全系统统一） | 2026-12-07 |
| D3 | 认证中心路线 | Spring Authorization Server（OIDC 标准；已并入 SS7，本项目按 D9 取 1.5.8 线） | 2026-12-07 |
| D4 | 仓库组织 | 单仓 monorepo（pnpm workspace + Maven 多模块） | 2026-12-07 |
| D5 | 接入拓扑 | Nginx 统一入口直连各系统（**2026-12-07 修订：取消 Spring Cloud Gateway**，原双层口径作废；除认证中心自带登录页外全前后端分离） | 2026-12-07 |
| D6 | 数据存储 | MySQL + Redis（本机需补装，实施前置条件） | 2026-12-07 |
| D7 | 示例规模 | 2 前端 + 2 后端 + 认证中心 | 2026-12-07 |
| D8 | 文档归属 | 代码仓只收使用/接入文档；过程文档全在资产仓 | 2026-12-07 |
| D9 | 版本组合 | **Boot 3.5.x + SS 6.5.x + SAS 1.5.8**（先定 4.2/7.2，同日改口径回退 3.x） | 2026-12-07 |
| D10 | refresh token 策略 | **L1 扩展点自建**：generator 放行 + 轮换（reuseRefreshTokens=false）+ 8h；依据 RFC 10017 §6.3 | 2026-12-07 |
| D11 | DPoP | 预留演进 | 2026-12-07 |
| D12 | 微服务治理 | Nacos 注册发现（2026-12-07 随网关取消：`lb://` 消费方消失，定位降级为健康可见/未来服务调用备用；口径：整个项目微服务架构） | 2026-12-07 |
| D13 | 数据访问 | MyBatis-Plus | 2026-12-07 |
| D14 | 前端 OIDC 库 | oauth4webapi（封装于各前端 `lib/auth`；原 shared-auth 随 shared/ 取消改为系统自带） | 2026-12-07 |
| D15 | 链路追踪 | 本期不做，预留演进（三方案对比见 §12） | 2026-12-07 |
| D16 | 消息中间件 | **Kafka 4.x（KRaft 单机）**——以事件回放/多下游独立消费/日志栈统一胜出；备选 RabbitMQ 4.x / RocketMQ 5.3.1 对比见 §3.2；本期基础设施就位、业务暂不消费（2026-12-07 组件补全时增补，分析稿 §6 登记表待同步） | 2026-12-07 |
