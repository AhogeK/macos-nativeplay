# Plan: Stage 2 readyTexture 预渲染 + 低延迟模式

日期：2026-11-29 · Status: completed

## Objective

把 1080p60 的 `cleaner + YCbCr→RGB + Catmull-Rom` 从显示临界区移到解码后的预渲染阶段，写入 2–3 槽 output-size `readyTexture` 环；显示拍只做一次 blit/pfrag 上屏。在此基础上增加一个默认关闭的“低延迟（允许撕裂）”模式：`displaySyncEnabled = false`，ready 帧直接唤醒专用提交队列，不经 `CADisplayLink` 等待。

默认 VSync 模式不改变画质与无撕裂体验，只降低 `qwait` 与 `queue peak`；低延迟模式用于把软件 `total` 压到 3–6 ms。

## Affected Files

- `Sources/PS5Stream/Renderer.swift`：拆分 `renderFrame` 为 `preRender` / `presentReady`；ready 环消费；低延迟模式；删除实验开关。
- `Sources/PS5Stream/ReadyTexturePool.swift`（新）：output-size ready 纹理环、槽位租借/归还、几何变化重建。
- `Sources/FramePlanning/LowLatencyPacer.swift`（新）：成对突发保护（提交间隔 <10 ms 时暂留 1 拍）。
- `Sources/PS5Stream/SettingsPanel.swift`：低延迟模式开关；切换时重置 gate/pending/ready。
- `Sources/PS5Stream/Renderer.swift`：低延迟设置持久化与 `PS5STREAM_SYNC_OFF` 测试入口；`main.swift` 负责 CLI 与窗口/屏幕接线。
- `Tests/FramePlanningTests/LowLatencyPacerTests.swift`（新）：10 ms 阈值、8.3 ms 暂留、正常 15–17 ms 直发、切换复位。
- `Tests/FramePlanningTests/NativeDrainPolicyTests.swift`：保持两档规则不变（已有）。

## Implementation Steps

1. **清理实验开关** · `Renderer.swift` / `main.swift` · 低
   - 删除 `PS5STREAM_CLEAR_PASS`、`PS5STREAM_METAL_LINK`、`PS5STREAM_PIXEL_FORMAT`、`PS5STREAM_DRAWABLES` 及其死代码。
   - 保留 4 MB `SO_RCVBUF`、Stage 0 遥测、`--screen` / `--test-overlay`。
   - `displaySyncEnabled` 改为设置项 `lowLatency`（默认 false），环境变量 `PS5STREAM_SYNC_OFF=1` 仅作为测试入口。
2. **ready 纹理环** · `ReadyTexturePool.swift` · 中
   - 2–3 槽，尺寸 = drawable 尺寸，格式 = layer pixelFormat（默认 `.rgba16Float`）。
   - `borrow()` 返回空闲槽；`return(_:)` 在 present 完成后归还；尺寸变化时重建并清空 in-flight。
   - 记录每槽的 `frameID` / `readyAt` / `presentedAt`，供 Stage 0 使用。
3. **预渲染阶段** · `Renderer.swift` · 高
   - 新 `preRenderQueue`（串行，`.userInitiated`），从 `pending` 取帧，执行 cleaner + `fmain` 到 1080p 中间纹理，再 `pfrag` 到 readyTexture（含 letterbox 黑边）。
   - 预渲染命令缓冲完成后把 ready 槽入队；不触碰 drawable，不调用 `nextDrawable()`。
   - 预渲染 GPU 时间单独计数；`gpu→pres` 只取 present blit 的 GPU 结束到 `presentedTime`。
4. **默认 VSync 上屏** · `Renderer.swift` · 中
   - `renderFromDisplayLink` 改为取 ready 槽 → `nextDrawable()` → `blit`/单 pass 到 drawable → `present`/`commit`。
   - 保持 60 Hz `PresentationGate` 与两档 `NativeDrainPolicy`；`qwait` 改为「解码 → 预渲染开始」。
   - present 完成后归还槽；`presentedTime == 0` 仍按 `zero` 增量统计。
5. **低延迟模式** · `Renderer.swift` / `SettingsPanel.swift` / `main.swift` · 高
   - `lowLatency` 打开时 `displaySyncEnabled = false`；ready 槽通过 `readyWake` 唤醒专用串行 `presentQueue`，该队列执行 `nextDrawable → blit → present → commit`，不在 VideoToolbox 回调线程调用 `nextDrawable`。
   - `LowLatencyPacer`：距上次 commit <10 ms 时暂留 1 拍（约 8.3 ms），正常 15–17 ms 帧直发；切换模式时 reset gate / pending / ready / pacer。
   - 设置面板加 “Low latency (tearing)” 开关，默认关闭；切换时清空 in-flight 并重建 ready 环。
6. **验证** · 中
   - `swift build -c release`、`swift test --filter FramePlanningTests`、`Tools/make-app.sh`。
   - 本地片源：默认模式 `qwait p95` 不高于旧值、`present gap 16.7`、`queue peak 1`；低延迟模式 `qwait p50 ≤1.5 ms`、`gpu→pres ≤0.5 ms`、`total 3–6 ms`、`shown 60 skipped 0`。
   - 真机 PS5 60 秒双模式验收已完成，见 `.omp/report/2026-11-30/stage2-expert-feedback-timing-split-and-framebuffer.md`。

## Dependencies

- 现有 `NativeDrainPolicy`（两档）、`PresentationGate`、Stage 0 遥测。
- 4 MB `SO_RCVBUF` 改动保留；不新增网络路径。
- 真机数据已有；本地片源与单测可独立复现。

## Success Criteria

- 默认模式：`present gap 16.7/16.7`、`queue peak 1`、无新增 `no_pend`/滑拍；实机 `qwait` p95 从 20.8 ms 降到 ≤10 ms。
- 低延迟模式：`qwait` p50 ≤1.5 ms、`gpu→pres` ≤0.5 ms、`total (dec→pres)` 3–6 ms、`shown 60 fps, skipped 0`。
- 代码中不再有 `PS5STREAM_CLEAR_PASS` / `METAL_LINK` / `PIXEL_FORMAT` / `DRAWABLES` 分支。
- 构建、9+ 单测、`git diff --check` 全绿；无临时日志/进程。
