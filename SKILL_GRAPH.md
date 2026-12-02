<a id="top"></a>
# SKILL GRAPH — 本机技能索引（人机共读）

> **最后更新**：2026-12-02
> **技能总数**：**621** 个唯一技能（磁盘 624 个 `SKILL.md`）
> **来源**：项目内 · OMP 内置 · 用户级 `~/.agents/skills` · OpenCode `~/.config/opencode/skills`
> **用法**：先看「快速查找」或「分类目录」，再打开对应 `SKILL.md`；**不要整篇通读**
> **维护**：本文件只做索引，不复制技能正文；技能增删后按同一规则重新生成

---

## 目录

| 区块 | 内容 | 直达 |
| --- | --- | --- |
| 1 | 覆盖范围与来源 | [跳转](#coverage) |
| 2 | 快速查找（按任务） | [跳转](#quick) |
| 3 | 分类目录 | [跳转](#categories) |
| 4 | 去重记录 | [跳转](#dedupe) |
| 5 | 来源与路径 | [跳转](#sources) |
| 6 | 维护规则 | [跳转](#maintain) |

### 分类直达

| 分类 | 数量 | 直达 | 分类 | 数量 | 直达 |
| --- | ---: | --- | --- | ---: | --- |
| 思维与规划 | 41 | [跳转](#c-plan) | 研究与检索 | 45 | [跳转](#c-research) |
| 编码与重构 | 19 | [跳转](#c-impl) | 生物与组学 | 50 | [跳转](#c-bio) |
| 调试、测试与审查 | 28 | [跳转](#c-debug) | 分子、药物与临床 | 51 | [跳转](#c-mol) |
| Git 与交付 | 12 | [跳转](#c-git) | 商业与运营 | 27 | [跳转](#c-business) |
| 前端与设计 | 27 | [跳转](#c-frontend) | 自动化与集成 | 42 | [跳转](#c-automation) |
| 写作与文档 | 21 | [跳转](#c-writing) | 浏览器与桌面工具 | 17 | [跳转](#c-browser) |
| 文档处理与演示 | 54 | [跳转](#c-docs) | CLI 工具集 | 75 | [跳转](#c-cli) |
| 视觉、图像与多媒体 | 32 | [跳转](#c-visual) | 部署与基础设施 | 11 | [跳转](#c-infra) |
| 数据与分析 | 31 | [跳转](#c-data) | 安全与合规 | 8 | [跳转](#c-security) |
| AI 与智能体 | 26 | [跳转](#c-ai) | 其他 | 4 | [跳转](#c-other) |

<a id="coverage"></a>
## 1. 覆盖范围与来源

| 来源 | 根目录 | `SKILL.md` | 去重后 |
| --- | --- | ---: | ---: |
| 项目内 | 当前仓库 | 0 | 0 |
| 内置 | `~/.omp/plugins/node_modules/superpowers/skills` | 15 | 15 |
| 用户 | `~/.agents/skills` | 588 | 585 |
| 配置 | `~/.config/opencode/skills` | 21 | 21 |
| **合计** |  | **624** | **621** |

- 项目内没有 `SKILL.md`，`~/.omp/agent/skills` 也为空，所以没有项目级或 agent-local 技能。
- “内置”指 OMP 的 `superpowers` 插件；“用户”指 `~/.agents/skills`；“配置”指 OpenCode 全局技能。

<a id="quick"></a>
## 2. 快速查找（按任务）

> 技能链是推荐顺序，不是硬依赖；先加载第一个，按任务需要再加载后续。

| 我要做什么 | 推荐技能链 | 说明 |
| --- | --- | --- |
| 规划新功能 | `brainstorming` → `writing-plans` → `planning-and-task-breakdown` → `implement` | 先问清，再拆，再落地 |
| 修复 bug | `systematic-debugging` → `diagnosing-bugs` → `tdd` → `verification-before-completion` | 先根因，再测试，再验证 |
| 代码审查 | `code-review` → `code-review-and-quality` → `requesting-code-review` → `check` | 标准与规格双轴 |
| Git / 提交 | `git-workflow-and-versioning` → `create-pull-request` → `finishing-a-development-branch` | 原子提交与收尾 |
| 测试 / QA | `tdd` → `test-driven-development` → `webapp-testing` → `verification-before-completion` | 从单测到端到端 |
| UI 设计 | `design-ux-engineer` → `ui` → `frontend-ui-engineering` → `impeccable` | 从方向到生产 UI |
| 动效 | `animate` → `choreograph` → `animation-performance` → `review-animations` | 设计、编排、性能、审查 |
| 浏览器验证 | `browser-harness` → `browser-testing-with-devtools` → `webapp-testing` | 真实浏览器与 DevTools |
| 性能优化 | `performance-optimization` → `web-performance-audit` → `debug-optimize-lcp` | 先测量再优化 |
| 安全审计 | `security-and-hardening` → `contract-review` → `iso-standards-readiness` | 代码、合同与合规 |
| 部署上线 | `ci-cd-and-automation` → `shipping-and-launch` → `deploy-to-vercel` | 流水线与发布 |
| 深度研究 | `deep-research` → `super-deep-research` → `academic-search` → `literature-review` | 多源、可审计 |
| 学术写作 | `nature-writing` → `nature-polishing` → `nature-response` | 写作、润色、回复 |
| 数据处理 | `data-analysis` → `polars` → `matplotlib` → `seaborn` | 分析到图表 |
| 单细胞 | `scanpy` → `anndata` → `scvi-tools` → `scvelo` | scRNA-seq 全流程 |
| 分子 / 药物 | `rdkit` → `datamol` → `deepchem` → `pytdc` | 分子表示到 ADMET |
| 蛋白质 | `esm` → `tamarind` → `diffdock` | 序列、结构、对接 |
| 量子计算 | `qiskit` → `cirq` → `pennylane` → `qutip` | 按硬件与任务选框架 |
| 文档处理 | `pdf-extraction` → `pdf-to-docx` → `docx-manipulation` → `xlsx-manipulation` | PDF 到 Office |
| 演示文稿 | `ai-slides` → `html-slides` → `pptx-manipulation` | 从大纲到 PPT |
| 自动化集成 | `n8n-workflow` → `Webhook Automation` → `crm-automation` | 跨系统流程 |
| CLI 封装 | `cli-anything` → `cli-hub-meta-skill` | 为 GUI 建命令行 |

<a id="categories"></a>
## 3. 分类目录

<a id="c-plan"></a>
### 3.1 思维与规划（41）

> 把模糊需求变成方案、规格、任务或决策。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `brainstorming` | 内置 | 任何创作、功能、组件或行为改动开工前的需求与方案探索 | 任何创作开工前 |
| `chief-of-staff` | 用户 | 协调多个子代理推进一个长期目标 | 需要多子代理推进长期目标时 |
| `consciousness-council` | 用户 | 多视角心智议会审议 | "不同专家怎么看"、"多角度分析" |
| `design-control-loop` | 用户 | 设计 agent 控制回路（传感器、控制器、执行器） | 搭 agent 循环时 |
| `doubt-driven-development` | 用户 | 关键决策前做全新上下文的对抗式评审 | 关键决策前 |
| `executing-plans` | 内置 | 在当前会话内自己当执行者落地实施计划时使用（含无子代理可用的情况）。 | 在当前会话内自己当执行者落地实施计划时 |
| `grill-me` | 用户 | 单人或无文档场景压力测试 | "审问我的计划" |
| `grill-with-docs` | 用户 | 带文档压力测试 | "对照文档审问" |
| `grilling` | 用户 | 压力测试计划/决策 | "压力测试"、"审问一下"、"挑战我的方案" |
| `handoff` | 用户 | 会话交接文档 | "交接"、"保存进度" |
| `idea-refine` | 用户 | 细化原始想法 | "我有个想法"、"帮我细化一下"、"还不确定" |
| `interview-me` | 用户 | 通过连续单问挖掘用户真正想要的东西（而非其自以为想要的）。 | 需求模糊或用户要求访谈时 |
| `learn` | 用户 | 六阶段研究工作流 | "学习一下"、"深入研究" |
| `loop-me` | 用户 | 工作流规格审问 | "审问这个规格" |
| `office-hours`（目录 `gstack/office-hours`） | 配置 | 在开工前评估想法是否值得做，判断产品、商业与范围 | 只有想法、还没决定是否要做时 |
| `openspec` | 用户 | OpenSpec 变更工作流入口 | 开始、继续或归档 OpenSpec 变更时 |
| `openspec-apply-change` | 用户 | 按 OpenSpec 变更的任务清单落地实现：开始、继续或逐项完成。 | 需要该 OpenSpec 步骤时 |
| `openspec-archive-change` | 用户 | 实现完成后归档已完成的 OpenSpec 变更。 | 需要该 OpenSpec 步骤时 |
| `openspec-bulk-archive-change` | 用户 | 一次归档多个已完成的 OpenSpec 变更。 | 需要该 OpenSpec 步骤时 |
| `openspec-continue-change` | 用户 | 继续 OpenSpec 变更：创建下一个工件并推进流程。 | 需要该 OpenSpec 步骤时 |
| `openspec-explore` | 用户 | 以思考伙伴方式探索问题、调查现状、厘清需求（变更前或变更中）。 | 需要该 OpenSpec 步骤时 |
| `openspec-ff-change` | 用户 | 快速生成实现所需的全部 OpenSpec 工件，不逐个确认。 | 需要该 OpenSpec 步骤时 |
| `openspec-new-change` | 用户 | 新建 OpenSpec 变更：按工件工作流逐步推进功能、修复或改造。 | 需要该 OpenSpec 步骤时 |
| `openspec-onboard` | 用户 | 引导式入门：带旁白完整走一遍 OpenSpec 工作流（含真实代码）。 | 需要该 OpenSpec 步骤时 |
| `openspec-propose` | 用户 | 一步生成完整 OpenSpec 提案：设计、规格与任务齐备。 | 需要该 OpenSpec 步骤时 |
| `openspec-sync-specs` | 用户 | 把变更的 delta specs 同步进主规格（不归档变更）。 | 需要该 OpenSpec 步骤时 |
| `openspec-update-change` | 用户 | 修订变更的规划工件并保持彼此一致（不改代码）。 | 需要该 OpenSpec 步骤时 |
| `openspec-verify-change` | 用户 | 归档前校验实现与变更工件一致、完整、正确。 | 需要该 OpenSpec 步骤时 |
| `plan-design-review`（目录 `gstack/plan-design-review`） | 配置 | 以设计师视角评审计划并逐维度打分 | 评审设计方案时 |
| `planning-and-task-breakdown` | 用户 | 把大任务拆成可执行步骤 | "帮我拆任务"、"这个怎么做"、"太大了不知道从哪开始" |
| `retro` | 用户 | 以**用户级**为准 | 用户级、opencode |
| `software-engineering-laws-and-philosophy` | 配置 | 软件工程法则 | "工程法则"、"组织瓶颈" |
| `spec-driven-development` | 用户 | 编码前写规格说明 | "写个规格"、"先定义清楚再做" |
| `think` | 用户 | 把模糊想法变成可执行计划 | "怎么设计"、"用什么方案"、"值不值得做"、"给个方案" |
| `to-spec` | 用户 | 把对话变成规格说明 | "把刚才讨论的变成 spec" |
| `to-tickets` | 用户 | 把计划拆成 tickets | "把这些变成 tickets" |
| `using-superpowers` | 内置 | 会话开始时用：规定任何回应（含追问）之前先定位并加载相关技能。 | 会话开始时 |
| `wayfinder` | 用户 | 把大项目分解为 issue 追踪 | "这个项目要做很久"、"帮我规划路线图" |
| `wizard` | 用户 | 生成交互式 bash 向导，带人类完成只有人能做的步骤（凭据/CI/迁移） | 安装向导、凭据配置、交互脚本 |
| `write-plan` | 配置 | 写证据锚定的实施方案：先分类、量事实、区分已验证与未验证并逐步行验证 | 实施计划、证据锚定、决策台账 |
| `writing-plans` | 内置 | 手里已有需求或多步任务规格、尚未动代码时，先写实施计划。 | 手里已有需求或多步任务规格、尚未动代码时 |

<a id="c-impl"></a>
### 3.2 编码与重构（19）

> 实现、简化、迁移与代码库设计。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `api-and-interface-design` | 用户 | API 设计指南 | "设计 API"、"接口定义" |
| `code-simplification` | 用户 | 简化代码提高清晰度 | "这段代码太复杂"、"简化一下" |
| `codebase-design` | 用户 | 设计深层模块接口 | "这个模块怎么设计"、"接口怎么定义" |
| `constraint-driven-development` | 用户 | 把项目质量标准写成 CONSTRAINTS.md 并阻止降门槛 | 需要固化质量标准时 |
| `deprecation-and-migration` | 用户 | 管理废弃和迁移 | "要废弃这个 API"、"迁移旧代码" |
| `dispatching-parallel-agents` | 内置 | 把 2 个以上互不依赖的任务分派给并行子代理 | 有 2+ 独立任务时 |
| `domain-modeling` | 用户 | 构建/优化领域模型 | "领域模型"、"DDD"、"业务对象" |
| `get-available-resources` | 用户 | 系统资源检测 | "检查资源"、"有多少内存" |
| `implement` | 用户 | 基于 spec/tickets 实现功能 | "按这个 spec 实现"、"做这个功能" |
| `implement-spec` | 用户 | 把 spec/tickets 落成代码 | 有 spec/tickets 要落地时 |
| `improve-codebase-architecture` | 用户 | 架构改进报告 | "架构改进"、"代码库体检" |
| `incremental-implementation` | 用户 | 增量交付变更 | "这个改动很大"、"分步来做" |
| `migrate-to-shoehorn` | 用户 | 迁移测试文件到 shoehorn | "测试迁移"、"shoenhorn" |
| `scaffold-exercises` | 用户 | 创建练习脚手架 | "做练习"、"创建练习" |
| `setup-pre-commit` | 用户 | 配置 Husky pre-commit、lint-staged 与提交前检查 | 加提交钩子时 |
| `setup-ts-deep-modules` | 用户 | 在 TypeScript 仓库接入 dependency-cruiser 深模块 | TS 仓库需要深模块时 |
| `source-driven-development` | 用户 | 实现决策先查官方文档而非凭记忆 | 需要查证官方文档时 |
| `subagent-driven-development` | 内置 | 用子代理执行含独立任务的实施计划 | 用子代理执行计划时 |
| `write-swift` | 用户 | 现代 Swift 写法：值类型、Swift 6 并发、协议/泛型、API、性能、测试 | 写或审 Swift 时 |

<a id="c-debug"></a>
### 3.3 调试、测试与审查（28）

> 定位根因、设计测试、审查质量。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `archify-pr` | 用户 | 用架构、流程、时序或 ER 图解释分支、diff 与 PR/MR | PR 有架构变更时 |
| `archify-review` | 用户 | 从价值成本影响评估issue与PR | issue审查、PR审查、代码评估、价值成本 |
| `browser-testing-with-devtools` | 用户 | Chrome DevTools 真实浏览器测试 | "浏览器测试"、"DevTools" |
| `check` | 用户 | 代码差异/PR/发布就绪审查 | "审查一下"、"看看代码"、"合并前检查" |
| `code-review` | 用户 | 沿标准/规格两轴审查 | "代码审查"、"PR 审查"、"review since X" |
| `code-review-and-quality` | 用户 | 多轴代码审查 | "深度审查"、"质量审查" |
| `debug-optimize-lcp` | 用户 | LCP 优化调试 | "LCP 优化"、"加载慢" |
| `debugging-and-error-recovery` | 用户 | 系统性根因调试 | "调试指南"、"构建失败" |
| `diagnosing-bugs` | 用户 | 硬 bug 和性能回归诊断循环 | "这个 bug 很难查"、"偶发的" |
| `diagnosing-superpowers` | 内置 | 复盘 superpowers 会话的重复劳动、计划忽略与技能未触发 | superpowers 会话出问题时 |
| `health` | 用户 | 工程健康审计 | "项目健康吗"、"审计 agent 配置" |
| `hunt` | 用户 | 找到根因再修复 | "报错了"、"崩溃了"、"不工作"、"以前是好的" |
| `memory-leak-debugging` | 用户 | JS/Node.js 内存泄漏 | "内存泄漏"、"OOM"、"内存一直涨" |
| `performance-optimization` | 用户 | 应用性能优化 | "优化性能"、"太慢了"、"N+1" |
| `qa` | 用户 | 以**用户级**为准 | 用户级、opencode |
| `rea-analysis-optimization` | 用户 | 优化 REA provider 与分析工作流的上下文、延迟、CPU、内存 | 分析性能瓶颈时 |
| `rea-ci-tests-audit` | 用户 | 审计 REA CI 与测试套件的正确性、fixture 漂移、假通过和性能 | 调查测试套件或 CI 效率时 |
| `receiving-code-review` | 内置 | 收到审查意见后先技术论证再修改 | 收到审查意见后 |
| `requesting-code-review` | 内置 | 完成任务、实现大功能或合入前请求审查 | 合入前 |
| `slack-qa-investigate` | 用户 | 仓库问题只读调查 | "查一下这个仓库"、"研究后回答" |
| `systematic-debugging` | 内置 | 遇到 bug、测试失败或异常行为时的系统排查流程 | 提出修复前 |
| `tdd` | 用户 | 测试驱动开发 | "TDD"、"测试先行"、"红绿重构" |
| `test-driven-development` | 内置 | 写实现代码前先写失败测试，按红-绿-重构循环 | 实现功能或修 bug 前 |
| `troubleshooting` | 用户 | Chrome DevTools 连接排查 | "连不上"、"页面打不开" |
| `verification-before-completion` | 内置 | 声称完成、修好或通过前运行验证命令并核对输出 | 声称完成前 |
| `verify-openspec-docs` | 用户 | 用全新上下文子代理重跑命令、核对 OpenSpec 文档事实。 | 核对 OpenSpec 文档事实时 |
| `web-performance-audit` | 用户 | Web 性能审计 | "性能审计"、"加载慢" |
| `webapp-testing` | 用户 | 本地 Web 应用测试 | "测试网站"、"本地页面" |

<a id="c-git"></a>
### 3.4 Git 与交付（12）

> 分支、提交、PR、发布与收尾。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `create-pull-request` | 用户 | 创建 GitHub PR | "创建 PR" |
| `finishing-a-development-branch` | 内置 | 实现完成且测试通过后决定分支如何收尾合入 | 分支收尾时 |
| `git-workflow-and-versioning` | 用户 | 结构化 git 工作流 | "提交"、"版本"、"分支" |
| `github-bug-report-triage` | 用户 | 分类 GitHub bug 报告 | "分类 bug" |
| `github-issue-dedupe` | 用户 | 检测重复 GitHub issue | "有没有重复" |
| `pr` | 用户 | 撰写 PR 描述正文 | 写 PR 描述时 |
| `primer-design` | 用户 | 用 Primer3 设计与审计 PCR/RT-qPCR 引物并做参考脱靶搜索 | 引物设计、Primer3、RT-qPCR |
| `problem-report` | 配置 | 以代码锚定的证据诊断问题并分轮盘问 | 需要问题报告时 |
| `prototype` | 用户 | 构建一次性原型回答设计问题 | "先做个原型试试"、"这样交互对吗" |
| `rea-changelog-update` | 用户 | 更新 REA changelog 并核对 GitHub 发布说明 | 发布 REA 版本时 |
| `release-openspec` | 用户 | 发布 OpenSpec：审计合并、changeset、发布 PR 与 beta/stable | 发布 OpenSpec 时 |
| `using-git-worktrees` | 内置 | 需要与当前工作区隔离时建立 git worktree | 需要隔离工作区时 |

<a id="c-frontend"></a>
### 3.5 前端与设计（27）

> UI、交互、设计系统、可访问性与移动端。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `a11y-debugging` | 用户 | 无障碍调试 | "a11y 调试" |
| `accessibility-engineering` | 用户 | 审计并修复 WCAG 2.2 AA 无障碍问题 | 做无障碍审计时 |
| `apple-design` | 用户 | Apple 风格界面与流体动效 | 做手势、弹性或转场时 |
| `ask-sonner` | 用户 | Sonner React Toast 的安装、调用、样式、定位与主题 | 用 Sonner 时 |
| `break-ui` | 用户 | 用最坏数据压测 UI 布局 | 测边界数据时 |
| `design-taste-frontend` | 用户 | 反模板化前端设计 | "设计着陆页"、"重设计" |
| `design-ux-engineer` | 配置 | 产品/UX 设计、可运行原型、设计系统与跨端界面 | 做 UX 时 |
| `draw-ui` | 用户 | 设计 App、后台、游戏界面与完整落地页并产出 UI 设计稿；也可把设计稿或截图还原为 HTML/CSS。 | 需要 UI 设计稿或截图还原时 |
| `emil-design-eng` | 用户 | Emil Kowalski 设计哲学 | "精致"、"细节控" |
| `frontend-ui-engineering` | 用户 | 生产级 UI 工程 | "前端工程"、"组件设计" |
| `gestures` | 用户 | 拖拽、滑动、Sheet 手势交互 | 做手势交互时 |
| `impeccable` | 用户 | 界面设计的重塑、评审、审计与打磨流程 | 需要系统改进 UI 时 |
| `learn-taste` | 用户 | 把设计修正沉淀为 DESIGN.md、技能或 lint 规则 | 设计反馈要固化时 |
| `mobile-native` | 用户 | 让 Web App 在手机上更像原生应用 | 移动端体验不原生时 |
| `motion-spec` | 配置 | 把模糊动效诉求写成时长、曲线、编排与降级规格 | 需要动效规格时 |
| `narrow-react-prop-types` | 用户 | 收窄 React 组件 prop 类型以匹配实际代码路径 | 类型过宽时 |
| `nextflow` | 用户 | Nextflow 数据管道 | "生物信息学管道"、"nf-core" |
| `oil-ui` | 用户 | 网站、应用、仪表盘与组件的界面设计、改进与评审 | 做 UI 设计或评审时 |
| `pick-ui-library` | 用户 | 为前端任务选择 UI 库（基础组件、Toast、抽屉、命令菜单、图表等） | 需要选型前端组件库时 |
| `ui` | 用户 | 生产级 UI 构建 | "做页面"、"做组件"、"不好看" |
| `vercel-composition-patterns` | 用户 | React 组合模式 | "组件设计"、"组件 API" |
| `vercel-optimize` | 用户 | Vercel 成本/性能优化 | "Vercel 太贵了"、"成本优化" |
| `vercel-react-best-practices` | 用户 | React/Next.js 最佳实践 | "React 最佳实践" |
| `vercel-react-native-skills` | 用户 | React Native/Expo 组件、动画与性能 | 做 React Native/Expo 时 |
| `vercel-react-view-transitions` | 用户 | React/Next.js View Transition 页面转场 | 做页面转场时 |
| `web-accessibility-audit` | 用户 | WCAG 无障碍审计 | "无障碍审查"、"a11y" |
| `web-design-guidelines` | 用户 | Web 设计指南审查 | "设计指南"、"审查 UI" |

<a id="c-writing"></a>
### 3.6 写作与文档（21）

> 写、改、译、学术写作与文档更新。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `Changelog Generator`（目录 `changelog-generator`） | 用户 | 从提交或功能列表生成发布说明 | 写 changelog 时 |
| `docs-update` | 用户 | 代码变更后更新文档 | "更新文档" |
| `documentation-and-adrs` | 用户 | 记录决策和文档 | "记录决策"、"ADR" |
| `doko-translate` | 配置 | 网页翻译 | "翻译网页" |
| `draft-openspec-docs` | 用户 | 协作起草 OpenSpec 文档页 | 起草 OpenSpec 文档时 |
| `markdown-mermaid-writing` | 用户 | Markdown + Mermaid 写作 | "写 Markdown"、"画 Mermaid" |
| `meeting-notes` | 用户 | 整理会议纪要 | 开会时 |
| `nature-polishing` | 用户 | 润色/重构/翻译为简洁 Nature 风格英文，保留事实与引用意图；排版修复 | 学术散文润色 |
| `nature-response` | 用户 | point-by-point 回复信、rebuttal、cover letter、标红修订稿；审稿人隔离、防文章膨胀 | 审稿意见回复 |
| `nature-writing` | 用户 | 起草/重构/规划 Nature 风格章节与首投材料：摘要、引言、方法、结果、讨论、标题、cover letter、推荐审稿人 | Nature 风格稿件撰写 |
| `prd-writer` | 配置 | 写 PRD、需求文档、用户故事与版本规划 | 产品需求时 |
| `proposal-writer` | 用户 | 撰写商业提案 | 写提案时 |
| `researchwrite` | 用户 | 研究写作管道 | "写研究提案" |
| `scientific-writing` | 用户 | 科学稿件撰写 | "写论文"、"学术写作" |
| `weekly-report` | 用户 | 生成周报 | 需要汇总本周工作时 |
| `write` | 用户 | 重写润色散文，去 AI 味 | "帮我写"、"润色"、"去AI味"、"发布文案" |
| `write-openspec-docs` | 用户 | 以 OpenSpec 文风撰写或修订文档页：行动优先、无铺垫、可扫读。 | 撰写或修订 OpenSpec 文档时 |
| `writing-beats` | 用户 | 组装素材为节奏旅程 | "组装文章" |
| `writing-fragments` | 用户 | 原始素材挖掘 | "挖掘素材" |
| `writing-guidelines` | 用户 | 写作指南审查 | "审查写作"、"检查文档" |
| `writing-shape` | 用户 | 将素材塑形为文章 | "塑形文章" |

<a id="c-docs"></a>
### 3.7 文档处理与演示（54）

> PDF、Word、Excel、PPT、OCR、转换与模板。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `ai-slides` | 用户 | 用 AI 从大纲生成完整演示文稿 | 快速做 slides 时 |
| `batch-convert` | 用户 | 批量转换文档格式 | 需要批量转文档时 |
| `batch-processor` | 用户 | 并行批量处理多个文档 | 批量处理文档时 |
| `beautify-github-readme` | 用户 | 重设计 GitHub README 首页并产出项目原生 SVG/PNG/GIF 视觉资产 | README 美化、重设计、SVG 头图 |
| `Chat with PDF`（目录 `chat-with-pdf`） | 用户 | 对 PDF 内容问答、总结与提取 | 需要读 PDF 时 |
| `contract-template` | 用户 | 合同模板生成与填充 | 需要合同模板时 |
| `cover-letter` | 用户 | 生成针对职位的求职信 | 申请职位时 |
| `cv-builder` | 用户 | 生成简历 | 求职时 |
| `dev-slides` | 用户 | 生成开发者演示与技术幻灯片 | 做技术分享时 |
| `doc-parser` | 用户 | 解析文档结构与内容 | 需要文档解析时 |
| `doc-pipeline` | 用户 | 把文档操作串成可复用管道 | 做文档流水线时 |
| `docx-manipulation` | 用户 | 用 python-docx 创建、编辑 Word | 操作 docx 时 |
| `excel-automation` | 用户 | 自动化 Excel 数据处理与报表 | 用 Excel 自动化时 |
| `expense-report` | 用户 | 生成费用报告 | 报销时 |
| `form-builder` | 用户 | 用 docassemble 构建交互式表单 | 做表单时 |
| `html-slides` | 用户 | 用 HTML 做幻灯片 | 做网页 slides 时 |
| `html-to-ppt` | 用户 | 用 Marp 将 HTML/Markdown 转 PowerPoint | 需要 PPT 时 |
| `invoice-generator` | 用户 | 生成专业发票，支持多币种与税 | 开票时 |
| `invoice-template` | 用户 | 从模板生成 PDF 发票 | 需要发票模板时 |
| `Job Description Generator`（目录 `job-description-generator`） | 用户 | 生成岗位描述 | 招聘时 |
| `latex-posters` | 用户 | LaTeX 研究海报 | "做学术海报" |
| `liteparse` | 用户 | 本地文档解析 | "解析文档"、"本地 OCR" |
| `markitdown` | 用户 | 文件转 Markdown | "转 Markdown" |
| `md-slides` | 用户 | 把 Markdown 转成幻灯片 | 用 Markdown 做 slides 时 |
| `md-to-office` | 用户 | 将 Markdown 转为 Word、PPT、Excel 等 Office 文档 | 需要 Office 交付时 |
| `nature-data` | 用户 | Nature 风格 Data Availability 声明、仓库选择、数据集引用、FAIR 清单 | 数据可用性声明 |
| `nature-experiment-log` | 用户 | 标准化实验日志（图片/语音/文字输入 → YAML frontmatter Markdown），可选飞书/Obsidian 集成 | 实验日志 |
| `nature-image2ppt` | 用户 | 图片、截图或扫描 PDF 还原为可编辑 PPT | 图片转 PPT 时 |
| `nature-paper-trans` | 用户 | 英文论文 PDF 逐页翻译为中文图片 PDF | 论文翻译时 |
| `nature-paper2ppt` | 用户 | 从论文生成 Nature 风格中文 PPTX：证据链叙事、选图、演讲者备注、防溢出 QA | 论文转 PPT |
| `nature-paper2word` | 用户 | 把学术 Markdown 编译为期刊或学校格式 Word | 投稿或论文 Word 时 |
| `nda-generator` | 用户 | 生成 NDA | 需要保密协议时 |
| `Offer Letter Generator`（目录 `offer-letter-generator`） | 用户 | 生成录用通知 | 发 offer 时 |
| `office-mcp` | 用户 | 39 个 Word、Excel、PPT、PDF、OCR 工具的 MCP 服务 | 需要 Office MCP 时 |
| `office-to-md` | 用户 | 用 MarkItDown 将 Office 文档转为 Markdown | 需要把 Office 文件变成可检索 Markdown 时 |
| `PDF Compress`（目录 `pdf-compress`） | 用户 | 压缩 PDF 体积并保持可接受质量 | PDF 太大时 |
| `PDF Converter`（目录 `pdf-converter`） | 用户 | PDF 与 Word、Excel、图片互转 | 转 PDF 时 |
| `PDF Form Filler`（目录 `pdf-form-filler`） | 用户 | 填写 PDF 表单并提取数据 | 填 PDF 时 |
| `PDF Merge & Split`（目录 `pdf-merge-split`） | 用户 | 合并或拆分 PDF | 处理 PDF 页时 |
| `PDF OCR Extraction`（目录 `pdf-ocr-extraction`） | 用户 | OCR 提取扫描 PDF 文本 | 扫描 PDF 时 |
| `PDF Watermark`（目录 `pdf-watermark`） | 用户 | 给 PDF 加水印、页码、页眉页脚 | 需要标记 PDF 时 |
| `pdf-extraction` | 用户 | 用 pdfplumber 提取 PDF 文本、表格与元数据 | 解析 PDF 时 |
| `pdf-to-docx` | 用户 | 用 pdf2docx 将 PDF 转为可编辑 Word | 需要编辑 PDF 内容时 |
| `pptx-manipulation` | 用户 | 创建、编辑 PowerPoint | 操作 pptx 时 |
| `pptx-posters` | 用户 | PowerPoint 研究海报 | "做 PPT 海报" |
| `report-generator` | 用户 | 生成带图表与表格的数据报告 | 做数据报告时 |
| `resume-tailor` | 用户 | 按职位定制简历、匹配关键词与 ATS | 申请职位、需要针对 JD 改简历时 |
| `scientific-slides` | 用户 | 科研演讲幻灯片 | "学术报告"、"演讲 PPT" |
| `smart-ocr` | 用户 | 智能 OCR 提取文本与表格 | 扫描件识别时 |
| `table-extractor` | 用户 | 从文档或图片提取表格 | 需要表格数据时 |
| `template-engine` | 用户 | 文档模板自动填充与邮件合并 | 批量生成文档时 |
| `to-questionnaire` | 用户 | 把答不了的决策整理成供他人填写的问卷 | 问卷、决策转交 |
| `venue-templates` | 用户 | 期刊/会议模板 | "投稿模板"、"页数要求" |
| `xlsx-manipulation` | 用户 | 用 openpyxl 创建、编辑 Excel | 操作 xlsx 时 |

<a id="c-visual"></a>
### 3.8 视觉、图像与多媒体（32）

> 图像、视频、音频、图表、信息图与动效。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `animate` | 用户 | 从零设计网页动画（目的、工具、属性、曲线、退出） | 要新增动画时 |
| `animate-expo` | 用户 | React Native 与 Expo 动画 | 做 RN 动效时 |
| `animation-performance` | 用户 | 让网页动画保持在帧预算内，定位卡顿 | 动画掉帧或卡顿时 |
| `animation-vocabulary` | 用户 | 动画术语反查 | "这个动效叫什么" |
| `archify` | 用户 | 生成可交互HTML架构与流程图 | 架构图、流程图、时序图、数据流、导出 |
| `Brand Guidelines Generator`（目录 `brand-guidelines-generator`） | 用户 | 生成并维护品牌规范 | 做品牌指南时 |
| `chart-designer` | 用户 | 设计图表配置与仪表盘报告 | 图表设计、ECharts、Chart.js、仪表盘 |
| `choreograph` | 用户 | 编排多元素动画的时序、重叠与静止 | 做组合动效时 |
| `diagram-creator` | 用户 | 用 Mermaid、PlantUML 生成流程图、时序图与架构图 | 画图时 |
| `diagram-design` | 用户 | 技术/产品图表设计 | "画架构图"、"画流程图" |
| `documd-visuals` | 用户 | 用 Markdown 做文本驱动可视化：图表、示意图、卡片、架构与页面布局。 | 用 Markdown 做图表或示意图时 |
| `find-animation-opportunities` | 用户 | 只读扫描代码或 UI，提出应加动画的位置与精确参数 | 问“哪里可以加动效”时 |
| `generate-image` | 用户 | AI 图像生成/编辑 | "生成图片"、"编辑图片" |
| `image-generation` | 用户 | 为 DALL-E、Midjourney、Stable Diffusion 写图像生成提示词 | 生成图像时 |
| `improve-animations` | 用户 | 审查动效代码并产出按优先级改进计划 | 动效需要系统改进时 |
| `infographic` | 用户 | 设计信息图布局与视觉叙事 | 做信息图时 |
| `infographics` | 用户 | 专业信息图生成 | "做信息图" |
| `kami` | 用户 | 专业文档排版 | "做简历"、"排版"、"落地页" |
| `layout-analyzer` | 用户 | 分析页面或文档布局 | 需要布局分析时 |
| `matplotlib` | 用户 | 底层绘图库 | "自定义图表" |
| `nature-figure` | 用户 | 提交级科学图表（matplotlib/seaborn 或 R）：先定结论/证据逻辑/模板再画；可走 GPT-Image 图形摘要 | 论文配图 |
| `oil-motion-effect`（目录 `oil-ui/skills/oil-motion-effect`） | 用户 | 网页与 App 动效设计、实现与优化 | 动效手感差时 |
| `Podcast Automation`（目录 `podcast-automation`） | 用户 | 自动化播客录制、剪辑、发布与分发 | 做播客时 |
| `ppt-visual` | 用户 | 设计 PPT 视觉与版式 | 做幻灯片视觉时 |
| `remove-animations` | 用户 | 找出并删除无必要动画 | 界面动画过多或太慢时 |
| `review-animations` | 用户 | 审查动画/动效代码 | "动画审查"、"动效检查" |
| `scientific-schematics` | 用户 | 出版级科学示意图 | "画科学图" |
| `scientific-visualization` | 用户 | 出版级科研图表 | "论文图表"、"画图" |
| `seaborn` | 用户 | 统计可视化 | "统计图表" |
| `show-me` | 用户 | 用图解与HTML制品讲清主题 | 图解、代码草图、HTML |
| `Transcription Automation`（目录 `transcription-automation`） | 用户 | 自动化音视频转写、会议纪要、字幕 | 需要转写与字幕时 |
| `visual-pr` | 用户 | 仅在用户明确点名时使用 | 用户点名 visual-pr 时 |

<a id="c-data"></a>
### 3.9 数据与分析（31）

> DataFrame、SQL、统计、建模与可视化。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `aeon` | 用户 | 时间序列 ML | "时间序列" |
| `analysis-artifacts` | 用户 | 可重复分析工件 | "数据分析"、"BigQuery" |
| `dask` | 用户 | 分布式计算 | "分布式计算"、"超内存数据" |
| `data-analysis` | 用户 | 分析 Excel/CSV 数据、生成洞察与图表 | 做表格分析时 |
| `data-extractor` | 用户 | 从文档或网页提取结构化数据 | 需要数据抽取时 |
| `data-pipeline` | 用户 | 数据管道与 ETL 自动化 | 做数据集成时 |
| `Database Sync`（目录 `database-sync`） | 用户 | 数据库同步、复制、迁移与跨库集成 | 同步数据库时 |
| `dbt-model-index` | 用户 | dbt 模型查询索引 | "查数据仓库"、"dbt 模型" |
| `ETL Pipeline`（目录 `etl-pipeline`） | 用户 | 设计并自动化抽取、转换、加载数据管道 | 需要数据集成与分析管道时 |
| `exploratory-data-analysis` | 用户 | 科学数据 EDA | "EDA"、"数据探索" |
| `geomaster` | 用户 | 地理空间科学 | "地理空间"、"遥感" |
| `geopandas` | 用户 | 地理空间向量数据 | "地理数据" |
| `matlab` | 用户 | MATLAB/Octave 数值计算 | 用 MATLAB 或 Octave 计算时 |
| `networkx` | 用户 | 复杂网络分析 | "网络分析"、"社交网络" |
| `optimize-for-gpu` | 用户 | GPU 加速 Python 代码 | "GPU 加速"、"CUDA"、"太慢了" |
| `polars` | 用户 | 高性能 DataFrame | "数据处理"、"pandas 迁移" |
| `pymc` | 用户 | 贝叶斯建模 | "贝叶斯" |
| `pymoo` | 用户 | 多目标优化 | "多目标优化" |
| `scikit-learn` | 用户 | Python 经典机器学习：分类、回归、聚类与管线 | 做 sklearn 建模时 |
| `scikit-survival` | 用户 | 生存分析 | "生存分析" |
| `shap` | 用户 | 模型可解释性 | "解释模型" |
| `simpy` | 用户 | 离散事件仿真 | "仿真"、"排队模型" |
| `statistical-analysis` | 用户 | 统计分析指导 | "统计分析"、"比较两组" |
| `statistical-power` | 用户 | 样本量和功效计算 | "需要多少样本"、"功效分析" |
| `statsmodels` | 用户 | 统计模型库 | "统计建模"、"回归" |
| `sympy` | 用户 | 符号数学 | "符号计算" |
| `timesfm-forecasting` | 用户 | 零样本时间序列预测 | "时间序列预测" |
| `umap-learn` | 用户 | 非线性降维 | "降维"、"嵌入" |
| `uncertainty-and-units` | 用户 | 物理单位换算、GUM 不确定度传播、量纲检查与数量级合理性判断。 | 做单位换算或不确定度分析时 |
| `vaex` | 用户 | 大表格数据集 | "大数据"、"十亿行" |
| `zarr-python` | 用户 | 云存储 N-D 数组 | "云数组"、"分块存储" |

<a id="c-ai"></a>
### 3.10 AI 与智能体（26）

> Agent、MCP、模型训练、提示词与记忆。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `ai-agent-builder` | 用户 | 构建带工具、记忆与多步推理的 AI agent | 做 agent 时 |
| `arbor` | 用户 | 自主迭代优化 | "迭代优化"、"beat baseline"、"跑实验找最优" |
| `ask-emil` | 用户 | 技能路由：问哪个技能或流程适合当前情况 | 不知道怎么选技能时 |
| `ask-matt` | 用户 | 询问适合的技能/流 | "我该用什么技能" |
| `autoskill` | 用户 | 屏幕观察技能发现 | "观察我做什么"、"发现技能" |
| `build-iterated-agentic-loop` | 用户 | 构建仓库内技能与迭代 coding-agent GitHub Actions 工作流 | 搭 agent 循环时 |
| `claude-handoff` | 用户 | 交接给新代理 | "交给新 agent" |
| `context-engineering` | 用户 | 代理上下文优化 | "优化上下文"、"配置 rules" |
| `find-skills` | 用户 | 发现安装技能 | "有没有做 X 的技能" |
| `hypogenic` | 用户 | 自动化假设生成和测试 | "数据假设"、"HypoGeniC" |
| `improve-claude-md` | 用户 | 用 important-if 块改进 CLAUDE.md 指令遵从 | 优化 agent 指令时 |
| `mcp-builder` | 用户 | 构建 MCP 服务器 | "做 MCP 服务器" |
| `mcp-hub` | 用户 | 通过 MCP 访问 1200+ AI 工具 | 需要 MCP 工具时 |
| `open-notebook` | 用户 | 开源 NotebookLM | "笔记本"、"研究资料" |
| `open-source` | 用户 | browser-use 开源库 Python 代码指南 | 查阅 browser-use 开源库时 |
| `pufferlib` | 用户 | 高性能 RL | "高性能 RL" |
| `pytorch-lightning` | 用户 | 用 LightningModule 与 Trainer 组织 PyTorch 训练 | 写 PyTorch Lightning 时 |
| `rea-tool-design` | 用户 | 设计 REA 调查工具、CLI/MCP 契约与证据语义 | 扩展 REA 工具时 |
| `setup-matt-pocock-skills` | 用户 | 配置工程技能套件 | "配置技能" |
| `skill-name` | 用户 | 技能命名与描述规范 | 创建或修改技能时 |
| `stable-baselines3` | 用户 | 强化学习算法 | "强化学习" |
| `torch-geometric` | 用户 | PyTorch Geometric 图神经网络 | 做 GNN 时 |
| `transformers` | 用户 | Hugging Face Transformers 模型、分词与 Trainer | 用 Transformers 时 |
| `using-agent-skills` | 用户 | 发现调用技能 | "怎么用技能" |
| `writing-for-agents` | 用户 | 面向代理写文档：技能、AGENTS.md/CLAUDE.md 与规则文件的写法与维护边界。 | 写技能或 AGENTS.md 时 |
| `writing-skills` | 内置 | 新建、修改技能，或部署前验证技能可用时使用。 | 新建、修改技能，或部署前验证技能可用时 |

<a id="c-research"></a>
### 3.11 研究与检索（45）

> 文献、论文、引用、网络检索与深度研究。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `academic-search` | 用户 | 检索与分析学术文献、研究方法与结论 | 做文献调研、找论文时 |
| `bgpt-paper-search` | 用户 | 科学论文结构化数据 | "论文数据提取" |
| `citation-management` | 用户 | 引用管理 | "管理引用"、"找引用" |
| `company-research` | 用户 | 公司研究与尽调：商业模式、竞争、管理层、市场地位 | 做公司调研或尽调时 |
| `competitive-analysis` | 用户 | 系统分析竞品产品、功能、定价、定位与策略 | 做竞品分析时 |
| `database-lookup` | 用户 | 公共数据库 API 查询 | "查数据库"、"查规范" |
| `deep-research` | 用户 | 多源深度研究并生成结构化报告 | 需要深度调研时 |
| `dhdna-profiler` | 用户 | 认知模式提取 | "分析思维模式"、"DHDNA" |
| `doko-research` | 配置 | 迭代式网络研究 | "深度研究" |
| `doko-search` | 配置 | 免费网络搜索 | "搜索"、"查一下" |
| `doko-summarize` | 配置 | 网页摘要 | "总结网页" |
| `exa-search` | 用户 | Exa 网页搜索 | "搜索学术内容"、"提取 URL" |
| `hypothesis-generation` | 用户 | 结构化假设制定 | "提出假设"、"怎么验证" |
| `literature-review` | 用户 | 系统性文献综述 | "文献综述" |
| `market-research-reports` | 用户 | 市场研究报告 | "市场研究"、"市场有多大" |
| `nature-academic-search` | 用户 | PubMed/CrossRef/arXiv/Scopus 等协调检索、他引审计、引用指标表、文件格式转换 | 多源文献检索 |
| `nature-citation` | 用户 | 把长段落切成可引用片段，只检索 Nature 系/AAAS/Cell 系期刊，输出引用管理文件 | Nature/CNS 引用 |
| `nature-downloader` | 用户 | 合法全文：机构访问、CNKI、OA 检索、出版社 API、浏览器回退 | 学术全文获取 |
| `nature-literature-pipeline` | 用户 | 自动化多源搜索 → 六维评分 → 精读 → 格式化交付 → 归档；支持 cron + 飞书/Telegram | 文献发现管道 |
| `nature-paper-card` | 用户 | 单篇论文精读卡：方法、证据链、局限与想法 | 精读论文时 |
| `nature-paper-to-patent` | 用户 | 生成证据支撑的中文发明专利草稿与技术交底书：权利要求-证据映射、Office Math 公式 | 论文转专利 |
| `nature-paper-xray` | 用户 | 精读单篇论文并还原作者设计 | 精读论文时 |
| `nature-reader` | 用户 | 全文双栏对照 Markdown：图表/公式感知、源文锚点保留、逐块翻译 | 论文中英对照阅读 |
| `nature-ref-verifier` | 用户 | 多源核对参考文献作者、年份、卷期、页码与 DOI | 查参考文献时 |
| `nature-reviewer` | 用户 | Nature 风格预提交同行评审：重大/次要问题、阻断标志；多审稿人互相隔离 | 模拟审稿人 |
| `nature-social-science` | 用户 | 社科选题、文献、论证与学术表达工作台 | 社科论文或选题时 |
| `nature-statistics` | 用户 | 审计或改进论文统计报告 | 统计审查、图注统计时 |
| `news-monitor` | 用户 | 新闻监控、覆盖分析与摘要 | 追踪新闻时 |
| `paper-lookup` | 用户 | 学术文献 API 搜索 | "找论文"、"查 DOI" |
| `paperclip` | 用户 | 检索并阅读生物医学论文、FDA/PMDA/EMA 文件、临床试验与蛋白记录。 | 查生物医学文献或监管文件时 |
| `paperzilla` | 用户 | 论文推荐和详情 | "推荐论文" |
| `parallel-web` | 用户 | 并行网页工具包 | "网页研究"、"深度搜索" |
| `peer-review` | 用户 | 结构化稿件/基金评审 | "审稿"、"写评审意见" |
| `pyzotero` | 用户 | Zotero 引用客户端 | "Zotero 管理" |
| `read` | 用户 | 读取 URL/PDF 并总结 | "读一下这个"、"总结这个网页" |
| `research` | 用户 | 针对主源调查问题 | "帮我查一下"、"研究一下" |
| `research-grants` | 用户 | 研究基金申请 | "写基金申请" |
| `research-lookup` | 用户 | 研究信息检索 | "查研究"、"背景证据" |
| `scholar-evaluation` | 用户 | 学术工作系统评估 | "评估论文质量" |
| `scientific-brainstorming` | 用户 | 创意研究构思 | "科研创意"、"头脑风暴" |
| `scientific-critical-thinking` | 用户 | 科学声明评估 | "这个结论可信吗"、"批判性思维" |
| `smart-search` | 用户 | 基于 opencli 的智能检索路由：按站点、社交、技术资料、新闻、购物或金融选择路径。 | 需要按站点或领域检索时 |
| `super-deep-research` | 配置 | 需要可辩护答案的深度研究、选型与尽调 | 重大决策研究时 |
| `web-search` | 用户 | 设计搜索查询、分析结果与综合 | 做网络搜索时 |
| `what-if-oracle` | 用户 | 结构化 What-If 场景分析 | "如果 X 会怎样"、"压力测试决策" |

<a id="c-bio"></a>
### 3.12 生物与组学（50）

> 测序、单细胞、基因组、组学与生物信息学。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `13c-metabolic-flux` | 用户 | 用原子映射与 13C 同位素模拟做多起点约束拟合，估计胞内代谢通量并输出通量诊断 | 代谢通量、13C 同位素追踪、MDV/MID、碳标记 |
| `anndata` | 用户 | 注释矩阵数据结构 | "h5ad 文件" |
| `arboreto` | 用户 | 基因调控网络推断 | "GRN 推断" |
| `bids` | 用户 | BIDS 神经影像规范 | "BIDS 数据" |
| `biopython` | 用户 | 分子生物学工具包 | "序列处理"、"BLAST 自动化" |
| `bioservices` | 用户 | 多数据库统一接口 | "多库查询" |
| `bulk-rnaseq` | 用户 | 批量 RNA-seq 全流程 | "RNA-seq 分析"、"FASTQ 到 DESeq2" |
| `cellprofiler` | 用户 | 可复现的 CellProfiler 显微图像流程：细胞核分割、计数与单目标荧光测量。 | 做显微图像批处理时 |
| `cellxgene-census` | 用户 | CZ CELLxGENE Census 查询 | "查公共单细胞数据" |
| `datalad` | 用户 | 用 DataLad/git-annex 拉取与发布科研数据集并记录计算溯源 | 数据集版本、git-annex、OpenNeuro/DANDI |
| `deepspot-m` | 用户 | 由 H&amp;E 病理图生成全转录组虚拟空间表达。 | 由 H&amp;E 预测空间表达时 |
| `deeptools` | 用户 | NGS 分析工具 | "ChIP-seq 可视化" |
| `depmap` | 用户 | 分析 DepMap CRISPR 依赖、PRISM 药敏与合成致死 | 做癌症依赖分析时 |
| `dnanexus-integration` | 用户 | DNAnexus 云基因组 | "云基因组" |
| `flowio` | 用户 | FCS 流式文件解析 | "流式数据" |
| `flowkit` | 用户 | 流式细胞术分析：溢漏补偿、logicle/双指数变换、层级门控、GatingML 与 FlowJo 工作区。 | 做流式细胞分析时 |
| `folklore-variant-evidence` | 用户 | 取 ClinGen 基因-疾病有效性断言，并核对 GRCh38 胚系变异的公开证据。 | 查 ClinGen 或变异证据时 |
| `geniml` | 用户 | 基因组区间 ML | "基因组区间 ML" |
| `genomic-coordinates` | 用户 | 坐标约定转换、变异表示规范化与比较、装配版本或染色体命名不一致的提前发现。 | 处理基因组坐标或变异表示时 |
| `genomic-intelligence` | 用户 | 用托管 DNA 语言模型从序列预测调控特征、基因结构与表达。 | 用 DNA 模型预测调控特征时 |
| `gget` | 用户 | 快速生物信息学查询 | "快速查基因" |
| `gtars` | 用户 | Rust 基因组区间分析 | "高性能基因组区间" |
| `histolab` | 用户 | WSI 切片处理 | "病理切片" |
| `hugging-science` | 用户 | 科学领域 HF 资源 | "找科学模型"、"HF 科学资源" |
| `imaging-data-commons` | 用户 | NCI 成像数据中心 | "医学影像"、"IDC" |
| `labarchive-integration` | 用户 | 电子实验笔记本 API | "实验记录" |
| `lamindb` | 用户 | 生物数据湖仓 | "数据管理"、"LaminDB" |
| `latchbio-integration` | 用户 | Latch 生物信息学平台 | "云生物信息学"、"Latch" |
| `mageck` | 用户 | 用 MAGeCK 分析混合 CRISPR 筛选的 FASTQ 与 guide-count 矩阵。 | 分析 CRISPR 筛选时 |
| `matchms` | 用户 | 质谱相似性 | "代谢组学"、"谱匹配" |
| `nwb-conversion` | 用户 | 用 NeuroConv/PyNWB 把神经科学采集数据转成 NWB 标准文件，保留元数据与时间对齐。 | 用 NeuroConv/PyNWB 把神经科学采集数据转成 NWB 标准文件，保留元数据与时 |
| `omero-integration` | 用户 | 显微镜数据管理 | "显微镜数据" |
| `onekgpd` | 用户 | 查询 1000 Genomes 个体变异、样本与亲缘关系 | 做群体遗传查询时 |
| `ontology-term-resolution` | 用户 | 把自由文本解析为本体术语 ID（OLS4/Bioregistry/Identifiers.org） | 本体术语、CURIE、OLS4 |
| `pacsomatic` | 用户 | nf-core/pacsomatic 管道 | "肿瘤基因组"、"pacsomatic" |
| `pathml` | 用户 | 计算病理学 | "计算病理" |
| `pathogen-variant-surveillance` | 用户 | 查询 GenSpectrum LAPIS 的病原基因组监测数据（谱系占比/突变频率） | 病原变异、LAPIS、Pango 谱系 |
| `pathway-enrichment` | 用户 | 通路和基因集富集 | "通路分析"、"GSEA" |
| `phylogenetics` | 用户 | 系统发育树构建 | "建进化树" |
| `polars-bio` | 用户 | Polars 基因组区间 | "基因组数据框" |
| `pydeseq2` | 用户 | 差异基因表达 | "差异表达" |
| `pydicom` | 用户 | DICOM 文件处理 | "DICOM 处理" |
| `pysam` | 用户 | 基因组文件工具 | "BAM 处理"、"VCF 查询" |
| `qiime2-amplicon` | 用户 | 把双端 16S 扩增子数据跑成 QIIME 2 的 ASV 与物种注释。 | 分析 16S 扩增子时 |
| `scanpy` | 用户 | scRNA-seq 标准分析管道 | "单细胞分析" |
| `scikit-bio` | 用户 | 生物数据工具 | "微生物组分析" |
| `scvelo` | 用户 | RNA 速度分析 | "RNA 速度"、"细胞轨迹" |
| `scvi-tools` | 用户 | 单细胞深度生成模型 | "深度学习单细胞"、"批次校正" |
| `tiledbvcf` | 用户 | 基因组变异存储 | "变异数据存储" |
| `waypoint-bio` | 用户 | 微生物组基础模型与基准：Waypoint 检查点、Compass 基准与丰度表分析。 | 用微生物组基础模型时 |

<a id="c-mol"></a>
### 3.13 分子、药物与临床（51）

> 分子建模、药物发现、临床与实验室。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `adaptyv` | 用户 | 设计、定价、提交并监控 Adaptyv 蛋白表征实验 | 做蛋白实验时 |
| `alphagenome` | 用户 | 查 GRCh38 单核苷酸变异的 AlphaGenome 预计算效应。 | 查 AlphaGenome 变异效应时 |
| `analytical-method-validation` | 用户 | 按 ICH/USP/CLSI/ISO 17025 规划并归档分析方法的验证、确认与转移 | 方法学验证、ICH Q2/Q14、USP、CLSI |
| `astropy` | 用户 | 天文学 Python 库 | "天文计算"、"FITS" |
| `benchling-integration` | 用户 | 用 Benchling SDK/API 管理 ELN、注册表与库存 | 对接 Benchling 时 |
| `cantera` | 用户 | 运行 Cantera 均相反应器并评估点火延迟（机理溯源与守恒检查） | 燃烧、点火延迟、反应机理 |
| `cirq` | 用户 | Google 量子计算 | "Google 量子" |
| `clinical-decision-support` | 用户 | 临床决策支持文档 | "CDS 文档" |
| `clinical-reports` | 用户 | 临床报告撰写 | "写临床报告" |
| `cobrapy` | 用户 | 约束代谢建模 | "代谢建模" |
| `datamol` | 用户 | RDKit Pythonic 封装 | "分子标准工作流" |
| `deepchem` | 用户 | 分子 ML | "分子 ML"、"ADMET" |
| `diffdock` | 用户 | 分子对接 | "分子对接"、"虚拟筛选" |
| `esm` | 用户 | ESM 蛋白质语言模型 | "蛋白质结构预测" |
| `etetoolkit` | 用户 | 系统发育树工具 | "树操作" |
| `experimental-design` | 用户 | 实验设计（数据收集前） | "怎么设计实验"、"随机化"、"DOE" |
| `fluidsim` | 用户 | 流体动力学模拟 | "CFD"、"流体模拟" |
| `ginkgo-cloud-lab` | 用户 | 通过 Ginkgo Cloud Lab 运行生物实验协议 | 使用 Ginkgo 云实验室时 |
| `glycoengineering` | 用户 | 蛋白质糖基化工程 | "糖基化分析"、"抗体优化" |
| `lab-hardware-cad` | 用户 | 用 build123d 参数化设计自制实验室硬件，并导出 STEP/STL。 | 设计实验室硬件时 |
| `marine-carbonate-chemistry` | 用户 | 用 PyCO2SYS 解海水碳酸盐体系：物种分布、饱和态与 Revelle 因子 | 海水碳酸盐、PyCO2SYS、饱和度 |
| `medchem` | 用户 | 药物化学过滤器 | "化合物筛选"、"类药性" |
| `molecular-dynamics` | 用户 | 分子动力学模拟 | "MD 模拟" |
| `molfeat` | 用户 | 分子特征化 | "分子特征" |
| `ncats-arax` | 用户 | 查询 NCATS Translator ARAX 生产 API，取有界、带类型与出处的路径关系。 | 查 NCATS Translator 关系时 |
| `neurokit2` | 用户 | 生物信号处理 | "生物信号" |
| `neuropixels-analysis` | 用户 | Neuropixels 记录分析 | "电生理"、"spike sorting" |
| `nmrglue` | 用户 | 用 nmrglue 处理 1D NMR FID：相位谱、峰候选与积分区间 | 1D NMR、相位校正、积分 |
| `openpiv` | 用户 | 用 OpenPIV 做粒子图像测速：互相关、向量校验与涡量/应变 | PIV、速度场、流场 |
| `opentrons-integration` | 用户 | Opentrons 协议 API | "液体处理机器人" |
| `pennylane` | 用户 | 硬件无关量子 ML | "量子 ML" |
| `pkpd-modeling` | 用户 | 药代/药效建模：非房室分析、房室与群体 PK、TMDD、PBPK 与给药方案模拟。 | 做 PK/PD 建模时 |
| `primekg` | 用户 | 精准医学知识图谱 | "知识图谱" |
| `protocolsio-integration` | 用户 | protocols.io 集成 | "实验方案" |
| `pybamm` | 用户 | 用 PyBaMM 仿真锂电池充放电并对照实测电压曲线 | 锂电池、SPM/DFN、电压曲线 |
| `pycalphad` | 用户 | 从热力学数据库计算有限温度 CALPHAD 平衡。 | 做 CALPHAD 相平衡时 |
| `pyhealth` | 用户 | 临床深度学习 | "临床 ML"、"MIMIC" |
| `pylabrobot` | 用户 | 厂商无关实验室自动化 | "实验室自动化" |
| `pymatgen` | 用户 | 材料科学工具 | "材料计算" |
| `pyopenms` | 用户 | 质谱分析 | "质谱分析" |
| `pytdc` | 用户 | 使用 Therapeutics Data Commons 数据集、切分与评测 | 做药物 ML 基准时 |
| `qiskit` | 用户 | IBM 量子计算 | "IBM 量子"、"Qiskit" |
| `qutip` | 用户 | 量子物理模拟 | "量子模拟"、"开放系统" |
| `rdkit` | 用户 | 化学信息学工具包 | "分子操作"、"SMILES" |
| `relion` | 用户 | 校验并执行 RELION 单颗粒冷冻电镜精修与半图后处理。 | 做 RELION 冷冻电镜时 |
| `relsa-severity-assessment` | 用户 | 用 RELSA 做实验动物多变量严重度评估与终点时间预测 | 严重度评分、RELSA、动物实验 |
| `rowan` | 用户 | 云端分子建模平台 | "云端分子建模"、"pKa 预测" |
| `tamarind` | 用户 | 云端分子设计工具集 | "蛋白质设计"、"云端跑结构" |
| `tellurium` | 用户 | 用 Tellurium 仿真 SBML/Antimony 动力学模型并导出 COMBINE 归档 | SBML、动力学仿真、SED-ML |
| `torchdrug` | 用户 | PyTorch GNN 分子 | "分子 GNN" |
| `treatment-plans` | 用户 | 治疗计划文档化 | "写治疗计划" |

<a id="c-business"></a>
### 3.14 商业与运营（27）

> CRM、营销、销售、财务、HR 与客户成功。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `ads-copywriter` | 用户 | 生成 Google、Meta、TikTok、LinkedIn 广告文案与 A/B 变体 | 写广告时 |
| `Applicant Screening`（目录 `applicant-screening`） | 用户 | 按岗位要求筛选申请并评分 | 筛简历时 |
| `Content Research Writer`（目录 `content-research-writer`） | 用户 | 研究主题并撰写博客、文章与文案 | 需要内容调研与写作时 |
| `crm-automation` | 用户 | HubSpot、Salesforce、Pipedrive 线索、交易与同步 | 自动化 CRM 时 |
| `crypto-report` | 用户 | 加密项目 tokenomics、链上与市场分析报告 | 做 crypto 研究时 |
| `customer-success` | 用户 | 客户成功：onboarding、健康分、QBR、扩展与留存 | 做客户成功时 |
| `dcf-valuation` | 用户 | DCF 估值模型与内在价值报告 | 做估值时 |
| `Email Classifier`（目录 `email-classifier`） | 用户 | 按类型、优先级与所需操作分类邮件 | 需要整理收件箱或分流邮件时 |
| `email-drafter` | 用户 | 起草邮件 | 写邮件时 |
| `email-marketing` | 用户 | 邮件营销活动、序列、A/B、送达率与分析 | 做邮件营销时 |
| `Expense Tracker`（目录 `expense-tracker`） | 用户 | 跟踪支出、收据、审批与报销 | 管理费用时 |
| `fictiv` | 用户 | 在浏览器中完成 Fictiv（按需制造平台）全流程：上传 CAD、配置工艺材料与公差、即时/人工报价与下单。 | 在浏览器中完成 Fictiv（按需制造平台）全流程：上传 CAD、配置工艺材料与公差、即时 |
| `financial-modeling` | 用户 | 三表联动财务模型 | 做财务预测时 |
| `hr-automation` | 用户 | HR 招聘、入职、员工管理与离职流程 | HR 自动化时 |
| `investment-memo` | 用户 | 撰写 VC/PE/公开市场投资备忘录 | 需要投资分析备忘录时 |
| `Invoice Automation`（目录 `invoice-automation`） | 用户 | 自动化发票生成、发送、跟踪与对账 | 处理发票时 |
| `Invoice Organizer`（目录 `invoice-organizer`） | 用户 | 整理、分类与跟踪发票收据 | 整理发票时 |
| `Lead Qualification`（目录 `lead-qualification`） | 用户 | 按标准评分与筛选线索 | 线索打分时 |
| `Lead Research Assistant`（目录 `lead-research-assistant`） | 用户 | 研究公司与联系人以支持销售外联 | 找线索时 |
| `lead-routing` | 用户 | 线索分配、评分、区域与负载均衡 | 线索路由时 |
| `saas-metrics` | 用户 | SaaS 指标分析：MRR、ARR、流失、LTV、CAC、cohort | 分析 SaaS 经营时 |
| `seo-aeo-audit` | 用户 | SEO/AEO 审计 | "SEO 审计"、"搜索优化" |
| `seo-optimizer` | 用户 | SEO 关键词、on-page、技术审计与排名 | 做 SEO 时 |
| `social-publisher` | 用户 | 多平台社媒定时发布与追踪 | 跨平台发内容时 |
| `stock-analysis` | 用户 | 股票基本面与技术分析，覆盖美股、A 股和港股 | 需要个股投资报告时 |
| `subscription-management` | 用户 | SaaS 订阅生命周期、计费、升降级、流失与收入优化 | 管理订阅时 |
| `usfiscaldata` | 用户 | 美国财政数据 API | "查财政数据"、"国债" |

<a id="c-automation"></a>
### 3.15 自动化与集成（42）

> 跨平台流程、Webhook、机器人、办公自动化。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `airtable-automation` | 用户 | Airtable 视图、自动化、集成与触发器 | 用 Airtable 时 |
| `Amazon Seller`（目录 `amazon-seller`） | 用户 | 自动化 Amazon 卖家库存、订单、定价与广告 | 运营 Amazon 店铺时 |
| `Apple Shortcuts Integration`（目录 `apple-shortcuts-integration`） | 用户 | 创建并触发 Apple Shortcuts 实现 iOS/macOS 自动化 | 做快捷指令时 |
| `Asana Automation`（目录 `asana-automation`） | 用户 | 自动化 Asana 项目、任务、协作与报表 | 管理 Asana 时 |
| `calendar-automation` | 用户 | Google Calendar/Outlook 排期、会议与时间块 | 管理日历时 |
| `ClickUp Automation`（目录 `clickup-automation`） | 用户 | 自动化 ClickUp 工作区、任务、时间与团队 | 用 ClickUp 时 |
| `discord-bot` | 用户 | Discord 机器人、社区管理、审核、通知与 AI | 做 Discord bot 时 |
| `DocuSign Automation`（目录 `docusign-automation`） | 用户 | 自动化 DocuSign 签署、信封与电子签名 | 电子签时 |
| `Facebook/Meta Ads`（目录 `facebook-meta-ads`） | 用户 | 自动化 Facebook/Instagram 广告、受众与优化 | 投放 Meta 时 |
| `File Organizer`（目录 `file-organizer`） | 用户 | 按内容分析组织与重命名文件 | 整理文件时 |
| `gmail-workflows` | 用户 | 自动化 Gmail 附件、整理、归档与 Drive 集成 | 管理 Gmail 时 |
| `google-ads-manager` | 用户 | Google Ads campaign、关键词、出价与报表 | 投放 Google Ads 时 |
| `Home Assistant Automation`（目录 `home-assistant-automation`） | 用户 | Home Assistant 智能家居自动化 | 智能家居时 |
| `Intercom Automation`（目录 `intercom-automation`） | 用户 | 自动化 Intercom 客服、支持工作流与产品引导 | 运营 Intercom 时 |
| `Jira Automation`（目录 `jira-automation`） | 用户 | 自动化 Jira 项目、冲刺、issue 与报表 | 管理 Jira 时 |
| `Linear Automation`（目录 `linear-automation`） | 用户 | 自动化 Linear issue、周期、路线图与工程流程 | 管理 Linear 时 |
| `LinkedIn Automation`（目录 `linkedin-automation`） | 用户 | 自动化 LinkedIn 营销、线索、内容与社交 | 运营 LinkedIn 时 |
| `Mailchimp Automation`（目录 `mailchimp-automation`） | 用户 | 自动化 Mailchimp 邮件营销、受众、自动化与报表 | 运营邮件营销时 |
| `Microsoft Teams Automation`（目录 `microsoft-teams-automation`） | 用户 | 自动化 Teams 消息、会议、频道与工作流 | 用 Teams 时 |
| `Monday.com Automation`（目录 `monday.com-automation`） | 用户 | 自动化 Monday.com 看板、任务与跨看板 | 管理 Monday 时 |
| `n8n-workflow` | 用户 | 用 n8n 自动化文档工作流（7800+ 模板） | 搭 n8n 工作流时 |
| `notion-automation` | 用户 | 自动化 Notion 数据库、模板、工作流与跨平台同步 | 管理 Notion 工作流时 |
| `Obsidian Automation`（目录 `obsidian-automation`） | 用户 | 自动化 Obsidian 知识管理、笔记链接与知识库 | 管理 Obsidian 时 |
| `Pipedrive Automation`（目录 `pipedrive-automation`） | 用户 | 自动化 Pipedrive 交易、管道与销售报表 | 管理 Pipedrive 时 |
| `QuickBooks Automation`（目录 `quickbooks-automation`） | 用户 | 自动化 QuickBooks 发票、费用、报表与对账 | 处理会计流程时 |
| `scheduler` | 用户 | 设备提醒/本地任务 | "提醒我"、"定时任务" |
| `sheets-automation` | 用户 | 自动化 Google Sheets 数据同步、任务与报表 | 用 Sheets 做数据或报表时 |
| `shopify-automation` | 用户 | Shopify 库存、订单、客户与分析 | 运营 Shopify 时 |
| `slack-workflows` | 用户 | Slack 自动化：通知、站会、审批与跨平台 | 做 Slack 工作流时 |
| `Spotify Automation`（目录 `spotify-automation`） | 用户 | 自动化 Spotify 播放、歌单与音频分析 | 管理 Spotify 内容时 |
| `Stripe Payments`（目录 `stripe-payments`） | 用户 | 自动化 Stripe 支付、订阅、发票与财务报告 | 处理支付与订阅时 |
| `telegram-bot` | 用户 | 开发 Telegram 机器人、通知、AI 助手与群管理 | 做 Telegram bot 时 |
| `tiktok-marketing` | 用户 | TikTok 内容策略、视频流程、发布优化与分析 | 做 TikTok 时 |
| `Trello Automation`（目录 `trello-automation`） | 用户 | Trello 看板、卡片、Power-Ups 与协作 | 用 Trello 时 |
| `Twilio SMS Automation`（目录 `twilio-sms-automation`） | 用户 | 自动化短信、双向消息、通知与语音 | 做 SMS 或语音时 |
| `Twitter/X Automation`（目录 `twitter-x-automation`） | 用户 | 自动化 X 发布、互动、分析与增长 | 运营 X 时 |
| `Weather Automation`（目录 `weather-automation`） | 用户 | 天气驱动的自动化、预报、警报与位置通知 | 用天气触发时 |
| `Webhook Automation`（目录 `webhook-automation`） | 用户 | 构建和管理 webhook 集成 | 需要实时事件时 |
| `whatsapp-automation` | 用户 | WhatsApp Business 客服、通知、机器人与广播 | 做 WhatsApp 自动化时 |
| `WooCommerce Automation`（目录 `woocommerce-automation`） | 用户 | WooCommerce 订单、库存、客户与营销 | 运营 Woo 时 |
| `YouTube Automation`（目录 `youtube-automation`） | 用户 | YouTube 视频管理、分析、排期与频道优化 | 运营 YouTube 时 |
| `Zendesk Automation`（目录 `zendesk-automation`） | 用户 | Zendesk 工单、路由与分析 | 客服时 |

<a id="c-browser"></a>
### 3.16 浏览器与桌面工具（17）

> 真实浏览器、桌面应用、调试与逆向。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `ai-chat-browser` | 配置 | Gemini/Perplexity 浏览器通信 | "和 AI 聊天"、"问 Gemini" |
| `Browser Automation`（目录 `browser-automation`） | 用户 | 用 Puppeteer/Playwright 做浏览器抓取、测试与自动化 | 浏览器自动化时 |
| `browser-harness` | 用户 | 用 CDP 控制真实浏览器：点击、输入、登录态与 JS 页面 | 需要真实浏览器交互时 |
| `browser-use` | 用户 | 直接控制浏览器（CDP）：自动化、抓取、测试、截图与站点操作。 | 需要直接控制浏览器时 |
| `chrome-devtools` | 用户 | DevTools MCP 调试 | "DevTools 调试" |
| `chrome-devtools-cli` | 用户 | DevTools CLI 脚本 | "CLI 浏览器" |
| `dokobot` | 配置 | Chrome 浏览器网页读取 | "读网页"、"页面读不出来" |
| `inspect-in-devtools` | 用户 | 连接 Chrome DevTools UI 做交互调试与评审 | 用 DevTools 时 |
| `notion-mcp` | 配置 | Notion MCP 工具 | "Notion 操作" |
| `opencli-adapter-author` | 用户 | 为新站点编写 OpenCLI 适配器，或给现有站点增加命令。 | 写 OpenCLI 适配器时 |
| `opencli-autofix` | 用户 | OpenCLI 命令失败时的自动修复：定位并修补失效适配器。 | OpenCLI 命令失败时 |
| `opencli-browser` | 用户 | 用 opencli 驱动真实 Chrome：检视页面、填表、点击与抓取数据。 | 用 opencli 驱动 Chrome 时 |
| `opencli-usage` | 用户 | 顶层地图：适配器发现、通用 flags、输出格式与下一步加载哪个技能。 | 查 opencli 命令或适配器时 |
| `remote-browser` | 用户 | 在受限沙箱中用 Browser Use CLI 控制隔离的云浏览器。 | 在受限沙箱中用 Browser Use CLI 控制隔离的云浏览器。 |
| `reverse-engineer-anything` | 用户 | 逆向原生、Electron、固件、浏览器或打包应用 | 需要逆向分析时 |
| `reverse-engineering` | 配置 | macOS 私有 API 逆向 | "逆向 macOS"、"分析 Mach-O" |
| `user-chrome-tabs` | 配置 | 操作用户真实 macOS Chrome 与其既有登录会话中的标签页。 | 操作用户 Chrome 标签时 |

<a id="c-cli"></a>
### 3.17 CLI 工具集（75）

> cli-anything 系列与 GUI 命令行封装。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `cli-anything` | 用户 | 为 GUI 应用或源码仓库构建、精炼、测试 CLI harness | 为 GUI 应用建 CLI 时 |
| `cli-anything-adguardhome` | 用户 | 网络广告过滤与 DNS 管理（REST API） | 需要操作 adguardhome 时 |
| `cli-anything-anygen` | 用户 | OpenAPI 生成幻灯片/文档/网页 | 需要操作 anygen 时 |
| `cli-anything-audacity` | 用户 | 音频编辑 | 需要操作 audacity 时 |
| `cli-anything-blender` | 用户 | 3D 场景编辑 | 需要操作 blender 时 |
| `cli-anything-browser` | 用户 | DOMShell MCP：把 Chrome 无障碍树映射为虚拟文件系统，agent 原生导航 | 浏览器 |
| `cli-anything-calibre` | 用户 | 电子书库管理、元数据编辑、格式转换 | 需要操作 calibre 时 |
| `cli-anything-ccswitch` | 用户 | 管理 AI 编码工具配置 | 需要操作 ccswitch 时 |
| `cli-anything-chromadb` | 用户 | 向量数据库集合/文档/语义搜索管理（HTTP API v2） | 需要操作 chromadb 时 |
| `cli-anything-cloudanalyzer` | 用户 | 点云评估与 QA：27 命令 8 组（评估/轨迹/分割/质量门/基线/处理/可视化/REPL） | 需要操作 cloudanalyzer 时 |
| `cli-anything-cloudcompare` | 用户 | 3D 点云与网格处理：41 命令（采样/过滤/网格/ICP/变换/导出） | 需要操作 cloudcompare 时 |
| `cli-anything-comfyui` | 用户 | AI 图像生成工作流队列与管理 | 需要操作 comfyui 时 |
| `cli-anything-dify-workflow` | 用户 | 工作流 DSL CLI：创建/检查/验证/编辑/导出 | 需要操作 dify-workflow 时 |
| `cli-anything-drawio` | 用户 | 图表创建与编辑（.drawio 文件） | 需要操作 drawio 时 |
| `cli-anything-eez-studio` | 用户 | LVGL 嵌入式 UI 编辑、项目检查、真后端构建 | 需要操作 eez-studio 时 |
| `cli-anything-eth2-quickstart` | 用户 | 自动化部署硬化以太坊节点（执行+共识客户端、RPC、健康检查） | 需要操作 eth2-quickstart 时 |
| `cli-anything-exa` | 用户 | 网页搜索与内容检索工作流 | 需要操作 exa 时 |
| `cli-anything-firefly-iii` | 用户 | 个人财务管理 | 需要操作 firefly-iii 时 |
| `cli-anything-freecad` | 用户 | 参数化 3D CAD：258 命令覆盖全部工作台（Part/Sketcher/PartDesign/TechDraw/FEM 等） | 需要操作 freecad 时 |
| `cli-anything-gimp` | 用户 | 图像编辑（Pillow 后端） | 需要操作 gimp 时 |
| `cli-anything-godot` | 用户 | 游戏引擎项目管理、场景、导出、脚本执行 | 需要操作 godot 时 |
| `cli-anything-hermes` | 用户 | 为 Hermes 构建 CLI-Anything harness | 需要操作 hermes 时 |
| `cli-anything-inkscape` | 用户 | 矢量图形编辑 | 需要操作 inkscape 时 |
| `cli-anything-intelwatch` | 用户 | 竞争情报、M&amp;A 尽调、OSINT（Node.js/npx） | 需要操作 intelwatch 时 |
| `cli-anything-iterm2` | 用户 | 终端会话控制：发文本、读输出、窗口管理、tmux -CC、偏好设置 | 需要操作 iterm2 时 |
| `cli-anything-iterm2-ctl` | 用户 | 同上（独立封装） | iTerm2 高级 |
| `cli-anything-joplin` | 用户 | 笔记管理（真实 joplin 终端后端） | 需要操作 joplin 时 |
| `cli-anything-jumpserver` | 用户 | 堡垒机：资产/用户/权限/账号/会话/审计/运维 | 需要操作 jumpserver 时 |
| `cli-anything-kdenlive` | 用户 | 视频编辑 | 需要操作 kdenlive 时 |
| `cli-anything-krita` | 用户 | 数字绘画：项目/图层/滤镜/导出、批处理 | 需要操作 krita 时 |
| `cli-anything-libreoffice` | 用户 | 文档编辑（真实 ODF 文件） | 需要操作 libreoffice 时 |
| `cli-anything-live2d` | 用户 | Cubism 模型检查/校验/编辑/部署（.model3.json） | 需要操作 live2d 时 |
| `cli-anything-lldb` | 用户 | 有状态 LLDB 调试（Python API） | 需要操作 lldb 时 |
| `cli-anything-macrocli` | 用户 | GUI 宏：定义/列出/检查/执行参数化宏 | 需要操作 macrocli 时 |
| `cli-anything-mailchimp` | 用户 | 营销 API v3.0：303 命令 30 资源组 | 需要操作 mailchimp 时 |
| `cli-anything-mermaid` | 用户 | 图表创建/编辑/渲染（mermaid.ink 渲染） | 需要操作 mermaid 时 |
| `cli-anything-minimax` | 用户 | 聊天（MiniMax-M3/M2.7）与 speech-2.x TTS | 需要操作 minimax 时 |
| `cli-anything-mubu` | 用户 | 实时乐谱桥接 | 需要操作 mubu 时 |
| `cli-anything-musescore` | 用户 | 乐谱：转调、PDF/音频/MIDI 导出、分谱管理 | 需要操作 musescore 时 |
| `cli-anything-n8n` | 用户 | 工作流自动化：工作流/执行/凭证/变量/标签（Public API v1.1.1） | 需要操作 n8n 时 |
| `cli-anything-notebooklm` | 用户 | 列表笔记本、管理来源、提问、生成工件（实验性） | 需要操作 notebooklm 时 |
| `cli-anything-novita` | 用户 | OpenAI 兼容客户端：DeepSeek/GLM 等模型 | 需要操作 novita 时 |
| `cli-anything-nsight-graphics` | 用户 | Windows GPU 捕获与 Trace Summary 分析 | 需要操作 nsight-graphics 时 |
| `cli-anything-nslogger` | 用户 | 日志文件解析/过滤/导出/监控 | 需要操作 nslogger 时 |
| `cli-anything-obs-studio` | 用户 | 场景集合编辑（JSON） | 需要操作 obs-studio 时 |
| `cli-anything-obsidian` | 用户 | 知识库：笔记管理、搜索、Local REST API | 需要操作 obsidian 时 |
| `cli-anything-ollama` | 用户 | 本地 LLM：模型管理、推理、嵌入 | 需要操作 ollama 时 |
| `cli-anything-openrefine` | 用户 | 导入脏数据、JSON 操作历史、行检查、导出 | 需要操作 openrefine 时 |
| `cli-anything-openscreen` | 用户 | 录屏编辑：缩放/变速/修剪/裁剪/注释（JSON 项目格式 + ffmpeg） | 需要操作 openscreen 时 |
| `cli-anything-pm2` | 用户 | Node.js 进程管理：列表/启动/停止/重启/日志 | 需要操作 pm2 时 |
| `cli-anything-qgis` | 用户 | 项目/可写图层/要素/布局/导出 + qgis_process（真实 QGIS 运行时） | 需要操作 qgis 时 |
| `cli-anything-quietshrink` | 用户 | Apple Silicon HEVC 硬件编码压缩录屏（70-90% 体积，零 CPU 压力） | 需要操作 quietshrink 时 |
| `cli-anything-rekordbox` | 用户 | DJ 库与现场混音：SQLCipher 库访问 + 虚拟 MIDI | 需要操作 rekordbox 时 |
| `cli-anything-renderdoc` | 用户 | 图形调试捕获分析 | 需要操作 renderdoc 时 |
| `cli-anything-rms` | 用户 | 设备管理与监控 | 需要操作 rms 时 |
| `cli-anything-safari` | 用户 | 真实 Safari 浏览器自动化（safari-mcp，84 个工具 1:1 暴露） | 需要操作 safari 时 |
| `cli-anything-sbox` | 用户 | Source 2 游戏引擎：项目管理、场景/材质/本地化、C# 生成、资产图查询 | 需要操作 sbox 时 |
| `cli-anything-seaclip` | 用户 | 项目管理板：问题/管道/代理/调度/活动 | 需要操作 seaclip 时 |
| `cli-anything-shotcut` | 用户 | 视频编辑（MLT XML 格式） | 需要操作 shotcut 时 |
| `cli-anything-siyuan` | 用户 | 笔记本/文档/块管理、知识库搜索 | 思源笔记 |
| `cli-anything-slay-the-spire-ii` | 用户 | 真实游戏控制：本地桥接 mod HTTP API，战斗/导航/奖励 | 需要操作 slay-the-spire-ii 时 |
| `cli-anything-threemf` | 用户 | 网格几何编辑：圆柱孔检测/修复、3D 打印文件对比 | 需要操作 threemf 时 |
| `cli-anything-tigris` | 用户 | 对象存储：桶/对象/预签名 URL/快照/IAM（S3 兼容零出口费） | 需要操作 tigris 时 |
| `cli-anything-unimol-tools` | 用户 | 分子性质预测训练与推理工作流 | 需要操作 unimol-tools 时 |
| `cli-anything-unrealinsights` | 用户 | 捕获/检查 Trace Store、导出时序与计数器摘要 | 需要操作 unrealinsights 时 |
| `cli-anything-videocaptioner` | 用户 | AI 视频字幕：转写、翻译、烧录（免费 ASR） | 需要操作 videocaptioner 时 |
| `cli-anything-wavetone` | 用户 | 2.61 工作流控制（JSON manifest + 真实可执行） | 需要操作 wavetone 时 |
| `cli-anything-web-yu-pri` | 用户 | 日本邮政 Web 服务：驱动真实浏览器登录/检查/截图/dry-run/填表 | 需要操作 web-yu-pri 时 |
| `cli-anything-wiremock` | 用户 | HTTP mock 服务器管理 | 需要操作 wiremock 时 |
| `cli-anything-zoom` | 用户 | 会议管理、参与者、录制 | 需要操作 zoom 时 |
| `cli-anything-zotero` | 用户 | 文献管理 | 需要操作 zotero 时 |
| `cli-hub-meta-skill` | 用户 | 发现 Agent 原生 CLI：访问实时目录查找专业软件工具 | 发现 Agent 原生 CLI：访问实时 |
| `gstack` | 配置 | GStack 技能路由器 | "用 gstack"、"哪个技能合适" |
| `gstack-upgrade`（目录 `gstack/gstack-upgrade`） | 配置 | 升级 gstack | "升级 gstack" |
| `pi-agent` | 用户 | Pi 终端编码工具 | "用 Pi"、"Pi 技能" |

<a id="c-infra"></a>
### 3.18 部署与基础设施（11）

> CI/CD、云、容器、发布与可观测性。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `ci-cd-and-automation` | 用户 | CI/CD 管道自动化 | "配置 CI/CD" |
| `ci-fix` | 用户 | 诊断修复 GitHub Actions CI | "CI 红了"、"构建失败" |
| `cloud` | 用户 | Browser Use Cloud 文档参考：托管浏览器自动化 API 与 Python/TS SDK。 | 用 Browser Use Cloud API 时 |
| `deploy-to-vercel` | 用户 | 部署到 Vercel | "部署到 Vercel" |
| `devops-automation` | 用户 | DevOps/IT Ops 自动化：CI/CD、监控、事故与基础设施 | 做运维自动化时 |
| `modal` | 用户 | Modal 无服务器 Python | "部署到 Modal"、"GPU 推理" |
| `observability-and-instrumentation` | 用户 | 给代码加可观测性：日志、指标、追踪与告警。 | 加日志、指标或追踪时 |
| `shipping-and-launch` | 用户 | 生产发布准备 | "准备发布" |
| `terraform-style-check` | 用户 | Terraform 风格检查 | "Terraform 配置" |
| `vercel-cli-with-tokens` | 用户 | Token 认证部署 | "用 token 部署" |
| `x402` | 用户 | 用 Browser Use Cloud 的加密/USDC 钱包完成支付。 | 用 USDC 支付 Browser Use Cloud 时 |

<a id="c-security"></a>
### 3.19 安全与合规（8）

> 安全审计、隐私、认证、合同与合规。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `contract-review` | 用户 | 审查合同风险、完整性与可执行建议 | 审合同、NDA 或服务协议时 |
| `cookie-debugging` | 用户 | 用 DevTools 调试 cookie、会话、认证与同意 | 401/403 或会话问题时 |
| `git-guardrails-claude-code` | 用户 | 阻止危险 git 命令 | "Git 安全"、"防误操作" |
| `iso-standards-readiness` | 用户 | 整理并结构化审查 ISO 医疗器械/实验室体系合规就绪证据 | ISO 13485/14971/17025/15189、合规证据 |
| `Security Monitoring`（目录 `security-monitoring`） | 用户 | 自动化安全监控、威胁检测、响应与合规 | 做安全运营时 |
| `security-and-hardening` | 用户 | 代码加固 | "安全审查"、"加固" |
| `Suspicious Email Analyzer`（目录 `suspicious-email-analyzer`） | 用户 | 分析钓鱼、诈骗与安全威胁邮件 | 怀疑邮件可疑时 |
| `test-auth-bootstrap` | 配置 | 测试环境认证引导 | "测试被登录挡住" |

<a id="c-other"></a>
### 3.20 其他（4）

> 不属于以上主类的技能。

| 技能 | 来源 | 说明 | 触发 / 场景 |
| --- | --- | --- | --- |
| `nature-shared` | 用户 | Nature 技能共享参考包，不单独调用 | 其他 Nature 技能引用时 |
| `rpi` | 用户 | 仅在用户明确点名时使用 | 用户点名 rpi 时 |
| `teach` | 用户 | 教授新技能/概念 | "教我"、"解释一下" |
| `wait-what` | 用户 | 让上一条没听懂的消息重新讲一遍 | 重讲、没听懂 |

<a id="dedupe"></a>
## 4. 去重记录

去重键是 frontmatter 的 `name`。优先级：项目内 > 内置 > 用户 > 配置；同优先级保留路径最短的副本。

| 技能 | 保留 | 删除的重复副本 | 理由 |
| --- | --- | --- | --- |
| `browser-harness` | 用户 `~/.agents/skills/browser-harness/SKILL.md` | 同目录下 `skills/browser-harness`、`src/browser_harness` 两个副本 | 同一技能的三层副本，保留顶层入口 |
| `test-driven-development` | 内置 `~/.omp/plugins/node_modules/superpowers/skills/test-driven-development/SKILL.md` | 用户 `~/.agents/skills/test-driven-development/SKILL.md` | OMP 当前使用的内置版本优先 |

没有把“名字不同但主题相近”的技能强行合并；只有同一 `name` 的副本被折叠。

<a id="sources"></a>
## 5. 来源与路径

| 标记 | 根目录 | 路径格式 |
| --- | --- | --- |
| 内置 | `~/.omp/plugins/node_modules/superpowers/skills` | `<根目录>/<目录>/SKILL.md` |
| 用户 | `~/.agents/skills` | `<根目录>/<目录>/SKILL.md` |
| 配置 | `~/.config/opencode/skills` | `<根目录>/<目录>/SKILL.md` |

目录默认与技能名同 slug；表内技能名后标注 `（目录 …）` 的，表示目录名与技能名不同。

<a id="maintain"></a>
## 6. 维护规则

1. 重新扫描四个来源目录，按 frontmatter `name` 去重。
2. 只保留磁盘上存在的技能；删除的技能直接删掉，不留“历史条目”。
3. 中文说明只写用途与触发场景，不复述英文原文；细节以对应 `SKILL.md` 为准。
4. 新增技能后同步更新分类、快速查找和来源计数。
5. 本文件是索引，不是运行时注册表。
