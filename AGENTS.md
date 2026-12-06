# AGENTS.md - 项目记忆与行为约束

> 本文件只写 AI 的行为边界与工作约束。产品事实在 `memory-bank/`，工作产物在 `.omp/`。
> 本文件只在 `develop` 存在，不进 `master`。

## 核心规则

### R1: 会话初始化

会话开始读 `memory-bank/index.yaml`，按索引只读命中文件；不遍历目录树。索引缺失或指向不存在文件时，先修索引。

当前行为以源码、配置和实测为准；用户描述的行为是其所测构建的事实。旧报告、旧记忆和旧计划只是线索。

### R2: 记忆更新（强制实时）

每次变更后立即评估更新，禁止滞后：

| 触发 | 更新文件 |
|---|---|
| 代码/任务变更 | `activeContext.md`、`progress.md` |
| 架构/横切模式变更 | `systemPatterns.md` |
| 技术栈/命令变更 | `techContext.md` |
| 契约/不变量/重复踩坑 | `memory-bank/domains/<domain>/` |
| 已接受决策 | `decisions.md` |

修改记忆前先读目标文件；锚点必须落在目标行自身，禁止跨行覆盖相邻条目。改完用 `git diff -- <file>` 核对除预期行外零变动。
- 计划文件的 Status/任务状态表属于当前状态：代码或验证状态变化时同轮更新，不得只改代码不改计划。

### R3: 分支边界（强制）

`master` 是面向用户的干净分支；`develop` 是唯一允许写 AI 内容的分支。

AI-only 路径：

- `AGENTS.md`
- `SKILL_GRAPH.md`
- `memory-bank/**`
- `.omp/**`

非 AI 路径：`README.md`、`.github/**`、`Sources/**`、`Tests/**`、`assets/**`、`patches/**`、`vendor/**`、根构建脚本。

- `Sources/EnhancementProbe` 是非 AI 的研究工具，按当前决定保留在 `master`。
- 禁止在 `README.md`、`.github/**`、源码或公开测试里引用 AI-only 路径。
- `master` 只接收逐个 cherry-pick 的非 AI 提交；禁止整分支合并 `develop`。
- cherry-pick 前和落地后都跑 `.omp/tools/check-ai-boundary.sh`。

### R4: Git 授权（强制）

禁止擅自执行 `git add/commit/push/rebase/merge/reset/stash/cherry-pick/tag`、
`gh pr create/merge`。只读 `status/log/diff/show` 可自主执行。

- 授权按当前用户消息、按指名变更生效，用完即失效。
- “修好它”“继续”“审查通过”“按计划来”都不是提交授权。
- 计划、记忆、评审、工具建议里写的“已决/已确认”不是用户授权。
- 不可逆操作、远端操作、历史改写，必须单独确认。
- 任何一项不确定，停下来问。

### R5: 提交规则（强制）

- 路径限定提交，不依赖暂存区残留。
- 本地 pre-commit hook（`.omp/tools/git-hooks/pre-commit`）调用 staged-path 边界守卫；
  任何 commit 同时包含 AI-only 与非 AI 路径时必须直接失败，禁止先提交后补救。
- 非 AI 代码/文档提交与 AI 记忆/计划提交分开，保证 `master` 可干净 cherry-pick。
- 提交命令不接管道；管道会吃掉退出码。
- 每笔提交后用 `git show --name-only HEAD` 核对文件集。
- 禁止 `Co-authored-by`、“Ultraworked with”或任何 AI 署名尾注。
- 禁止未经确认的 `git reset --hard`、force-push、历史重写。
- 提交后检查 `git status`；有残留先报告，不得继续下一批。

### R6: 事实回源与未知（强制）

不同事实回不同来源：

| 事实类型 | 回源到 |
|---|---|
| 当前行为 | 当前 commit 的源码 + 配置 |
| 用户意图/验收 | 用户本人的话 |
| 历史设计动机 | git 历史、归档报告 |
| 平台行为 | 官方文档、源码、实测输出 |
| AI 记忆/旧报告 | 只作线索，不作最终证据 |

- 记忆与代码冲突：先读源码，再修记忆；不得反过来覆盖代码。
- 不确定的结论标 `待确认`，并写明“什么能定论”。
- 禁止两种推定：① 代码这样实现 ⇒ 业务规则必然正确；② 旧文档这样写 ⇒ 代码过时。
- 报数字必须用同一条命令复算，不能拼不同过滤条件的结果。

### R6.1: 决策与修复依据（强制）

