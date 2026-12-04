---
name: refactor-flow
description: 当用户提出需要"需求分析→方案决策→设计定稿→代码实施→文档同步"的代码改造/重构/新能力需求时使用（中文关键词：改造、重构、升级、设计方案、需求分析、开始实现、补充文档）。覆盖从一句需求到代码与文档落地的六阶段流程，强制批量决策收集、设计定稿自动生成、口径一致性检查；已 init OpenSpec 的仓库自动联动装配 change、按 tasks 实施并归档沉淀规范基线。适用于全仓库任意模块。
---

# 改造流程 refactor-flow

一句话：把"需求 → 分析 → 决策 → 设计定稿 → 代码实施 → 文档同步 → 收口"固化为六阶段，**设计定稿是全程唯一事实源**；阶段之间自动衔接，不等用户逐段催，口径变更当场修复不留尾巴。

## 阶段机

| 阶段 | 产出 | 过门条件 |
|---|---|---|
| **S1 需求分析** | `<docs>/<模块>/<名称>-analysis.md`（按 `templates/analysis.md`） | 需求拆为 R-x 编号；现状锚点到代码文件/方法；文末有**决策登记表**（全部"待定"） |
| **S2 决策门** | 登记表全部"已定案" | **批量**问完所有待定项（`ask_user_question` 每批 ≤4 项，多批在同一会话内连续问完）；答复后**当场**回写登记表，不等下一轮 |
| **S3 设计定稿** | `<名称>-design.md`（按 `templates/design.md`）——登记表全绿后**自动产出，不需用户要求**；随后**自动装配 OpenSpec change**（`openspec new change` 经 defaultStore 落**资产仓 Store** + 四件套派生 + `validate` 过门，见 `references/openspec-bridge.md`） | 含差异对照、详细设计、实施拆分、文档修订清单、决策记录；全文无"待定"残留；`openspec validate <name> --json` 为 `valid:true` |
| **S4 代码实施** | 代码改动，`tasks.md` 逐条勾选 | `openspec instructions apply` 取指引、按 tasks 实施；并行子代理**文件集互斥且不跑构建**；统一编译通过；**红线 grep 验查**通过 |
| **S5 文档同步** | 按定稿"文档修订清单"逐份升版（对应 `tasks.md` 条目勾选） | 统一口径 grep review，旧表述 0 残留 |
| **S6 收口** | 变更清单 + 提交说明；**`openspec archive <name> --yes`**（delta 合入 `openspec/specs/` 基线，change 归档） | `references/checklists.md` 全项通过；archive 前 `validate` 通过、tasks 全勾 |

**阶段衔接默认自动化**：
- S1→S2→S3 连续推进，中途不等用户确认（S2 的批量提问本身就是确认点）。
- S3 定稿产出后**自动装配 OpenSpec change**（不需用户要求，等同定稿的一部分）；若 defaultStore 未配置或 CLI 缺失/过旧，先报告用户并按 `references/openspec-bridge.md` 前置条件处理（资产仓 `store register` + 机器级 `defaultStore`）。
- S3→S4：仅当原始需求已含"实施/落地/改代码"意图时直接进入；否则定稿+装配完成后**问一次**"是否开始实施"（这是唯一保留的人工闸口，代码是有副作用的步骤）。
- S5 是 S4 的收尾步骤，**不单独等用户说"补充文档"**；S6 自动收口并归档。

## 硬规则

1. **S2 不过门不进 S3**；S3 定稿未产出不进 S4。用户催促时：先补定稿再实施，除非用户明说"跳过定稿直接改"。
2. **用户改口径（含反悔）→ 当场修复**：立即回写登记表/定稿，并用 grep 全库找旧表述逐处改掉，绝不留到"以后统一改"——口径漂移是本流程最常见的事故源。
3. **决策批量收集**：S1 结束时把所有待定项整理成决策登记表一次问完，避免"问一条改一圈文档、下轮再问一条"的多轮回写。
4. **并行实施**：子代理之间文件集必须互斥、禁止运行构建（`mvn`/`pnpm` 等）；构建、diff review、跨文件一致性由主会话统一做。
5. **交付优先级**：对外交付文档（接口契约、接入方文档、App 文档）先于内部文档；内部文档随实施同步。
6. **不建平行体系**：文档路径沿用仓库现有约定（如 `docs/<模块>/`）；**代码仓不收过程文档时**（`docs/` 被忽略），写入过程资产仓 `docs/<模块>/`（本技能 base 目录的上两级即资产仓根）；改造只写"增量与变更"，未提及部分维持既有设计。
7. 单一事实源：S4/S5 的一切歧义回到 `<名称>-design.md` 裁决；定稿本身有歧义才回到决策登记表补决策（补了就更新定稿，走规则 2）。
8. **OpenSpec 分工**：docs 定稿 = 实施期事实源；change 内 `design.md` = 实施视图（摘要+指路，不复制细节）；**资产仓 Store 的 `openspec/specs/`** = 长期行为规范基线（archive 沉淀）；字段级契约仍归 docs 契约文档。**口径变更三处回写**：决策登记表 + docs 定稿 + change 的 `specs/`与 `tasks.md`，archive 前 `validate` 必须通过。

## Read next

下列文件在本技能 base 目录下（`skill` 工具会报告该目录），用文件读取工具按需读取，不要枚举目录：

| 任务 | 文件 |
|---|---|
| 分析稿模板（含决策登记表） | `templates/analysis.md` |
| 设计定稿模板 | `templates/design.md` |
| 各阶段门检查、红线验查方法、口径 grep 清单、编译命令 | `references/checklists.md` |
| OpenSpec 对接（装配/apply/archive 精确命令、三份产物分工） | `references/openspec-bridge.md` |
