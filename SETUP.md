# 代码仓 / 资产仓 双仓规范与新机器搭建手册

> 适用范围：所有使用 DSH + OpenSpec 进行 AI 辅助开发的代码仓库。
> 目标：**代码仓零污染**（只有代码），**资产集中共享**（技能 / 规范文档 / SQL / OpenSpec Store）。
> 本文件是唯一搭建依据；日常流程见 `skills/refactor-flow/SKILL.md`，接入速查见 `README.md`。

---

## 1. 架构总览

```
┌───────────────────────── 代码仓（例 central-control-project）─────────────────────────┐
│  src/、pom.xml、配置…            ← 只存代码，git 历史干净                              │
│  docs/、script/sql（过渡期冻结副本）← 已跟踪例外，暂不动，编辑以资产仓为准              │
│  .gitignore「本地覆盖」段          ← 排除 docs/、openspec/、*.sql、AI 工具目录         │
│  ✗ 无 openspec/  ✗ 无 .dsh/  ✗ 无 .agents/   （零文件指向资产仓）                     │
└──────────────────────────────────┬──────────────────────────────────────────────────┘
                                   │  跨仓接线只有两根，且都在【机器级、仓库外】：
                                   │  ① openspec defaultStore → 资产仓
                                   │  ② DSH customSkillDirs   → 资产仓技能目录
                                   ▼
┌───────────────────────── 资产仓（central-ai-assets）────────────────────────────────┐
│  skills/                  全局 DSH 技能（refactor-flow 等），customSkillDirs 挂载     │
│  .agents/skills/          OpenSpec 工作流 6 技能（openspec update 在本仓再生）        │
│  openspec/                OpenSpec Store：specs/ 基线 + changes/ 变更 + config.yaml  │
│  docs/<项目>/<模块>/       设计/契约/接入/测试文档（多项目分层）                       │
│  script/<项目>/sql/       数据库 DDL（多项目分层）                                   │
│  README.md / SETUP.md     接入速查 / 本手册                                         │
└─────────────────────────────────────────────────────────────────────────────────────┘
```

**隔离原理（为什么互不污染）**
1. 两个独立 git 仓库，`git add` 各圈各的——资产仓不收代码，代码仓历史不收资产；
2. 代码仓 `.gitignore` 排除全部过程产物（含 AI 工具目录），`git status` 只有代码变更；
3. 跨仓引用**不落任何仓库文件**，全部放在机器级配置（openspec 注册表 + DSH profile）——
   换机器只需重做第 3 节的命令，代码仓 clone 下来原样可用。

**数据流向（单向权威）**
| 数据 | 权威位置 | 说明 |
|---|---|---|
| 代码 | 代码仓 | mvn / IDE / git 都在代码仓 |
| 文档、SQL | 资产仓 | 过渡期代码仓分支冻结副本不动，**编辑只改资产仓** |
| 技能 | 资产仓 `skills/`、`.agents/skills/` | 改完 commit/push 即分发，队友 pull |
| OpenSpec 规范（specs/changes） | 资产仓 `openspec/` | specs 只经 `openspec archive` 合入，不手改 |

---

## 2. 前置条件

| 依赖 | 要求 | 检查 |
|---|---|---|
| Node.js | ≥ 22.20 | `node -v` |
| npm | 随 Node | `npm -v` |
| OpenSpec CLI | **≥ 2.0**（1.x 已废弃） | `openspec --version`，无则 `npm install -g @fission-ai/openspec@latest` |
| DSH Desktop | 已安装并可正常开会话 | — |
| git | 可访问团队远端 | `git --version` |

---

## 3. 新机器搭建（按序执行，约 5 分钟）

设资产仓克隆到 `<ASSET>`（例 `D:\bj\central-ai-assets`），代码仓克隆到 `<CODE>`。

### ① 克隆两个仓库

```powershell
git clone <资产仓远端地址> <ASSET>
git clone <代码仓远端地址> <CODE>
```

### ② 安装 / 升级 OpenSpec CLI

```powershell
npm install -g @fission-ai/openspec@latest   # 确认 openspec --version ≥ 2.0
```

### ③ 注册资产仓为 OpenSpec Store（机器级，一次性）

```powershell
openspec store register <ASSET> --id central-assets
openspec config set defaultStore central-assets
```

> 作用：此后在**任何代码仓目录**执行 `openspec new change / list / status / validate / archive`
> 都自动读写资产仓的 `openspec/`，代码仓零文件。
> 机器注册表位于 `%LOCALAPPDATA%\openspec\stores\registry.yaml`（机器状态，不入库）。

### ④ DSH 挂载技能（机器级，一次性）

编辑 DSH profile 补丁文件（路径 `C:\Users\<你>\.dsh\profiles\<profile>\cordis.patch.yml`，
profile 名以 `$DSH_PROFILE` 为准，常见 `desktop`），在顶层数组**末尾追加**：

