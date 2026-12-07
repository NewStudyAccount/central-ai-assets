<!-- refactor-flow × OpenSpec 对接手册：阶段内嵌的精确命令与分工约定。CLI ≥2.0（本仓库已 init，根为 openspec/config.yaml）。 -->

# OpenSpec 桥接（openspec-bridge）

前置事实（对接前确认，不满足则先报告用户）：

- `openspec --version` ≥ 2.0（1.x 的 `/opsx:*` 体系已废弃，不可用）
- **OpenSpec 根 = 过程资产仓 Store**：代码仓根有 **3 行指针** `openspec/config.yaml`（`store: central-assets`），指向已 `store register` 的资产仓；机器上**不设 `defaultStore`**。`new change / validate / status / archive` 在代码仓目录直接执行即经指针作用于资产仓（`openspec doctor --json` 应见 `source: declared`；为 `null` 或报错说明缺指针，先补文件再干活）
- **技能源在资产仓**：`skills/`（refactor-flow）与 `.agents/skills/`（OpenSpec 6 技能）。DSH 侧经**用户根 junction** 挂载（`~/.dsh/skills/refactor-flow` → 资产仓，配置见资产仓 `SETUP.md` §3④；profile 的 `customSkillDirs` 方案已弃用——patch id 对不上会被静默跳过）；会话技能目录应含 7 个技能：
  `refactor-flow`、`openspec`（总入口）、`openspec-explore`（探索讨论）、`openspec-propose`（提案生成）、
  `openspec-apply-change`（实施）、`openspec-sync-specs`（delta 同步）、`openspec-archive-change`（归档）
- **分工**：工作流步骤优先**加载对应 openspec 技能**执行；本文命令用于机器校验与脚手架
  （`new change` / `validate` / `status --json` / `archive --yes` 等）。两者冲突时以 openspec 技能的指引为准。
- 产物语言与分工约定写在**资产仓** `openspec/config.yaml` 的 `context`/`rules`——生成 artifact 前先读它
- 零污染原则：代码仓若被 `openspec init` 生成了工具目录（`.agents/`、`.trae/`、`.codebuddy/` 等），一律清理；
  工具目标校正用 `openspec init --tools dsh` 在**资产仓**执行，不在代码仓执行

## 三份产物分工（防漂移，向用户说明与写入 artifact 时都用此口径）

| 产物 | 角色 |
|---|---|
| `docs/<项目>/<模块>/<名称>-design.md` | **实施期唯一事实源**（讨论、决策、接口细节，中文） |
| `openspec/changes/<name>/design.md` | **实施视图**：关键决策摘要 + 指向 docs 定稿，声明"以定稿为准"，不复制细节 |
| `openspec/specs/` | **长期行为规范基线**（Requirement/Scenario，archive 时由 delta 合入，跨需求累积） |
| 既有契约/接入文档 | **对外交付**（S5 升版；OpenSpec 不替代字段级契约） |

**口径变更三处回写**（比纯 skill 多一处机器校验）：决策登记表 + docs 定稿 + 本 change 的 `specs/` 与 `tasks.md`；archive 前必须 `validate` 通过。

## S3 尾部：装配 change（G2 拍板全绿后产出；产出随定稿一并交 G3 确认）

```powershell
# 1. 建脚手架（name 必须 kebab-case，如 push-device-pool）
openspec new change <name> --json

# 2. 从定稿派生四件套（按 config.yaml rules；模板可用下面命令取）
openspec instructions proposal --change <name> --json   # proposal/specs/design/tasks 各取一次
#   proposal.md  ← 定稿 §1/§2 提炼 + 链接分析稿/定稿
#   specs/*.md   ← 定稿红线与行为规格 → Requirement/Scenario（只收行为，不收字段契约）
#   design.md    ← 实施视图：决策摘要 + 指向 docs 定稿
#   tasks.md     ← 定稿 §实施拆分 P1..Pn + 文档同步（§文档修订清单）+ 红线验查，全部为 checkbox

# 3. 过门校验（valid:true 后连同定稿交 G3 确认，确认才进 S4）
openspec validate <name> --json
```

纯文档/配置类改造（无行为变化）：在 change 目录 `.openspec.yaml` 加 `skip_specs: true`，否则 validate 因零 delta 失败。

## S4 实施：apply 与进度

```powershell
openspec instructions apply --change <name> --json   # 取实施指引（含项目 context）
openspec status --change <name> --json               # 任意时刻查 artifact/tasks 进度
```

- 按 `tasks.md` 逐条实施并**当场勾选**（`- [x]`）；勾选即进度，`status` 反映。
- refactor-flow S4 规则**叠加生效**：并行子代理文件集互斥/禁跑构建、红线 grep 验查、统一编译——OpenSpec 不管这些，不能省。
- **闸口 G4**：实施完成 → 展示编译结果 + diff 摘要 + 勾选进度，获用户确认才进 S5。

## S5 文档同步

- 按 docs 定稿 §文档修订清单逐份升版（对外交付优先）+ 口径 grep review。
- 这些条目在 `tasks.md` 里已有对应 checkbox，完成即勾。
- **闸口 G5**：升版清单 + grep 结果展示后，获用户确认才进 S6。

## S6 收口：归档（**G6 确认后才执行，archive 不可逆**）

```powershell
# 0. 闸口 G6：向用户展示待归档 change（tasks 全勾、validate 结果），获明确确认
# 1. 归档前：tasks 全勾 + validate 通过
openspec validate <name> --json

# 2. 归档：delta 合入 openspec/specs/ 基线，change 移入 changes/archive/YYYY-MM-DD-<name>/
openspec archive <name> --yes

# 3. 归档后自检（可挂 pre-commit）
openspec validate --archived --json     # 校验所有已归档 change 的 tasks 全勾
```

- 归档失败（spec 合并/移动异常）CLI 自带回滚：change 留在活动路径，**不要手工挪动目录**，修完重跑。
- 收口报告里给出：合入 specs 的能力清单 + 归档路径 + 变更清单（git diff --stat）。

## 常用查询

```powershell
openspec list --json                 # 活动 change
openspec show <name> --json          # 单个 change 内容
openspec show <spec-id> --type spec --json   # 基线规范
openspec doctor --json               # 根/引用健康（只读）
```

## 升级与团队同步

- 新成员接入见**资产仓 `README.md` / `SETUP.md` §3③**（`store register` + 代码仓 3 行指针文件 + 技能挂载 junction）。
- CLI 升级：`npm install -g @fission-ai/openspec@latest` 后在**资产仓**跑 `openspec update`（刷新 `.agents/skills/` 技能文件；不要在代码仓跑，避免重新生成工具目录）。
- 入库范围：技能与文档随**资产仓** git 共享；`openspec/specs/` 基线只经 `openspec archive` 合入，不手改；代码仓保持零污染（`docs/`、`openspec/`（仅 3 行指针 `openspec/config.yaml`）、`.dsh/`、`.agents/` 均不入库）。