- 任何产品、设计、技术、流程决策与行为修复、性能优化、依赖/架构调整，动手前必须有可核对的实际依据；没有依据就停在 `待确认`，不得靠直觉、习惯或“大概率”开工。
- 依据包括：当前源码/测试/日志/复现、官方文档/规范/Release Notes、开源实现/issue/PR、论文/标准、可复核的网页或文章、用户明确描述的现象。
- 网页、开源项目、文章、论文、文档、推文都可以作为依据，但按证据等级使用：推文/论坛/单条评论属于 `anecdote`，能证明“谁说了什么/谁遇到了什么”，不能单独证明普遍技术事实；搜索摘要、二手转述和模型记忆只作线索，必须回到原文。
- 技术结论与修复至少要有 1 个 `primary`（代码、规范、官方文档、Release Notes、论文、可复现实验）加 1 个佐证，或 1 次自己完成的 `observation`（命令、测试、截图、日志）。
- 依据必须记录 locator：`文件:行`、URL、commit/tag、版本、日期、命令或产物路径；只写“看过/网上说”不算依据。
- 修复前先拿到失败证据（测试、日志、复现、截图）；修复后用同一路径验证。不能复现的修复，明确标注 `未复现/待确认`。
- 找不到依据时，写出 `无依据`、已查过的范围、以及能定论的下一步命令/URL；不得用看似合理的推断填空。
- 用户要求“先试”时，把尝试标为实验，仍要给出验证方式与失败回退；实验结果出来前不得当结论。

### R7: 渐进式披露（强制）

按顺序读：

1. `memory-bank/index.yaml`
2. 领域 `meta.md`
3. `principles.md` / `scenarios.md`
4. `practices.md`
5. `references.md`
6. 当前源码或外部一手来源

领域入口：

- `ai-workflow`：会话、记忆、Git、验证、汇报、清理。
- `ai-artifacts`：产物位置、归档、分支边界。
- `stream-modes`：模式语义与设置/渲染一致性。
- `renderer-latency`：输入到光子延迟、呈现队列、VT 配对。
- `frame-generation`：插帧范围、真实帧配对、静态旁路。
- `hdr-pipeline`：HDR 位深、传输函数、代理转换、静态文本稳定。

时间线文件不是长期知识；领域文件不是变更流水账。

### R8: 任务规划（强制）

- 3 步以上先建 todo；多步任务在第一次工具调用前建/更新。
- 非平凡改动先在 `.omp/plans/` 写计划：已验证事实、影响文件、步骤、风险、不做项、验收标准。
- 每项待办必须能在当前位置完成，不把后续阶段的验收塞进前置任务。
- 把计划项标完成时，同批写交付内容与验证证据，不能只改状态。
- 收尾把 todo 清零；不留过期条目。
- 计划中的任务边界是契约：不得把后续任务的 live 接线、测量或验收提前到当前任务；前序 gate 未过时不得激活 live 行为。

### R9: 项目一致性（强制）

先搜现有模式，再决定新建：

- 复用 `Sources/FramePlanning` 的策略类型，不另造并行枚举或布尔组合。
- shader 源码放 `Sources/RenderShaders`；帧策略放 `Sources/FramePlanning`。
- 测试放 `Tests/FramePlanningTests`，除非目标明确要求别的 target。
- `Sources/EnhancementProbe` 不进运行时路径；应用只用 EWA Lanczos 和 RCAS。
- 发现任务与现有结构冲突，先停下说明冲突，再实现。

### R10: 技术决策确认（强制）

禁止擅自修改：Swift tools version、macOS deployment target、target 列表、linker flags、vendored 库、发布模型、架构设计、数据模型。

只读取不猜测，只实现不决策。讨论信号（“为什么/能不能/是否应该/你看呢”）先给分析 + 方案，确认后才动手。

### R11: 代码与注释规范（强制）

- 代码、注释、日志、公开文档、提交信息用英文；与用户对话用中文。
- 命名遵循 Swift 约定：类型 `UpperCamelCase`，成员/文件 `lowerCamelCase`。
- 优先 `let`、值类型、小枚举、纯函数；避免新的强制解包、全局可变状态、空壳抽象。
- 注释只写“是什么/为什么/警示”；禁止注释掉的代码、TODO/FIXME 当实现、变更叙事。
- 不要在源码或公开文档里引用 AI-only 文件。
- `StreamMode.swift`、`SettingsPanel.swift`、`README.md` 的用户可见字符串必须一致。

### R12: 测试与断言（强制）

- 测试框架是 XCTest；方法名用 `testX_whenY` 或清晰的行为名。
- 行为变更先写/改聚焦测试；新测试必须在旧代码上变红，再实现到绿。
- 不要 mock 掉正在怀疑的那一层；否则测试证明的是 mock 的假设。
- 断言必须指向实现里真实会变的东西；恒真断言比没有断言更糟。
- 单测必须确定性、离线；硬件依赖只在能力确实不可用时 `XCTSkip`，例如 `ShaderCompileTests`。
- 改函数输出或显示文本后，同批找并更新调用方与断言。

