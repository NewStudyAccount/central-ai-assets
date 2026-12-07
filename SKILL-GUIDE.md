# 技能使用指南（refactor-flow × OpenSpec 组合）

> **分工**：`SETUP.md` = 新机器怎么搭环境；**本文件 = 搭好之后怎么用技能**；`README.md` = 三步接入速查。
> 前提：技能目录已有 7 个技能（refactor-flow + openspec×6），缺技能先看 `SETUP.md` §7 排障。

---

## 1. 技能清单与触发方式

| 技能 | 干什么 | 怎么触发（自然语言即可） |
|---|---|---|
| **refactor-flow** | 改造全流程编排：分析 → 批量决策 → 设计定稿 → 实施 → 文档同步 → 收口 | 「<一句改造需求>」含"改造/重构/升级/设计方案/需求分析/开始实现/补充文档"；或点名"用 refactor-flow" |
| **openspec** | OpenSpec 总入口：不确定从哪开始、想看整体状态 | "openspec"、"OpenSpec 里现在有什么"、"接下来该做什么" |
| **openspec-explore** | 写代码前的思考搭档：读代码、权衡方案、澄清需求 | "openspec explore"、"先帮我探讨一下这个想法" |
| **openspec-propose** | 一次生成完整提案（proposal/specs/design/tasks 四件套） | "openspec propose <想要的东西>"（**不走全流程时的快捷路线**） |
| **openspec-apply-change** | 按 change 的 tasks 逐条实施 | "openspec apply"、"开始实现任务"、"继续实施" |
| **openspec-sync-specs** | 把 delta 规范同步进基线但**不归档**（想先落规范、继续改代码时） | "openspec sync" |
| **openspec-archive-change** | 归档完成的 change：delta 合入 `openspec/specs/` 基线 | "openspec archive" |

> 所有 openspec 命令在**代码仓目录**执行即可，经代码仓指针文件（`openspec/config.yaml`，3 行）自动读写资产仓（见 SETUP.md §3③）。

---

## 2. 两条路线怎么选

```
路线 A（推荐）：refactor-flow 六阶段，OpenSpec 作为其中的"规范与任务层"嵌入
  适用：需求需要方案讨论 / 有多项待决策 / 要动代码+文档 / 团队要留完整痕迹

路线 B（轻量）：直接 openspec-propose → apply → archive
  适用：改动小、方案已明确、只想快速留一份规范+任务清单，不需要分析稿与决策门
```

两条路线最终都落在同一个资产仓 Store：A 的 change 由 refactor-flow 在 S3 装配，B 的由 propose 生成——**殊途同归，基线只有一份**。

---

## 3. 路线 A：组合流程对照（谁在哪一步干什么）

| 阶段 | refactor-flow 做什么 | OpenSpec 动作 | **你确认（闸口）** |
|---|---|---|---|
| S1 需求分析 | 产出 `analysis.md`（现状锚点到代码、方案对比、文末**决策登记表**） | — | **G1** 确认分析稿摘要 |
| S2 决策门 | 把所有待定项**一次性**列出（每批 ≤4） | — | **G2** 批量拍板（答复即确认，末轮复述"全绿"） |
| S3 定稿+装配 | 登记表全绿 → 产出 `design.md`（不等你开口） | `new change` + 四件套从定稿派生 + `validate` 过门 | **G3** 确认定稿 + change 四件套 |
| S4 代码实施 | 并行子代理、红线 grep 验查、统一编译 | `instructions apply` 取指引、按 `tasks.md` 逐条**勾选**、`status` 看进度 | **G4** 确认编译结果 + diff 摘要 |
| S5 文档同步 | 按定稿"文档修订清单"逐份升版 + 口径 grep review | 对应 tasks 条目勾选 | **G5** 确认升版清单 + grep 结果 |
| S6 收口 | 变更清单 + 提交说明 | `archive --yes` → delta 合入 specs 基线 | **G6** 确认归档（不可逆）后才执行 |

**每个阶段产出都要你点头才进下一阶段（G1~G6 六个闸口，技能绝不自动推进）。**
你可在一条消息里预授权后续闸口（如"定稿后直接做完再给我看"），视为当轮主动确认、仅当轮有效。

---

## 4. 典型对话样例

**① 完整改造（最常见）**
```
你：给消息中心加一个撤回功能，需要改后端和文档
AI：→ 产出分析稿 + 决策登记表，展示摘要（G1）
你：可以（进入拍板）
AI：→ 一次性问你 3 个问题
你：（拍板；末轮 AI 复述"登记表全绿"——G2）
AI：→ 产出设计定稿 + 装配 OpenSpec change，展示产出（G3）
你：确认，开始实施
AI：→ 按 tasks 实施、勾选、编译 → 展示 diff 摘要（G4）
你：可以
AI：→ 文档升版 + 口径 grep → 展示清单（G5）
你：可以
AI：→ 展示待归档 change（G6）
你：归档
AI：→ archive → specs 基线更新，给出变更清单
```
> 想少点几次？在任一闸口回一句"后面连续做完再给我看"即可预授权（当轮有效）。

**② 只讨论方案，不动代码**
```
你：openspec explore，我想在推送里加个按标签群发，先聊聊怎么设计
AI：读现有代码 → 权衡方案 → 产出讨论结论（不生成 change，随时可停）
```

**③ 方案已明确，走轻量路线**
```
你：openspec propose add-tag-broadcast，需求是……（三句话）
AI：一次生成 proposal/specs/design/tasks → 你 review → openspec apply
```

