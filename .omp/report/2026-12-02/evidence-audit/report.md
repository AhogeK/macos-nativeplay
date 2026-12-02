# HDR 修复依据审计

Coverage: standard tier · rounds 0–4 · routes: read(Apple DocC/WWDC), bash(local repo/log), git, user · 23 rows, 18 verified, 3 unverified, 2 skipped · classes: code, docs, archives, logs, repo-docs, tests, local-analysis, reports; missing: independent HDR capture/benchmark · lineages: repo, vendor, user, observation · q1=6 / q2=5 / q3=6 / q4=6 rows · floor met on counts; the 3 unverified rows are excluded from conclusions.

## 1. Scope

审计对象是当前未提交的两条 HDR 修复，而不是整个播放器：

1. EDR headroom 高光压缩：`RenderShaderSource.swift` 的 `hdrMapToHeadroom`。
2. HDR 插帧配对表示统一：`FrameInterpolator.swift` 同时把 real/interpolated 两半 upshift 到 P010。

假设：问题发生在 2026-12-02 的 `develop` 工作区，HEAD 为 `00ccc3a`；HDR 源是 10-bit `x420`，VT 低延迟插帧只接受 8-bit `420v`。会改变结论的事实：新的运行日志证明 `hdr 1` 的插帧对与 HDR 静态旁路行为，或用户提供同一画面的 HDR 像素级对比。

## 2. Answer

**EDR headroom 修复：中等偏高置信度，方向有依据，但仍未完成像素级验证。** Apple 文档明确 `CAEDRMetadata` 的 `opticalOutputScale=100` 表示 buffer `1.0 = 100 nits`，且系统 tone mapper 会按 metadata 处理；本机日志显示当前 EDR headroom 只有 `1.200`，而代码使用 `maxLuminance: 1000`。这支持“高光被系统压缩，白边可能变脏”的假设。  
**HDR 插帧配对修复：低到中等置信度，机制有依据，根因未被证实。** 基线代码确实把 upshift 后的 interpolated half 与原始 10-bit real half 配对；历史报告确实把 8-bit proxy / 10-bit native 交替与**静态字体闪动**联系起来；LUT round-trip 也证明 proxy 不是恒等变换（875 个 code，最大 4 个 10-bit code 误差）。但没有任何当前 HDR `hdr 1` 日志、帧 dump 或像素对比证明这套配对会造成**运动 ghosting**。项目记忆反而把运动 tearing 归因于 raw-frame blending，而不是 proxy/native 交替。

因此：**不能把这次配对修改称为已验证的根因修复；它是机制合理、证据不足的实验性修复。** 用户没有测试前，不应声称“已解决”。

## 3. Evidence table

| # | q | claim | class | where | source | lineage | status |
|---:|---|---|---|---|---|---|---|
| 1 | q1 | 基线 00ccc3a 的 HDR real half 直接使用原始 10-bit buffer | observation | `self.onOutput?(Output(interpolated: interpolated, real: pixelBuffer,` | `git show 00ccc3a:Sources/PS5Stream/FrameInterpolator.swift` | repo | supported |
| 2 | q1 | 当前修复把 real/interpolated 都 upshift 到 P010 | primary | `realForOutput = hdrReal` | `/Users/ahogek/ghq/github.com/AhogeK/macos-nativeplay/Sources/PS5Stream/FrameInterpolator.swift` | repo | unverified* |
| 3 | q1 | Renderer 按 interpolated → real 连续入队 | primary | `enqueue(output.interpolated, decodeAt: output.interpolatedPTS.seconds,` | `/Users/ahogek/ghq/github.com/AhogeK/macos-nativeplay/Sources/PS5Stream/Renderer.swift` | repo | supported |
| 4 | q1 | 历史报告描述 proxy/native 逐拍交替 | memory | `每一拍都在 8-bit 量化加 VT PQ 域重采样帧与 10-bit 原生解码帧之间交替。` | `.omp/report/archive/2026-12-01/hdr-frame-generation-static-bypass-fix.md` | user/report | supported |
| 5 | q2 | 2026-12-01 报告把 60 Hz 字体闪动归因于 proxy/native 交替，但真机复验仍待执行 | memory | `真机复验：待用户执行` | `.omp/report/archive/2026-12-01/hdr-frame-generation-static-bypass-fix.md` | report | supported |
| 6 | q2 | 用户再次报告 HDR 插帧后重影/跳闪 | anecdote | `hdr还有个老问题回归，插帧后又是会重影跳闪` | user message m20849/m20868 | user | supported |
| 7 | q2 | 当前日志没有 HDR 插帧或 static-bypass 证据 | observation | `result: (no output; current log contains only hdr 0 interpolation lines)` | `.omp/report/2026-12-02/evidence-audit/observations.txt` | observation | supported |
| 8 | q3 | Apple: `opticalOutputScale=100` 时 buffer 1.0 = 100 nits，超过 maxNits 可能被 clamp | primary | `if the optical output scale is 100, then a value of 1.0 is assumed to be 100 nits.` | Apple CAEDRMetadata DocC | vendor | supported |
| 9 | q3 | Apple: 渲染值必须与 EDR metadata 一致，系统会做 tone mapping | primary | `Your rendering code needs to generate pixel values consistent with the EDR metadata object.` | Apple “Using system tone mapping” | vendor | supported |
| 10 | q3 | 当前日志：headroom 1.2，metadata max 1000 nits / scale 100 | observation | `render: EDR headroom current=1.200 potential=16.000 screen=Built-in Retina Display` | `observations.txt` | observation | supported |
| 11 | q4 | VT 低延迟插帧需要 source + previous，做二者之间的 temporal interpolation | primary | `This processor requires a source frame and a previous frame.` | Apple VTLowLatencyFrameInterpolationConfiguration.md | vendor | supported |
| 12 | q4 | VT 要求 process 期间 buffers 与 attachments 不被修改 | primary | `all buffers passed to the processWithParameters interface are unmodified (including attachments)` | Apple VTFrameProcessor.md | vendor | supported |
| 13 | q4 | Proxy LUT 不是恒等变换，875 个 code 最大误差 4 个 10-bit code | observation | `roundtrip samples 875 max_error 4 mean_error 1.1748571428571428` | `observations.txt` | observation | supported |
| 14 | q4 | 项目知识把 motion tearing 归因于 raw-frame blending，而非 proxy/native 交替 | primary | `tearing was tied to raw-frame blending; static font flicker was tied to alternating proxy and native presentation.` | `memory-bank/domains/frame-generation/meta.md` | repo | supported |