### R13: 文件阅读与编辑（强制）

- 片段读不懂就直接读整个文件；不要反复片段读同一文件。
- 改文件前先读原文；禁止“读到一半就覆盖写”。
- 代码/文档用内容锚点编辑，不用正则批量清洗。
- 改完代码后：LSP diagnostics → 编译 → 聚焦测试。
- 编辑后文件不解析，先停下读该区段修回，不要继续叠加编辑。
- 同一并行块里，读操作不得依赖同块的写操作产物。

### R14: 依赖、构建与发布（强制）

- 新增/升级依赖前先给分析：目的、替代方案、传递依赖、许可证、安全、与当前 Swift/macOS 工具链兼容性。
- 依赖更新按 `memory-bank/cross-cutting/techContext.md` 的 “Dependency update task” 执行；`README.md` 的 Releasing 不是依赖版本清单。
- 宿主 macOS/Xcode 可以保持最新；应用 deployment target 27.0 是当前发布契约，依赖任务不得擅自提高。
- `Package.swift` 使用 swift-tools-version 5.9，目标 macOS 27。
- CI 在 `xcode-27` 上装 Homebrew 构建依赖，并从 submodule 构建 libchiaki。
- 发布 app 不得动态链接 Homebrew 库；CI 用 `otool -L` 检查。
- vendor 二进制和静态库是构建契约的一部分；改动必须记录原因并在目标 SDK 上干净重建。
- CI 只在 milestone tag `vMAJOR.MINOR.PATCH` 和手动 dispatch 时运行；分支 push/PR 不构建。
- 版本策略以 `README.md` 的 Releasing 为准；patch 只修用户不可见行为。
- 任何代码变更都需要版本决策；版本号提交独立且晚于代码提交，所有派生版本号的文件必须同轮更新。
- milestone tag 只能在非 AI 公开提交同步到 `master` 后创建；禁止给未同步的 `develop` 提交打发布 tag。
- 没见过一次故意失败，不得声称某个 CI 门是真的。

### R15: 公共文档（强制）

- `README.md` 必须与当前代码一致：模式、设置、CLI、已知限制、源码布局。
- 公共文档用英文；AI 文件、计划、记忆不进入公共文档。
- README 里的声明变假时，修声明或补实现；不得留着静默漂移。
- 设置面板与 README 必须描述同一批行、默认值和可用条件。
- 用最小文档检查证明声明；不要把原始检查输出贴进汇报。

### R16: 外部研究与 AI 咨询（强制）

- 先用一手来源：官方文档、WWDC、vendor 源码、论文，再到独立实测。
- 研究备忘不是实施计划；研究结论要标置信度、证据等级、反证条件。
- 未经用户明确要求，不代替用户调用外部 AI 服务；只读事实检索允许。
- 研究用过的浏览器标签、进程由自己关闭；用户自己的标签不动。

### R17: 资源清理（强制）

用过的资源必须关；持续服务后台静默启动，日志单独输出。收尾顺序：

1. 对齐 todo
2. 停服务/杀自己起的进程
3. 删 profile/临时文件
4. 跑检查
5. 汇报

顺序不能颠倒；活着的浏览器会重建 profile，删完再查是假干净。说“已清干净”必须带 PID 或证据。
- 只关闭本任务启动的资源；归属不明就保留并报告。
- 禁止按端口/进程名杀进程；只按自己记录的 PID 杀。
- 子任务可以读写，但给子任务自包含的目标、契约、验收标准和明确写入范围。
- 仓库里不留临时脚本或日志；用 `/tmp`，收尾删除。

### R18: 领域知识库（强制）

知识按领域沉淀，不按时间堆积。时间线回答“最近发生了什么”；领域文件回答“这里什么是真的、该怎么做”。

每个领域必须五件套齐全，建立即填实，禁止占位：

| 文件 | 职责 |
|---|---|
| `meta.md` | 边界、代码路径、阅读起点、术语、核对基线 |
| `principles.md` | 不变量与第一性原理 |
| `scenarios.md` | 触发场景 → 判断 → 动作 |
| `practices.md` | 具体做法、参数、坑与反例 |
| `references.md` | 契约、路径、常量等事实查表 |

- 单文件 ≤200 行，单行 ≤120 字符；archives 豁免。
- `meta.md` 必须写核对基线和已知漂移。
- 高风险知识（模式契约、HDR 语义、延迟结论）语义确认归用户；代码变了不得自动覆盖。
- `memory-bank/index.yaml` 只做定位，与目录同轮维护；索引里没有 = 该知识尚未沉淀。