**④ 查进度 / 收尾**
```
你：openspec 里 central-push-xxx 进展如何     → status/tasks 勾选情况
你：都做完了，归档                            → archive → specs 基线更新
```

---

## 5. 硬规则（技能会自己守，你知道即可）

1. **逐级闸口 G1~G6**：上一阶段产出未获你确认不进下一阶段（含装配、实施、文档、归档）——催也没用，除非你当轮明说跳过或预授权（仅当轮有效）。
2. **口径变更（包括你中途反悔）→ 三处当场回写**：决策登记表 + docs 定稿 + change 的 specs/tasks，不留尾巴。
3. **`openspec/specs/` 基线只经 archive 合入，不手改**；代码仓**禁止**跑 `openspec init/update`（技能更新在资产仓跑）。
4. 文档写资产仓 `docs/<项目>/<模块>/`（代码仓自收 docs 的按该仓约定）；过渡期代码仓分支副本冻结，**编辑只改资产仓**。
5. 并行子代理文件集互斥、子代理不跑构建——编译与 diff review 由主会话统一做。
6. 技能指引冲突时：**openspec 技能的指引 > 桥接文档（openspec-bridge.md）里的命令参考**。

---

## 6. 在其他 AI 工具中使用（Claude Code / Codex / Cursor / Trae…）

**哪些部分与工具无关（直接可用）**：
- 双仓架构、`.gitignore` 排除、`docs/<项目>/<模块>` 分层、SQL 分层——纯 git/文件系统约定；
- OpenSpec Store 机制——`store register` 是**机器级 CLI 状态**（注册表在 `%LOCALAPPDATA%`），代码仓归属由 3 行指针 `openspec/config.yaml` 声明；任何能跑 shell 的工具都自动生效；
- `openspec/` 里的中文 `config.yaml`（context/rules）——所有工具生成 artifact 时共享同一套约定。

**需要按工具适配的两件事**：

| 项 | 做法 |
|---|---|
| OpenSpec 官方 6 技能 | 在**资产仓**执行 `openspec init --tools <工具id>`（或 `openspec update`），它会把技能装到该工具的约定目录（Claude→`.claude/skills/`、Codex/AGENTS 系→`.agents/skills/`、Trae→`.trae/skills/`…，完整列表见 OpenSpec 文档 Supported Tools）；**不要在代码仓执行**（零污染） |
| refactor-flow 技能 | 标准 SKILL.md 格式（YAML frontmatter `name/description` + Markdown 正文 + 附属模板），复制或软链 `资产仓/skills/refactor-flow` 到该工具的技能目录即可；**没有技能机制的工具**，直接提示它「读 `<资产仓>/skills/refactor-flow/SKILL.md` 并遵循执行」，附 `templates/`、`references/` 按其内表读取 |
| WorkBuddy（推荐挂载法） | 无 `customSkillDirs`；在 `~/.workbuddy/skills/` 为 7 个技能建 junction 指向资产仓（命令见 `SETUP.md` §3 ④-B）。`git pull` 即更新，代码仓零文件；WorkBuddy 的 Skill 加载器已验证可识别 junction |

常见工具的技能挂载点（与 OpenSpec 的安装目标一致）：

| 工具 | 项目级技能目录 |
|---|---|
| DSH | 用户根 junction：`~/.dsh/skills/refactor-flow` → 资产仓（`SETUP.md` §3④-A；profile `customSkillDirs` patch 方案已弃用，id 对不上会被静默跳过）；OpenSpec 技能在用户根 `~/.agents/skills/`（`openspec update` 生成）。项目级留空（零污染） |
| WorkBuddy | `~/.workbuddy/skills/`（用户级，本方案用 junction 指资产仓）；`<代码仓>/.workbuddy/skills/` 为项目级，本方案**不用**以免污染代码仓 |
| Claude Code | `.claude/skills/` |
| Codex / AGENTS 兼容系 | `.agents/skills/` |
| Trae / CodeBuddy / 其他 | 各自目录（`openspec init --tools <id>` 会告知） |

> 混用多工具时的口径：**规范、文档、技能的权威永远在资产仓**，各工具的项目级目录只是"读取窗口"——谁装谁负责保持零污染（装完确认 `.gitignore` 覆盖）。

---

## 7. FAQ

| 问题 | 答案 |
|---|---|
| 技能目录里没有这 7 个技能 | 按 `SETUP.md` §7 第一行排障（cordis.patch.yml 拼写 → 重启会话） |
| 我只想聊方案，不想走全流程 | 直接说（如"先探讨"），或点名 `openspec-explore`；refactor-flow 停在 S1/S2 不强制推进 |
| 可以跳过设计文档直接改代码吗 | 可以，但要**你明说**"跳过定稿"；默认坚持先定稿（防口径漂移） |
| 一个需求做到一半换主意了 | 正常：当场回写登记表/定稿/change 三处 + grep 清旧口径——技能硬规则 2 |
| 想调整流程本身（改模板、加阶段） | 编辑资产仓 `skills/refactor-flow/` 下文件 → commit/push，全局生效 |
| 多个技能同时匹配怎么办 | 按会话技能目录的匹配结果走；OpenSpec 操作类需求优先加载对应 `openspec-*` 技能 |

---

## 8. 变更记录

| 日期 | 变更 |
|---|---|
| 2026-12-04 | 初版：7 技能清单、两路线选择、组合流程对照、对话样例、硬规则、跨工具使用、FAQ |
| 2026-12-04 | 增补 WorkBuddy 挂载法（用户级 junction）与技能规则路径口径修正 |
