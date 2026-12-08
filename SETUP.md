# 代码仓 / 资产仓 双仓规范与新机器搭建手册

> 适用范围：所有使用 DSH + OpenSpec 进行 AI 辅助开发的代码仓库。
> 目标：**代码仓零污染**（只有代码 + 一个 3 行的 Store 指针文件），**资产集中共享**（技能 / 规范文档 / SQL / OpenSpec Store）。
> 本文件是唯一搭建依据；日常流程见 `skills/refactor-flow/SKILL.md`，接入速查见 `README.md`。

---

## 1. 架构总览

```
┌───────────────────────── 代码仓（例 central-control-project）─────────────────────────┐
│  src/、pom.xml、配置…            ← 只存代码，git 历史干净                              │
│  docs/、script/sql（过渡期冻结副本）← 已跟踪例外，暂不动，编辑以资产仓为准              │
│  .gitignore「本地覆盖」段          ← 排除 docs/、openspec/*、*.sql、AI 工具目录         │
│  openspec/config.yaml（3 行指针）  ← 唯一入库的 openspec 文件，声明归属哪个资产库        │
│  ✗ 无 openspec/specs、changes   ✗ 无 .dsh/   ✗ 无 .agents/                            │
└──────────────────────────────────┬──────────────────────────────────────────────────┘
                                   │  跨仓接线两根：
                                   │  ① 代码仓指针文件（store: <id>）→ 资产仓 OpenSpec Store
                                   │  ② 技能挂载（用户级 junction，机器级）→ 资产仓技能目录
                                   ▼
┌───────────────────────── 资产仓（central-ai-assets）────────────────────────────────┐
│  skills/                  全局技能（refactor-flow 等），用户级 junction 挂载          │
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
3. 跨仓引用只有一处落在代码仓：`openspec/config.yaml`（3 行指针，声明归属哪个 Store），
   其余都在机器级（Store 注册表 + 技能 junction）——换机器重做第 3 节的命令即可；
   代码仓 clone 下来靠指针自动找到资产仓，不改一行代码。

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

> **一键脚本**：③~⑥（注册 Store、清 defaultStore、代码仓指针 + `.gitignore`、技能挂载、验证）可用
> `script/setup-pure-pointer.ps1` 自动完成，幂等可重复跑（已正确的跳过，残留只移动不删除）：
> ```powershell
> # 新机器：注册两个资产仓 + 挂技能
> powershell -ExecutionPolicy Bypass -File <ASSET>\script\setup-pure-pointer.ps1 `
>   -ExtraStore 'project-ai-v2-assets=<v2资产仓路径>' -MountSkills
> # 代码仓补指针（=后为 Store id、=项目名，项目名默认取目录名）；-DryRun 先演练，-CleanStale 清残留
> powershell -ExecutionPolicy Bypass -File <ASSET>\script\setup-pure-pointer.ps1 -Code <CODE>
> ```
> **docs/SQL 落位**同样一键（权威位置 `<ASSET>\docs\<项目>\`、`<ASSET>\script\<项目>\sql\`）：
> ```powershell
> # 建资产仓目录骨架 + 把代码仓 docs/ 副本拷进资产仓（资产仓已有且不同则跳过，源不动）
> ... -Code <CODE> -InitDocs -MigrateDocs
> # 新仓捷径：代码仓 docs 直接做成指向资产仓的 junction（有冻结 docs 副本的仓会拒绝）
> ... -Code <CODE> -InitDocs -DocsLink
> ```
> 下面的手工步骤保留作为原理说明与脚本不可用时的退路。

### ① 克隆两个仓库

```powershell
git clone <资产仓远端地址> <ASSET>
git clone <代码仓远端地址> <CODE>
```

### ② 安装 / 升级 OpenSpec CLI

```powershell
npm install -g @fission-ai/openspec@latest   # 确认 openspec --version ≥ 2.0
```

### ③ 注册资产仓为 Store，并给代码仓放指针（机器级 + 代码仓各一次）

```powershell
# 3.1 注册资产仓（机器级，一次性）
openspec store register <ASSET> --id central-assets

