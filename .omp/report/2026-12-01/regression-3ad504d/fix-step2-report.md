# 修复方案报告：低延迟 / 插帧显式互斥 + HDR 静态滞回

日期：2026-12-01 · 状态：方案确认，未改代码

## 0. 对上一轮止血修复的评估

上一轮止血修复（当前工作树中未提交的 5 个文件）仍然保留，不回滚：

- 删除 `minimumMotionThreshold = 0.002`
- 删除 HDR raw 对齐/混合/平滑，改为纯 inverse LUT + chroma `code8 << 8`
- 将 `adaptSource` 移出锁内，避免锁内 CPU plane 转换
- 加入 stale generation guard，避免旧帧覆盖新帧的 previous

用户实测结果：

- HDR 运动断层消失
- HDR 静态字体闪烁严重
- SDR 低延迟未改善，甚至略高

结论：止血修复方向正确，但把“插帧 + 低延迟 + 4K 清晰”当成同一模式继续调参是错误姿态。必须承认插帧与低延迟存在物理/实现层冲突，把它们做成显式互斥产品状态。

## 1. 产品决策

最终目标是：`画面清晰超分能足够接近 4K 原生，且延迟低，且实现插帧`。

不能用一个开关组合同时承诺“最低延迟”和“插帧”。插帧需要至少当前帧到达后才能产出位于两帧之间的中间帧；低延迟要求当前帧尽快直接呈现。两者同时开启时，当前实现中 `lowLatency` presenter 被关闭，队列扩大到 8，真实帧仍变成分对输入，因此不是低延迟模式。

决定采用两个明确状态：

| 模式 | 设置 | 行为 | 画面 |
|---|---|---|---|
| Low Latency | `lowLatency = ON` | 自动抑制 Frame gen；使用 low-latency presenter；队列小；不做 VT 配对 | 4K Clear 超分，接近 4K 原生，低延迟 |
| Frame Generation | `frameGeneration = ON`，`lowLatency = OFF` | 固定节拍 VT 插帧；接受 1–2 帧固有延迟；不使用 low-latency presenter | 4K Clear 超分 + 插值，流畅优先 |

关键修正：

- 不再用 lowLatency 去“修饰”插帧模式。
- 不再因分辨率或 HDR/SDR 阻止帧生成；只因模式冲突抑制。
- Native / 1440p / 4K 仍由 Resolution 控制；清晰度由 4K Clear 提供。

## 2. 研究依据

### 2.1 本地代码证据

- `Sources/PS5Stream/Renderer.swift:524-528`: `guard low, !paused, !generationActive else { return }` —— 插帧开启时 low-latency presenter 直接不工作。
- `Sources/PS5Stream/Renderer.swift:604-620`: `setLowLatency` 只改同步策略、presentation gate、pacer 和队列；不停止插帧。
- `Sources/FramePlanning/FrameGenerationPlan.swift:34-41`: 插帧开启时 `realOnlyOutputCount = 2`、`queueLimit = 8`；低延迟关闭插帧时分别为 1、3。
- `.omp/report/2026-12-01/frame-generation-lock-read-cleanup.md:337`: 基线 SDR 插帧在真机 PS5 上 `115–120 FPS`、`FI 13.9–14.2 ms`，说明插帧本身有固有延迟，不是阶段一删除阈值能消除的。
- 用户实测：阶段一修复后 SDR 低延迟未下降，HDR 运动断层消失但静态字体闪烁严重。

### 2.2 Apple 官方文档证据

- `VTLowLatencyFrameInterpolationConfiguration` 官方只描述低延迟插值配置，没有承诺 HDR/x420 零延迟或无伪影。
- `supportedPixelFormats` 是运行时像素格式列表；`sourcePixelBufferAttributes` 是像素缓冲要求，不是画质/延迟承诺。
- `kCVImageBufferTransferFunctionKey` 描述的是图像实际色调映射；只改 tag 不等于完成 HDR 转换。
- Apple Dolby Vision 指南说明 HDR→SDR 需要 color-space conversion 和 bit-depth conversion，不能只改 transfer tag。

### 2.3 论文/开源/行业资料证据

- 插帧算法本质需要相邻两帧估计中间帧，输出通常滞后于最新输入；这是“插帧”与“最低延迟”冲突的算法层原因。
- 游戏/播放器中常见的 frame generation 与 low latency 是不同策略：前者追求平滑度并接受队列/预测代价，后者减少缓冲并直接呈现最新帧。
- 本地已有 baseline 实测比公开宣传口径更可信；公开资料只用于确认方向，不用于替代真机数据。

## 3. 阶段二修复内容

### 3.1 显式模式状态机

改动位置：

- `Sources/PS5Stream/SettingsPanel.swift`
  - 在 `refresh()` 里计算 effective frame generation：
    - `effectiveFrameGeneration = v.frameGeneration && !v.lowLatency`
    - 不按 HDR/SDR、Native/4K 屏蔽。
  - Frame Gen 行显示真实状态：
    - 用户开了但被低延迟抑制：`On · suppressed by Low Latency`
    - 真正工作：`On · 118–120 FPS (SDR/HDR)`
  - Low Latency 行显示真实状态：
    - `On · frame gen suppressed`
  - 更新 `frameGenerationNote`、`lowLatencyNote`，不要只改按钮颜色。
