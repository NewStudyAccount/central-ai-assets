# central-ai-assets（过程资产仓）

> **新机器搭建 / 双仓规范完整版 → [SETUP.md](SETUP.md)**（含架构原理、搭建命令、验证清单、排障表）。
> **技能怎么用（含其他 AI 工具接入） → [SKILL-GUIDE.md](SKILL-GUIDE.md)**（7 技能清单、两路线选择、组合流程、对话样例、FAQ）。
>
> 代码仓（如 `central-control-project`）执行"本地覆盖"策略：`docs/`、`openspec/` 等过程产物不入库。
> 本仓集中存放**三类过程资产**，供团队与各 AI 编码工具（DSH / OpenSpec）共享：

| 目录 | 内容 | 说明 |
|---|---|---|
| `skills/` | 技能（如 `refactor-flow` 改造流程） | 经**用户级 junction** 挂载（DSH `~/.dsh/skills`、WorkBuddy `~/.workbuddy/skills`），技能更新 = `git pull` |
| `.agents/skills/` | OpenSpec 工作流技能（openspec / propose / apply / archive / sync / explore） | 由 `openspec update` 在本仓内再生成，勿手改 |
| `openspec/` | **OpenSpec Store**：`specs/` 行为规范基线 + `changes/` 变更 + `config.yaml`（中文 context/rules） | 团队唯一规范事实源；各代码仓经 3 行指针 `openspec/config.yaml` 引用 |
| `docs/<项目>/<模块>/` | 设计定稿、接口契约、接入文档、测试文档（如 `central-control-project/app_push/` 14 份） | **本仓为工作副本**；各代码仓分支上的同名 docs 暂留原处（待后续从分支移除后收敛为单份） |
| `script/<项目>/sql/` | 数据库 DDL 脚本（如 `central-control-project/sql/push-ddl.sql`） | **本仓为工作副本**；代码仓分支上的同名副本暂留（同 docs 过渡期处理，`*.sql` 忽略策略的落地处） |

> **过渡期双份提示**：`docs/app_push/` 在 central-control-project 的 `feature_app_push_change_v1` 分支仍被跟踪（暂不动）。
> 过渡期**以本仓副本为准编辑**，避免两处漂移；分支侧移除另行安排。

## 新成员接入（每台开发机：注册一次 + 指针文件 + 技能挂载）

```powershell
# 1. 注册本仓为 OpenSpec Store（克隆到任意路径后执行一次）
openspec store register <本仓路径> --id central-assets

# 2. 机器上不设默认 Store（如该机器曾配过：openspec config unset defaultStore）
#    改为在每个代码仓放指针文件 <代码仓>/openspec/config.yaml：store: central-assets
#    并在代码仓 .gitignore 用 openspec/* + !openspec/config.yaml
#    （写成 openspec/ 会让 !openspec/config.yaml 例外失效）

# 3. DSH 技能挂载（用户根 junction，一次性；完整命令含 OpenSpec 6 技能见 SETUP.md §3 ④-A）
New-Item -ItemType Directory -Force "$env:USERPROFILE\.dsh\skills" | Out-Null
New-Item -ItemType Junction -Path "$env:USERPROFILE\.dsh\skills\refactor-flow" -Target "<本仓路径>\skills\refactor-flow"
# 改完重启 DSH 会话；技能目录应出现 7 个
```

> **WorkBuddy 用户**：第 3 步改为在 `~/.workbuddy/skills/` 建 7 个 junction 指向上述两个技能目录（见 `SETUP.md` §3 ④-B）；OpenSpec CLI 部分完全共用，无需额外配置。
> ⚠️ 不要再用 profile `customSkillDirs` patch 方案（id 不匹配会被 loader 静默跳过，已弃用）。

## 约定

- 代码仓保持零污染：不在代码仓提交 `docs/`、`openspec/`（仅保留 3 行指针 `openspec/config.yaml`）、`.dsh/`、`.agents/`。
- 改造流程（refactor-flow）产出的分析稿/设计定稿写入 `docs/<项目>/<模块>/`；OpenSpec change 装配与归档作用于本仓 `openspec/`。
- **改造流程逐级确认**：每阶段产出经用户确认（G1~G6 闸口）才进下一阶段，绝不自动推进（见 `SKILL-GUIDE.md` §3）。
- **多项目约定**：文档与 SQL 按 `<项目>/<模块>` 两层分目录；OpenSpec 的 specs 能力名与 changes 名**带项目前缀**（如 `central-push-device`、`central-push-device-pool`），避免多项目共用一个 Store 时撞名。
- 本仓提交规范：技能与文档随时可提；`openspec/specs/` 只经 `openspec archive` 合入，不手改基线。