```yaml
# 过程资产仓技能挂载（central-ai-assets：refactor-flow + OpenSpec 工作流技能）
- id: skill-filesystem
  name: "@deepseek-ai/dsh-skill-filesystem"
  config:
    customSkillDirs:
      - <ASSET>/skills          # Windows 路径用正斜杠，如 D:/bj/central-ai-assets/skills
      - <ASSET>/.agents/skills
```

> **改完需重启 DSH 会话**生效。技能目录应出现 7 个：
> `refactor-flow`、`openspec`、`openspec-explore`、`openspec-propose`、
> `openspec-apply-change`、`openspec-sync-specs`、`openspec-archive-change`。

### ⑤ 代码仓 .gitignore 确认（一次性，随仓已有则跳过）

代码仓 `.gitignore` 的 AI 工具/本地覆盖段必须包含（可按团队工具增删）：

```gitignore
# ===== 本地覆盖（过程产物不入库）=====
CLAUDE.md
openspec/
*.sql
docs/            # 若该仓分支跟踪 docs（如 feature 分支），此行只影响未跟踪文件
.dsh/
.agents/
.workbuddy/
.codebuddy/
.trae/
.claude/
.cursor/
.continue/
.aider*
```

> ⚠️ 忽略规则**只对未跟踪文件生效**：已被跟踪的 docs/sql 不受其影响（过渡期"分支冻结"即此意）。

### ⑥ 验证清单（全部通过才算搭好）

```powershell
# 1. Store 解析：root.path 应为 <ASSET>，source 为 global_default
openspec list --json
# 2. Store 健康：healthy true、metadata valid true
openspec doctor --json
# 3. 技能：DSH 会话技能目录出现上述 7 个（重启后）
# 4. 代码仓干净：git status 无过程产物噪音
git -C <CODE> status --short
```

---

## 4. 代码仓规范（零污染）

**允许入库**：源码、构建配置（pom 等）、应用配置、`.gitignore`（含上述排除段）、团队认可的少量说明文件。

**禁止入库**（一律走资产仓）：
| 类型 | 代码仓表现 | 去处 |
|---|---|---|
| 设计/契约/接入/测试文档 | `docs/` 被忽略（过渡期已跟踪的冻结不动） | `<ASSET>/docs/<项目>/<模块>/` |
| OpenSpec 规范与变更 | 无 `openspec/` 目录 | `<ASSET>/openspec/`（经 defaultStore 自动） |
| DSH / 编辑器技能目录 | `.dsh/`、`.agents/`、`.codebuddy/`、`.trae/` 被忽略且保持空 | `<ASSET>/skills/`、`<ASSET>/.agents/skills/` |
| SQL 脚本 | `*.sql` 被忽略（过渡期已跟踪的冻结不动） | `<ASSET>/script/<项目>/sql/` |

**禁止动作**：
- 不在代码仓执行 `openspec init` / `openspec update`（会生成工具目录；技能更新一律在**资产仓**跑 `openspec update`）；
- 不手工往资产仓 `openspec/specs/` 写基线（只经 `openspec archive` 合入）；
- 过渡期不删改代码仓分支上已跟踪的 docs/sql 冻结副本（移除另行统一安排）。

**唯一例外**（按需）：若采用"项目指针"方式接第二个 Store，代码仓放 3 行 `openspec/config.yaml`
（`store: <id>`），需在 `.gitignore` 开 `!openspec/config.yaml` 例外——单 Store 阶段不需要。

---

## 5. 资产仓规范

### 5.1 目录分层（多项目）

```
<ASSET>/
├── skills/<技能名>/SKILL.md            全局技能（跨项目共享，不按项目分层）
├── .agents/skills/<技能名>/            OpenSpec 技能（openspec update 再生，勿手改）
├── openspec/                           全局 Store（specs/changes，不按项目分层）
│   ├── config.yaml                     中文 context/rules（产物语言、分工、命名约定）
│   ├── specs/<能力名>/spec.md          行为规范基线（只经 archive 合入）
│   └── changes/<change名>/             活动变更（归档进 changes/archive/YYYY-MM-DD-<名>/）
├── docs/<项目>/<模块>/                 文档（两层分层，<项目>=代码仓仓库名）
├── script/<项目>/sql/                  SQL（同上分层）
├── README.md                           接入速查（三步）
└── SETUP.md                            本手册
```

### 5.2 命名约定

| 对象 | 规则 | 示例 |
|---|---|---|
| 文档目录 | `docs/<项目>/<模块>/` | `docs/central-control-project/app_push/` |
| SQL 目录 | `script/<项目>/sql/` | `script/central-control-project/sql/` |
| OpenSpec change 名 | kebab-case + **项目前缀** | `central-push-device-pool` |
| specs 能力名 | **项目前缀** + 能力 | `central-push-device` |
| 文档文件名 | 沿用各模块既有惯例 | `push-api-spec.md` |

