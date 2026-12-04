<!-- refactor-flow × OpenSpec 对接手册：阶段内嵌的精确命令与分工约定。CLI ≥2.0（本仓库已 init，根为 openspec/config.yaml）。 -->

# OpenSpec 桥接（openspec-bridge）

前置事实（对接前确认，不满足则先报告用户）：

- `openspec --version` ≥ 2.0（1.x 的 `/opsx:*` 体系已废弃，不可用）
- 仓库根已有 `openspec/config.yaml`（`openspec init` 已执行）
- **OpenSpec 技能已随 init 装入项目 `.agents/skills/`**（DSH 扫描的 project-agents 根），会话技能目录含 6 个原生技能：
  `openspec`（总入口）、`openspec-explore`（探索讨论）、`openspec-propose`（提案生成）、
  `openspec-apply-change`（实施）、`openspec-sync-specs`（delta 同步）、`openspec-archive-change`（归档）
- **分工**：工作流步骤优先**加载对应 openspec 技能**执行；本文命令用于机器校验与脚手架
  （`new change` / `validate` / `status --json` / `archive --yes` 等）。两者冲突时以 openspec 技能的指引为准。
- 产物语言与分工约定写在 `openspec/config.yaml` 的 `context`/`rules`——生成 artifact 前先读它
- `.agents/skills/.openspec-target` 记录安装目标（`dsh` 等）；若 init 时误带了不用的工具目录
  （如 `.trae/`），直接删除该目录即可，下次 `openspec update` 前用 `openspec init --tools dsh` 校正目标

## 三份产物分工（防漂移，向用户说明与写入 artifact 时都用此口径）

| 产物 | 角色 |
|---|---|
| `docs/<模块>/<名称>-design.md` | **实施期唯一事实源**（讨论、决策、接口细节，中文） |
| `openspec/changes/<name>/design.md` | **实施视图**：关键决策摘要 + 指向 docs 定稿，声明"以定稿为准"，不复制细节 |
| `openspec/specs/` | **长期行为规范基线**（Requirement/Scenario，archive 时由 delta 合入，跨需求累积） |
| 既有契约/接入文档 | **对外交付**（S5 升版；OpenSpec 不替代字段级契约） |

**口径变更三处回写**（比纯 skill 多一处机器校验）：决策登记表 + docs 定稿 + 本 change 的 `specs/` 与 `tasks.md`；archive 前必须 `validate` 通过。

## S3 尾部：装配 change（定稿全绿后自动）

```powershell
# 1. 建脚手架（name 必须 kebab-case，如 push-device-pool）
openspec new change <name> --json

# 2. 从定稿派生四件套（按 config.yaml rules；模板可用下面命令取）
openspec instructions proposal --change <name> --json   # proposal/specs/design/tasks 各取一次
#   proposal.md  ← 定稿 §1/§2 提炼 + 链接分析稿/定稿
#   specs/*.md   ← 定稿红线与行为规格 → Requirement/Scenario（只收行为，不收字段契约）
#   design.md    ← 实施视图：决策摘要 + 指向 docs 定稿
#   tasks.md     ← 定稿 §实施拆分 P1..Pn + 文档同步（§文档修订清单）+ 红线验查，全部为 checkbox

# 3. 过门校验
openspec validate <name> --json        # 必须 valid:true 才进 S4
```

纯文档/配置类改造（无行为变化）：在 change 目录 `.openspec.yaml` 加 `skip_specs: true`，否则 validate 因零 delta 失败。

## S4 实施：apply 与进度

```powershell
openspec instructions apply --change <name> --json   # 取实施指引（含项目 context）
openspec status --change <name> --json               # 任意时刻查 artifact/tasks 进度
```

- 按 `tasks.md` 逐条实施并**当场勾选**（`- [x]`）；勾选即进度，`status` 反映。
- refactor-flow S4 规则**叠加生效**：并行子代理文件集互抵/禁跑构建、红线 grep 验查、统一编译——OpenSpec 不管这些，不能省。

## S5 文档同步

- 按 docs 定稿 §文档修订清单逐份升版（对外交付优先）+ 口径 grep review。
- 这些条目在 `tasks.md` 里已有对应 checkbox，完成即勾。

## S6 收口：归档

```powershell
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

- CLI 升级：`npm install -g @fission-ai/openspec@latest` 后在仓库跑 `openspec update`（刷新 `.agents/skills/` 等指令文件）。
- 入库范围以**本仓库 `.gitignore` 现行约定为准**：`.dsh/skills/`、`.agents/skills/` 未被忽略（应提交，团队共享技能）；`openspec/` 当前被忽略——若要团队共享规范基线，需先与仓库维护者确认是否移出忽略清单（OpenSpec 的 specs 基线价值依赖入库）。