# 3.2 机器上不设默认 Store；若该机器曾配过，清掉残留
openspec config unset defaultStore
```

在代码仓 `<CODE>/openspec/config.yaml` 放 3 行指针：

```yaml
# Store 指针：specs/changes 落在资产仓 <ASSET>
store: central-assets
```

> 作用：在代码仓里执行 `openspec new change / list / status / validate / archive` 都自动读写资产仓的
> `openspec/`，解析结果 `source: declared`。
> **为什么不设默认 Store**：机器级默认会让"没有指针的目录"也悄悄写进某个资产库，多仓并存时极易写错；
> 纯指针模式下缺指针就直接报 `root: null`，错误立刻暴露，归属永远可解释。
> 机器注册表位于 `%LOCALAPPDATA%\openspec\stores\registry.yaml`（机器状态，不入库）。

### ④-A DSH 挂载技能（用户根 junction，机器级，一次性）

用**目录联接（junction）**把资产仓技能接进 DSH 的**用户根**技能目录（DSH 默认扫描 `~/.dsh/skills`、`~/.agents/skills`，零配置）：

```powershell
$ASSET = 'D:\bj\central-ai-assets'
$DSH   = "$env:USERPROFILE\.dsh\skills"
New-Item -ItemType Directory -Force $DSH | Out-Null
New-Item -ItemType Junction -Path "$DSH\refactor-flow" -Target "$ASSET\skills\refactor-flow"