### 5.3 提交约定

- 技能、文档、README/SETUP：随时可提；
- `openspec/specs/`：**只经 `openspec archive` 合入**，不手改基线；
- 过渡期规则：代码仓分支上的 docs/sql 冻结副本不动，**编辑以资产仓为准**（防双份漂移）；
- 提交信息建议带范围前缀：`docs(app_push): …`、`skills(refactor-flow): …`、`openspec: …`。

---

## 6. 日常使用速查

| 场景 | 动作 |
|---|---|
| 发起一次改造 | 在代码仓会话里直接提需求（含"改造/重构/设计方案"），refactor-flow 自动接管：分析 → **批量拍板** → 定稿+装配 change → 实施 → 文档同步 → archive |
| 你只需介入两点 | ① 拍板决策登记表；② 确认"开始实施"（需求已含实施意图时连这步也免） |
| OpenSpec 命令 | 在**代码仓目录**直接跑：`openspec list` / `status --change <名>` / `validate <名>` / `archive <名> --yes`（自动落资产仓） |
| 看规范基线 | `openspec list --specs`、`openspec show <能力名> --type spec` |
| 改技能/模板 | 编辑 `<ASSET>/skills/...` → commit/push；队友 pull 即得 |
| 写文档 | `<ASSET>/docs/<项目>/<模块>/`（代码仓自收 docs 的仓按该仓约定） |
| 纯 OpenSpec 场景 | 说 "openspec propose / apply / archive" 或加载对应技能，不必走全流程 |

---

## 7. 常见问题排查

| 现象 | 原因与处理 |
|---|---|
| 技能目录里没有 refactor-flow / openspec 技能 | `customSkillDirs` 未生效 → 确认 cordis.patch.yml 拼写（`@deepseek-ai/dsh-skill-filesystem`、正斜杠路径）→ **重启 DSH 会话** |
| `openspec list` 的 root 指向错误 | 代码仓存在本地 `openspec/` 根会**遮蔽** defaultStore → 删除代码仓的 `openspec/` 目录；用 `openspec doctor --json` 复验 |
| 报 openspec 版本/子命令不存在 | CLI 是 1.x → `npm install -g @fission-ai/openspec@latest`；升级后在**资产仓**跑一次 `openspec update` |
| 代码仓 `git status` 出现 `.trae/`、`.agents/` 等噪音 | 有人在代码仓跑了 `openspec init/update` → 删除该目录；技能更新一律在资产仓执行 |
| 改了技能不生效 | 项目根同名技能会**覆盖** customSkillDirs（项目根优先级更高）→ 检查代码仓是否残留 `.dsh/skills`、`.agents/skills` |
| 文档改了两边不一致 | 过渡期双份 → 记住**只改资产仓**；代码仓副本是冻结快照 |
| 新机器 register 报已注册 | 注册表是机器级的 → 换机/重装后重新执行 §3 ③ 两条命令即可 |

---

## 8. 扩展

### 8.1 接入一个新代码仓

1. 该仓 `.gitignore` 加第 3 节⑤的排除段（含 `.dsh/`、`.agents/` 等 AI 目录）；
2. 文档/SQL 按 `docs/<新项目>/<模块>/`、`script/<新项目>/sql/` 落资产仓；
3. OpenSpec 无需任何配置——defaultStore 全局生效，change/specs 命名加 `<新项目>` 前缀；
4. 技能无需任何配置——customSkillDirs 全局生效。

### 8.2 拆第二个 Store（按需，触发条件：权限隔离 / 域独立 / 合规归档）

```powershell
# 1. 新建第二个资产仓（或复制现有结构），含 openspec/ 骨架
# 2. 注册（机器级，多一条）
openspec store register <第二个仓路径> --id <新id>
# 3. 让该域的代码仓选中它，三选一：
#    a) 代码仓放 3 行指针文件 openspec/config.yaml：store: <新id>（.gitignore 开 !openspec/config.yaml 例外）
#    b) 每次命令带 --store <新id>
#    c) 临时切换机器 defaultStore（仅单域专注期）
# 4. 跨域只读引用（可选）：在主 Store 的 config.yaml 加 references: [<新id>]
```

- 技能与 docs/SQL **不随 Store 拆**（除非整域资产独立，才整体另建一套目录）；
- 拆分是增量动作，现有 Store 原地不动、零迁移。

---

## 9. 变更记录

| 日期 | 变更 |
|---|---|
| 2026-12-04 | 初版：双仓架构、机器级接线、分层与命名约定、新机器搭建手册 |