- `Sources/PS5Stream/Renderer.swift`
  - `isFrameGenerationActive` 改为 `frameGeneration && !lowLatency`。
  - `setLowLatency(true)`：若插帧正在运行，停止 interpolator、清空生成器状态、reset pipeline。
  - `setLowLatency(false)`：若用户偏好 `frameGeneration == true`，启动 interpolator、reset pipeline。
  - `setFrameGeneration(true)`：若 `lowLatency == true`，保持用户偏好但不启动；UI 说明被抑制。
  - `setFrameGeneration(false)`：停止 interpolator。
  - HUD 的 `FI` / `Queue` / `Pacer` 只反映真实生效状态。

### 3.2 HDR 静态字体滞回

改动位置：

- `Sources/FramePlanning/FrameGenerationPlan.swift`
  - 新增纯函数：`shouldBypassForStatic(previousSad:currentSad:) -> Bool`
  - 进入 bypass：`sad <= 0.002 * 0.75`（`<= 0.0015`）
  - 退出 bypass：`sad >= 0.002 * 1.25`（`>= 0.0025`）
  - 中间区间保持上一状态（hysteresis）
  - SDR 不使用此函数；只在 HDR 插值帧调用。
- `Sources/PS5Stream/FrameInterpolator.swift`
  - 新增 `hdrStaticBypass: Bool`
  - reset/generation 变化时清零。
  - 在产生 HDR interpolated frame 前：
    - `let bypass = FrameGenerationPlan.shouldBypassForStatic(previousSad: ..., currentSad: ...)`
    - 若 bypass，则发出两个 native 10-bit real frames，不进入 VT/PQ proxy。
  - `onRealOnly` 继续发送真实帧，不经过插值队列。

理由：上一轮报告已经定位静态字体闪烁是“8-bit PQ proxy 帧”和“native 10-bit 帧”交替。滞回不是掩盖闪烁，而是让静态内容稳定停留在 native 10-bit 路径，只有真实运动超过阈值才进入插值。

### 3.3 低延迟 presenter 的边界

- `Sources/PS5Stream/Renderer.swift:524-528` 的低延迟 presenter gate 不改条件；它是正确的安全边界。
- 模式状态机保证 `generationActive == false` 时 low-latency presenter 可用。
- 插帧模式不使用 low-latency presenter，不伪装低延迟。

## 4. 测试策略

### 4.1 TDD 覆盖的纯逻辑

新增/修改测试：

- `Tests/FramePlanningTests/FrameGenerationPlanTests.swift`
  - `testStaticBypassHysteresisEntersAtLowThreshold`
  - `testStaticBypassHysteresisExitsAtHighThreshold`
  - `testStaticBypassHysteresisHoldsBetweenThresholds`
  - `testStaticBypassHysteresisIsNotAppliedToSDR`（如果纯函数带 `isHDR` 参数）
- `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`
  - 保留阶段一 pure inverse 测试。
- 新增/修改 renderer state tests（若现有测试结构允许）：
  - `effectiveFrameGeneration` 在 lowLatency 打开时为 false
  - lowLatency 关闭后恢复用户 frameGeneration 偏好
  - 切换模式时 generationActive 与 queue limit 一致

### 4.2 明确跳过 TDD 的部分

按 `test-driven-development` skill 的合法例外，跳过以下低层时序行为的自动单测：

- `setLowLatency(true)` 停止 interpolator 并重置队列
- `setLowLatency(false)` 恢复用户插帧偏好
- low-latency presenter 的 `generationActive` gate

理由：这些行为依赖真实 displaylink/CAAnimation/CAMetalLayer 时序，当前测试工程没有可确定的 fake presenter；强行测试会测试 mock 而不是行为。这部分以静态审查 + 真机 HUD/FI/Lat 验证覆盖。

## 5. 不改的内容

- 不回滚阶段一修复。
- 不改 PQ proxy transfer attachment / color tag。
- 不重写 10-bit HDR 插值算法。
- 不改 `minimumMotionThreshold` 已删除的事实；静态处理改为 HDR-only hysteresis。
- 不改 4K Clear / EWA / native copy 的分辨率路径。
- 不改 deinterlace / AR / audio / input 相关逻辑。

## 6. 验收标准

1. `swift test` 通过，`git diff --check` 无空白错误。
2. `Tools/make-app.sh` 构建通过。
3. Low Latency 模式：
   - HUD 显示 low-latency presenter 生效。
   - Frame Gen 行明确显示被抑制。
   - 4K Clear 超分保留。
4. Frame Generation 模式：
   - HUD 显示固定节拍插帧。
   - Low Latency 行显示抑制状态。
   - 接受 1–2 帧延迟，不再宣传低延迟。
5. HDR 静态字体：
   - 插帧开启时不再出现奇偶帧亮度/锐度跳变。
   - 运动场景仍可插帧。
6. SDR 插帧：
   - 不引入 HDR-only hysteresis。
   - 延迟基线不被进一步恶化。

## 7. 执行边界

本方案确认后，下一步才进入实现；当前未改代码、未打包、未推送、未要求用户复测。
