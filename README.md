# central-ai-assets（过程资产仓）

> 代码仓（如 `central-control-project`）执行"本地覆盖"策略：`docs/`、`openspec/` 等过程产物不入库。
> 本仓集中存放**三类过程资产**，供团队与各 AI 编码工具（DSH / OpenSpec）共享：

| 目录 | 内容 | 说明 |
|---|---|---|
| `skills/` | DSH 技能（如 `refactor-flow` 改造流程） | 经 DSH `customSkillDirs` 挂载，技能更新 = `git pull` |
| `.agents/skills/` | OpenSpec 工作流技能（openspec / propose / apply / archive / sync / explore） | 由 `openspec update` 在本仓内再生成，勿手改 |
| `openspec/` | **OpenSpec Store**：`specs/` 行为规范基线 + `changes/` 变更 + `config.yaml`（中文 context/rules） | 团队唯一规范事实源；主代码仓经 `defaultStore` 引用，自身零文件 |

> **文档（docs/）不在此仓**：各代码仓的 `docs/<模块>/` 按该仓自身分支策略管理
> （如 central-control-project 的 `feature_app_push_change_v1` 分支跟踪 `docs/app_push/`）。
> 本仓仅在代码仓明确"不收过程文档"时承接其 docs——按需再启用，避免两处副本漂移。

## 新成员接入（每台开发机两条 + 一处配置）

```powershell
# 1. 注册本仓为 OpenSpec Store（克隆到任意路径后执行一次）
openspec store register <本仓路径> --id central-assets --yes --json

# 2. 机器级默认 Store（此后在任何代码仓跑 openspec 命令都作用于本仓，代码仓零文件）
openspec config set defaultStore central-assets
```

```yaml
# 3. DSH profile 补丁（~/.dsh/profiles/<profile>/cordis.patch.yml）挂载技能，追加一段：
- id: skill-filesystem
  name: "@deepseek-ai/dsh-skill-filesystem"
  config:
    customSkillDirs:
      - <本仓路径>/skills
      - <本仓路径>/.agents/skills
```

## 约定

- 代码仓保持零污染：不在代码仓提交 `docs/`、`openspec/`、`.dsh/`、`.agents/`。
- 改造流程（refactor-flow）产出的分析稿/设计定稿写入 `docs/<模块>/`；OpenSpec change 装配与归档作用于本仓 `openspec/`。
- 本仓提交规范：技能与文档随时可提；`openspec/specs/` 只经 `openspec archive` 合入，不手改基线。