# OpenSpec 6 技能二选一：
#  a) junction（与资产仓同源，git pull 即更新）——把下面 6 行逐个执行：
New-Item -ItemType Directory -Force "$env:USERPROFILE\.agents\skills" | Out-Null
foreach ($s in 'openspec','openspec-explore','openspec-propose','openspec-apply-change','openspec-sync-specs','openspec-archive-change') {
  New-Item -ItemType Junction -Path "$env:USERPROFILE\.agents\skills\$s" -Target "$ASSET\.agents\skills\$s"
}
#  b) openspec 官方安装：openspec update（生成到其目标目录；若落在代码仓内，移入用户根并清理代码仓）
```

> ⚠️ **已弃用**：profile `cordis.patch.yml` 的 `customSkillDirs` 方案不要用——patch 的 `id` 对不上真实行时会被
> loader **静默跳过**（仅告警），症状是"改了配置技能却不出现"。
> **改完需重启 DSH 会话**生效。技能目录应出现 7 个：
> `refactor-flow`、`openspec`、`openspec-explore`、`openspec-propose`、
> `openspec-apply-change`、`openspec-sync-specs`、`openspec-archive-change`。

#### ④-B WorkBuddy 挂载技能（机器级，一次性；与 DSH 并存）

WorkBuddy 没有 `customSkillDirs` 配置项，只扫描 `~/.workbuddy/skills/`（用户级）和 `<代码仓>/.workbuddy/skills/`（项目级）。
用**目录联接（junction）**把资产仓技能接进用户级目录：技能正文与模板仍留在资产仓，`git pull` 即更新，代码仓不落技能文件。

```powershell
$ASSET = 'D:\bj\central-ai-assets'
$WB    = "$env:USERPROFILE\.workbuddy\skills"
New-Item -ItemType Junction -Path "$WB\refactor-flow"         -Target "$ASSET\skills\refactor-flow"
New-Item -ItemType Junction -Path "$WB\openspec"              -Target "$ASSET\.agents\skills\openspec"
New-Item -ItemType Junction -Path "$WB\openspec-explore"      -Target "$ASSET\.agents\skills\openspec-explore"
New-Item -ItemType Junction -Path "$WB\openspec-propose"      -Target "$ASSET\.agents\skills\openspec-propose"
New-Item -ItemType Junction -Path "$WB\openspec-apply-change" -Target "$ASSET\.agents\skills\openspec-apply-change"
New-Item -ItemType Junction -Path "$WB\openspec-sync-specs"   -Target "$ASSET\.agents\skills\openspec-sync-specs"
New-Item -ItemType Junction -Path "$WB\openspec-archive-change" -Target "$ASSET\.agents\skills\openspec-archive-change"
```

> 已实测：WorkBuddy 的 Skill 加载器可识别 junction，7 个技能均可按名字加载（含 `templates/`、`references/` 附属文件）。
> 若机器策略禁用 junction，退路是在用户级目录放薄 `SKILL.md`：正文写明"读 `<ASSET>/skills/<名>/SKILL.md` 并遵循，附属文件从该目录读取"。
> **坑位**：junction 下技能 base 目录变成了 `~/.workbuddy/skills/<名>`，所以规则里凡涉及资产仓路径，一律以 OpenSpec Store `central-assets` 的 `local_path` 为准，**不要**用"base 目录上两级 = 资产仓根"推断。
> `allowed-tools` 等 DSH/Claude 系字段在 WorkBuddy 中不一定生效（不会报错，只是不约束工具选择），不必迁移。

### ⑤ 代码仓 .gitignore 确认（一次性，随仓已有则跳过）

代码仓 `.gitignore` 的 AI 工具/本地覆盖段必须包含（可按团队工具增删）：

```gitignore
# ===== 本地覆盖（过程产物不入库）=====
CLAUDE.md
openspec/*               # 目录内容全部忽略……
!openspec/config.yaml    # ……但 Store 指针必须入库，否则 clone 后定位不到资产仓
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

> ⚠️ 必须用 `openspec/*` 而不是 `openspec/`：目录被整体排除时，`!openspec/config.yaml` 例外**不生效**
> （Git 不会扫描被排除目录内的文件，"指针找不到资产仓"通常就是这个原因）。
> ⚠️ 忽略规则**只对未跟踪文件生效**：已被跟踪的 docs/sql 不受其影响（过渡期"分支冻结"即此意）。

### ⑥ 验证清单（全部通过才算搭好）

```powershell
# 1. Store 解析：root.path 应为 <ASSET>，source 为 declared（指针生效）；为 null 说明缺指针
openspec list --json
# 2. Store 健康：healthy true、metadata valid true
openspec doctor --json
# 3. 技能：DSH 会话技能目录出现上述 7 个（重启后）；WorkBuddy 会话按名字能否加载到 7 个（④-B）
# 4. 代码仓干净：git status 无过程产物噪音（含 .workbuddy/ 已被忽略）
git -C <CODE> status --short
```

---

## 4. 代码仓规范（零污染）

**允许入库**：源码、构建配置（pom 等）、应用配置、`.gitignore`（含上述排除段）、团队认可的少量说明文件。

**禁止入库**（一律走资产仓）：
| 类型 | 代码仓表现 | 去处 |
|---|---|---|
| 设计/契约/接入/测试文档 | `docs/` 被忽略（过渡期已跟踪的冻结不动） | `<ASSET>/docs/<项目>/<模块>/` |
| OpenSpec 规范与变更 | 只有 3 行指针 `openspec/config.yaml`，无 `specs/`、`changes/` | `<ASSET>/openspec/`（经指针自动） |
| DSH / 编辑器技能目录 | `.dsh/`、`.agents/`、`.codebuddy/`、`.trae/` 被忽略且保持空 | `<ASSET>/skills/`、`<ASSET>/.agents/skills/` |
| SQL 脚本 | `*.sql` 被忽略（过渡期已跟踪的冻结不动） | `<ASSET>/script/<项目>/sql/` |

**禁止动作**：
- 不在代码仓执行 `openspec init` / `openspec update`（会生成工具目录；技能更新一律在**资产仓**跑 `openspec update`）；
- 不手工往资产仓 `openspec/specs/` 写基线（只经 `openspec archive` 合入）；
- 过渡期不删改代码仓分支上已跟踪的 docs/sql 冻结副本（移除另行统一安排）。

**指针文件（常态，不是例外）**：每个代码仓根放 `openspec/config.yaml`（`store: <id>`，3 行），
`.gitignore` 用 `openspec/*` + `!openspec/config.yaml`。它是代码仓里**唯一入库的 openspec 文件**，
也是"这个仓归哪个资产库"的唯一声明处；缺它就直接报 `root: null`，不会误写进别的资产库。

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
| 发起一次改造 | 在代码仓会话里直接提需求（含"改造/重构/设计方案"），refactor-flow 接管：分析 → **批量拍板** → 定稿+装配 change → 实施 → 文档同步 → archive；**每阶段产出经你确认（G1~G6 闸口）才进下一阶段，绝不自动推进** |
| 你在哪些点确认 | 六个闸口：G1 分析稿 → G2 拍板（答复即确认）→ G3 定稿+change → G4 编译/diff → G5 文档清单 → G6 归档（不可逆）；可在当轮预授权合并后续闸口 |
| OpenSpec 命令 | 在**代码仓目录**直接跑：`openspec list` / `status --change <名>` / `validate <名>` / `archive <名> --yes`（经指针落资产仓；先 `list --json` 确认 root） |
| 看规范基线 | `openspec list --specs`、`openspec show <能力名> --type spec` |
| 改技能/模板 | 编辑 `<ASSET>/skills/...` → commit/push；队友 pull 即得 |
| 写文档 | `<ASSET>/docs/<项目>/<模块>/`（代码仓自收 docs 的仓按该仓约定） |
| 纯 OpenSpec 场景 | 说 "openspec propose / apply / archive" 或加载对应技能，不必走全流程 |

---

## 7. 常见问题排查

| 现象 | 原因与处理 |
|---|---|
| 技能目录里没有 refactor-flow / openspec 技能 | junction 未建或指向错 → 按 §3 ④-A 重建 `~/.dsh/skills/refactor-flow` 等 → **重启 DSH 会话**；（`customSkillDirs` patch 方案已弃用——id 对不上会被静默跳过） |
| `openspec list` 的 root 指向错误 / 为 null | 缺指针 → 补 `<CODE>/openspec/config.yaml`（`store: central-assets`）；代码仓残留旧 `openspec/`（含 specs、changes）会按 nearest 解析 → 只保留 config.yaml；用 `openspec doctor --json` 复验 |
| 报 openspec 版本/子命令不存在 | CLI 是 1.x → `npm install -g @fission-ai/openspec@latest`；升级后在**资产仓**跑一次 `openspec update` |
| 代码仓 `git status` 出现 `.trae/`、`.agents/` 等噪音 | 有人在代码仓跑了 `openspec init/update` → 删除该目录；技能更新一律在资产仓执行 |
| 改了技能不生效 | 项目根同名技能会**覆盖用户根**（项目根优先级更高）→ 检查代码仓是否残留 `.dsh/skills`、`.agents/skills`；junction 目标改的是资产仓原文件，改完确认读的是 junction 路径 |
| 文档改了两边不一致 | 过渡期双份 → 记住**只改资产仓**；代码仓副本是冻结快照 |
| 新机器 register 报已注册 | 注册表是机器级的 → 换机/重装后重新执行 §3 ③ 的注册命令即可 |
| WorkBuddy 里找不到 7 个技能 | 用户级 junction 未建或指向错 → 按 §3 ④-B 重建；确认 `~/.workbuddy/skills/<名>/SKILL.md` 可读；不要用项目级 `.workbuddy/skills` 往代码仓塞文件 |
| WorkBuddy 技能里写文档写错位置 | 检查是否用了"base 目录上两级 = 资产仓根"的旧推断 → 统一以 Store `local_path` 为准，代码仓冻结副本只读 |

---

## 8. 扩展

### 8.1 接入一个新代码仓

1. 该仓 `.gitignore` 加第 3 节⑤的排除段（`openspec/*` + `!openspec/config.yaml`、`.dsh/`、`.agents/` 等）；
2. 放指针：`openspec/config.yaml` 写 `store: central-assets`（多 Store 时写对应 id）；
3. 文档/SQL 按 `docs/<新项目>/<模块>/`、`script/<新项目>/sql/` 落资产仓；
4. change/specs 命名加 `<新项目>` 前缀（多项目共用一个 Store 时避免撞名）；
5. 技能无需任何配置——用户根 junction（§3 ④-A）全局生效。

### 8.2 拆第二个 Store（按需，触发条件：权限隔离 / 域独立 / 合规归档）

```powershell
# 1. 新建第二个资产仓（或复制现有结构），含 openspec/ 骨架
# 2. 注册（机器级，多一条）
openspec store register <第二个仓路径> --id <新id>
# 3. 让该域的代码仓选中它（推荐 a）：
#    a) 代码仓放 3 行指针文件 openspec/config.yaml：store: <新id>
#       （.gitignore 用 openspec/* + !openspec/config.yaml）
#    b) 每次命令带 --store <新id>（临时可用，易漏，不建议常态化）
#    c) 切换机器 defaultStore —— 已弃用：会让无指针目录的归属变得不可解释
# 4. 跨域只读引用（可选）：在主 Store 的 config.yaml 加 references: [<新id>]
```

- 技能与 docs/SQL **不随 Store 拆**（除非整域资产独立，才整体另建一套目录）；
- 拆分是增量动作，现有 Store 原地不动、零迁移。

---

## 9. 变更记录

| 日期 | 变更 |
|---|---|
| 2026-12-04 | 初版：双仓架构、机器级接线、分层与命名约定、新机器搭建手册 |
| 2026-12-04 | 增补 §3 ④-B WorkBuddy junction 挂载技能；修正 junction 下"base 目录上两级=资产仓根"失效的推断 |
| 2026-12-07 | DSH 挂载改**用户根 junction**（§3 ④-A，弃用 customSkillDirs patch——id 不匹配被静默跳过）；refactor-flow 改为 **G1~G6 逐级确认闸门**（见 `SKILL-GUIDE.md` §3） |
| 2026-12-07 | **接线改纯指针模式**：取消 `defaultStore`（§3 ③ = 注册 Store + 代码仓 3 行指针 `openspec/config.yaml`）；`.gitignore` 改 `openspec/*` + `!openspec/config.yaml`；验证期望 `source: declared`，缺指针报 `root: null`；同步修订 §1/§3/§4/§6/§7/§8 |
| 2026-12-08 | 新增一键脚本 `script/setup-pure-pointer.ps1`（`.cmd` 双击入口）：自动完成 §3 ③~⑥，幂等；实测兼容 openspec CLI 2.3.x 的 `root.source`/`root.healthy` 输出结构 |