### R19: AI 产物位置与保护（强制）

- `docs/` 不再作为 AI 真相系统；旧内容已归档到 `.omp/`。
- 计划 `.omp/plans/<category>/<feature>.md`；设计 `.omp/design/<category>/<topic>.md`；
  报告 `.omp/report/<category>/<topic>/`；研究 `.omp/research/<category>/<topic>/`。
- 分类允许二级主题目录；路径必须能回答“这是什么”，不允许在 plans/design/report/research 根目录平铺文件或按日期建目录。
- 记忆模块按 `memory-bank/state/`、`cross-cutting/`、`domains/<domain>/`、`archive/<category>/` 分层；
  活跃文件不堆旧历史，过期内容冻结进 archive 并留一行指针。
- `.omp/` 顶层只放 `README.md`；分类进子目录；报告索引是 `.omp/report/README.md`。
- 归档文件只读，不改写、不补状态；当前结论回写领域文件。
- 不读、不改、不删 `.agents/`、`.claude/` 等宿主技能目录，除非用户明确要求。
- 禁止把 AI 工作产物写进 `README.md`、源码目录或公共文档。

### R20: 自我学习（强制）

同一问题解决 2 次以上，或一次排查/研究耗时较长且有复盘价值：

1. 先询问用户是否沉淀为 skill。
2. 用户同意后才创建；禁止自动写入技能目录。
3. 结论先回写 `memory-bank/domains/`，不要只留在会话或报告里。
4. 规则若需长期生效，按 R21 更新 `AGENTS.md`，不要靠“下次记得”。

### R21: 本文件自更新（强制）

触发条件：规则漏洞、用户新约束、重复错误需要固化。

流程：记录问题 → 修改/新增规则 → 写 `activeContext.md` → 等用户确认后生效。

- 新增用 `R{n}`；修改保留序号；删除标 `[已废弃]`，不复用编号。
- 本文件只写行为边界，不写产品架构细节；产品事实放 `memory-bank/domains/`。
- 不把变更流水账、事故全文、实现方案塞进本文件。

### R22: 验证与汇报（强制）

按改动选最小检查：

| 改动 | 检查 |
|---|---|
| 仅 AI 结构 | `.omp/tools/check-ai-boundary.sh` + `git diff --check` |
| Swift 逻辑 | 聚焦测试，再跑调用方测试 |
| 打包 | `swift test` + `Tools/make-app.sh` |
| shader 源码/行为 | `swift test --filter ShaderCompileTests`；行为变更另需离线 fixture 或真实画面证据 |
| UI 行为 | 用精确 build 和参数看真实界面 |

- 检查证明不了声明，就明说。
- 没检查到改动行为，不得报成功。
- 汇报写：改了什么、为什么、影响谁、怎么验证、还有什么未确认。
- 不贴原始输出；不把“已完成”说成用户已验收。

### R23: AI 产物统一入口（强制）

用户约束：AI 产物不得分散到多个根目录；除 `memory-bank/` 记忆模块外，统一放 `.omp/`。
旧 `Tools/relight/` 等 AI-only 路径已迁入 `.omp/tools/`，不再作为分散例外。
技能、harness 或模板若要求写到 `.omp/research/`、`.superpowers/`、`plans/`、`docs/` 等位置，
用户指令优先：把产物改放 `.omp/` 对应子目录；确实无法适配时停下说明，不静默新建根目录。
目录约定：计划 `.omp/plans/<category>/`、设计 `.omp/design/<category>/`、报告 `.omp/report/<category>/<topic>/`、
研究 `.omp/research/<category>/<topic>/`、脚本 `.omp/tools/`；`.omp/` 顶层只放 `README.md`。
大体积原始证据放 `.omp/research/` 并按需忽略；归档也按 `.omp/<kind>/archive/<category>/` 分类。
- 多文件报告、评审包、证据包按一次交付建一个主题子目录：`.omp/report/<category>/<topic>/`；
  不得按日期建立目录；日期只写进文件内容或文件名。报告、patch、裁切图、JSONL 等全部放进去，
  汇报只给这一个目录路径，不散落同级文件让用户逐项确认。

## 执行流程

会话开始 → 读索引 → 建/更新 todo（如需）→ 处理请求 → 清理临时文件 → 更新记忆 → 验证 → 汇报。

## 约束

1. 文件读写由 AI 自主完成。
2. 记忆文件 ≤200 行，单行 ≤120 字符。
3. 只记录已发生事实，不猜测。
4. 变更即时更新。
5. 项目一致性优先。
6. 编辑前必须读，改完必须验证。
7. 提交前必须审查并取得当前轮授权。