\* `verify_sources.mjs` 对 Swift 文件做 HTML 标签归一化，误删了含泛型尖括号的代码段；quote 在文件中存在，但不能作为唯一证据。完整 23 行表见 `evidence-table.md`，原始 ledger 见 `evidence.jsonl`。

## 4. Contradictions and gaps

- **最强反证**：`memory-bank/domains/frame-generation/meta.md` 把 HDR motion tearing 归因于 raw-frame blending；本次修补的是 proxy/native 配对表示，不能自动推出它会修复运动 ghosting。
- **缺少当前 HDR 运行证据**：`~/Library/Logs/PS5Stream.log` 当前只有 `hdr 0` 的 `fi: interpolated`，没有 `hdr 1`、`fi: static bypass`、配对 PTS 或帧 dump。
- **VT 文档缺口**：Apple 的 `VTFrameRateConversionParameters` 明确要求 source/reference 同 pixel format；低延迟 processor 文档没有找到等价句子。不能把前者当作低延迟 API 的直接契约。
- **新问题（未纳入本审计）**：用户 m20987 报告 SDR + Clear 4K + 帧生成偶发画面抖一下；目前没有日志/复现，属于独立 gap，不应混入本次 HDR 结论。
- 关闭 gap 的最小命令：
  - 一次 HDR 帧生成会话后保存 `~/Library/Logs/PS5Stream.log`，筛选 `fi: interpolated.*hdr 1`、`fi: static bypass`、`render: fit`。
  - 用现有 frame dump 或新增诊断记录 real/interpolated 的 pixel format、PTS、SAD，比较两半是否同域。
  - SDR 抖动单独记录 `render: emit gap`、heartbeat 的 `throttle/pending`、`present cb/fb` 与 `fi` 行。

## 5. Freshness audit

- Apple WWDC21 EDR：2021-06-10，仍是当前 EDR 约定；Apple DocC 2026 页面一致。
- Apple CAEDRMetadata / Metal tone-mapping / VTFrameProcessor：DocC 2026，当前 SDK 可读。
- 本地历史报告：2026-12-01，明确是 draft，且真机复验未完成。
- 本地代码：2026-12-02 工作区，HEAD `00ccc3a`；修复本身未提交。

## 6. Alternatives and counter-case

1. **禁用 HDR frame generation**：最安全，直接消除 proxy/native 配对风险；代价是 HDR 没有 60→120。
2. **保留 real-only + static bypass**：不引入 proxy-upshifted real half；代价是运动画面没有插帧收益。
3. **当前配对统一方案**：机制最直接，但没有 HDR 实机/像素证据；需要测试。
4. **先修 EDR tone mapping，暂不动 frame pairing**：EDR 白边有 Apple 文档和 A/B 支持，风险低于 pairing 改动。

## 7. Local facts and artifacts

- HEAD：`00ccc3a3a8e0ae89815756685ccd94bf55b9ecbb`；工作区有未提交修改。
- 关键代码：`Sources/PS5Stream/FrameInterpolator.swift:303-347`，`Sources/FramePlanning/FrameGenerationSource.swift:143-172`，`Sources/RenderShaders/RenderShaderSource.swift:41-55`。
- 审计产物：
  - `.omp/report/2026-12-02/evidence-audit/evidence.jsonl`
  - `.omp/report/2026-12-02/evidence-audit/evidence-table.md`
  - `.omp/report/2026-12-02/evidence-audit/observations.txt`
  - `.omp/report/2026-12-02/evidence-audit/routes.txt`
  - `.omp/report/2026-12-02/evidence-audit/coverage.txt`
  - `.omp/report/2026-12-02/evidence-audit/verification.txt`

## 8. Action

1. **不要提交或发布**这次 pairing 修改；标记为实验性。
2. 若继续 HDR 插帧：先采集一次 `hdr 1` 的配对日志/frame dump，确认两半 pixel format、PTS、attachments；没有这项证据就不再加修复。
3. 先验证 EDR 白边修复：它比 pairing 修复有更强的 Apple 文档与 A/B 依据。
4. SDR 抖动另开一条调查，只采 `emit gap`、`throttle/pending`、`present cb/fb`，不要和 HDR ghosting 混在一起。
5. 若需要可发布版本，优先选择“HDR 插帧关闭”这一保守路径，直到证据闭环。
