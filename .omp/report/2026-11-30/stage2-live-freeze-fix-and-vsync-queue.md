# Stage 2 真机验收：低延迟冻结修复与 VSync 队列回归

日期：2026-11-30  
数据来源：用户 PS5 真机，2026-11-29 14:55:28–15:02:27，内置 XDR 4112×2580 @120 Hz 原生窗口，1920×1080 60 Hz 源，默认/低延迟两模式连续试玩；本地复测用 `/tmp/ps5-60fps-sample.mov`（1080p60 HEVC）。  
数据完整性说明：本地复测前 `~/Library/Logs/PS5Stream.log` 被清空；以下真机数字是在清空前从原日志逐秒提取的，当前日志文件是最后一次本地复测的内容。  
状态：冻结已修；低延迟达标；VSync 切回后延迟偏高，原因和取舍需专家判断。未提交 commit。

## 1. 结论（Executive summary）

1. **低延迟冻结已修，真机连续 223 s 无冻结**。`total` p50/p95 = **3.6 / 8.1 ms**，`lead 3.3 ms`，`gpu→pres 0.1 ms`，60/60 fps，skipped 0。达到此前 3–6 ms 的目标区间。
2. 根因不是 ready 槽位耗尽，而是 **present 队列自锁**：`LowLatencyPacer.decide` 的 `.hold` 分支用 `presentQueue.asyncAfter` 排唤醒；但 `startPresentLoop` 的工作块常驻同一个串行队列，`while true` 不返回，唤醒块永远轮不到执行。present 循环睡死，ready 帧堆积，画面冻结，`p50/p95` 停止更新。
3. 修复：hold/无 drawable 重试的唤醒改到全局并发队列；present 循环一次唤醒排空全部 ready；所有槽位归还路径都唤醒 pre-render worker。2 槽池 + 低延迟深度 1 保留作后备。
4. **VSync 切回后从 15.6 ms 涨到 35.1 ms**，不是冻结。`gpu→pres` 从 12.0 ms 涨到 23.3 ms，说明 ready 队列积累到约 2 帧，display link 呈现的是较旧的一帧。
5. 发现一个指标语义问题：HUD 现在写 `Present P50/P95`，但喂给它的 `latencyP50/P95` 实际是 **解码提交 → pre-render GPU 结束**，不是解码 → presented。真机 VSync 后段 `latency` 只有 3/4 ms，`total` 却是 35.1 ms，差异明显。需专家定夺标签和数据来源。

## 2. 关键指标（每秒统计的中位数）

字段定义：`total` = 解码回调 → presentedTime；`gpu→pres` = present blit GPU 结束 → presentedTime；`lead` = presentedTime 相对本帧提交/目标；`latency` = 解码提交 → pre-render GPU 结束（日志/HUD 的 `latency p50/p95`）。

| 模式 | 时段 | 秒数 | in / shown | skipped | qwait | gpu→pres | lead | total p50/p95 | latency p50/p95 | zero |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| VSync（首段） | 14:55:28–14:57:12 | 33 | 60 / 60 | 0 | 0.0 | 12.0 | 15.2 | 15.6 / 22.3 | 3 / 4 | 0 |
| Low latency | 14:57:13–15:00:56 | 223 | 60 / 60 | 0 | 0.0 | 0.1 | 3.3 | **3.6 / 8.1** | 3 / 3 | 7 |
| VSync（切回后） | 15:00:58–15:02:27 | 90 | 60 / 60 | 0 | 0.0 | 23.3 | 16.6 | **35.1 / 39.8** | 3 / 4 | 0 |

- Low 段 `zero 7` 是全屏切换时 `presentedTime == 0` 的 fallback 计数，不是掉帧；没有 `fail`、stall 或 drawable 错误。
- 首段 VSync 的 15.6 ms 与切回后 35.1 ms 同一会话、同一分辨率，唯一明显差别是 `gpu→pres`，指向 ready 队列深度，而不是窗口/合成器变化。

## 3. 详细分析

### 3.1 冻结根因与修复（低延迟）

原逻辑（`Sources/PS5Stream/Renderer.swift`，修复前）：

```swift
// presentReadyLoop, hold branch
presentQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
    self?.presentWake.signal()
}
```

`startPresentLoop` 在 `presentQueue` 上跑 `while true { presentWake.wait(); ... }`。串行队列里后提交的 `asyncAfter` 块必须等当前块返回；当前块永不返回，所以 `.hold` 的唤醒永不执行。`nextDrawable == nil` 的重试分支也有同样问题。

现场证据：早期采样的 present 队列线程停在 `semaphore_wait`；heartbeat 冻结在 `taken 7, ready 2, avail 0, present cb 3`，之后 25 s 不变。1 槽和 2 槽都冻，说明与槽位数无关。

当前代码（关键行）：

- `Sources/PS5Stream/Renderer.swift:407-456`：`presentReadyLoop` 改为一次唤醒循环排空 `ready`；不再依赖每个 `presentWake` 信号精确对应一帧。
- `Sources/PS5Stream/Renderer.swift:418-420`：hold 唤醒改到 `DispatchQueue.global(qos: .userInteractive).asyncAfter`。
- `Sources/PS5Stream/Renderer.swift:439-441`：无 drawable 的重试同样改到全局队列。
- `Sources/PS5Stream/Renderer.swift:1018-1021`：`releaseSlot` 统一归还槽位并 `preRenderWake.signal()`；所有失败/提前返回路径都走它。
- `Sources/PS5Stream/Renderer.swift:356-360`：低延迟模式 ready 深度限制为 1（`guard !low || readyDepth == 0`）；VSync 不限制。
- `Sources/PS5Stream/Renderer.swift:137`：2 槽 `ReadyTexturePool`，一个槽异常时仍有后备。

修复后真机 223 s 低延迟无冻结；本地 15 s 低延迟复测 `total 3.8 ms`，无冻结。

### 3.2 VSync 35 ms 回归

低延迟切回 VSync 后：

- `gpu→pres` 12.0 → 23.3 ms（约一个 120 Hz beat，接近一个 60 Hz 帧间隔）。
- `lead` 15.2 → 16.6 ms，`total` 15.6 → 35.1 ms。
- `in/shown 60/60`、`skipped 0`，说明不是丢帧或上游断流。

假设：2 槽池让 pre-render worker 在 VSync 下提前 2 帧，display link 按 FIFO 取最旧的一帧，`gpu→pres` 因此包含约一帧排队时间。首段 15.6 ms 可能是队列尚未堆满时的瞬态；后段 35.1 ms 是稳定态。

做过的对照实验（本地 1080p60）：

| 实验 | VSync `total` p50 | 结果 |
|---|---:|---|
| 当前 2 槽、VSync 不限深度（用户试玩版本） | 35.1 ms（真机后段） | 无冻结，但队列偏深 |
| VSync 也限制 ready 深度为 1 | 60.5 ms | display link 经常拿不到 ready，veto 过多，已回退 |
| 改回 1 槽、VSync 不限深度 | 31.6 ms | 略好，但低延迟 p95 变差，已回退 |

最终保留用户试玩时的结构（2 槽 + 仅低延迟深度 1）；VSync 35 ms 作为待专家判断的开放问题，没有擅自改路径。

### 3.3 HUD 指标语义问题

`Sources/PS5Stream/Renderer.swift:1031-1035`：`record(gpuMs:latencyMs:)` 把 pre-render 完成回调里算出的 `gpuEnd - submittedAt` 追加到 `latencySamples`。`Sources/PS5Stream/Renderer.swift:1083-1084` 把它的 p50/p95 填入 `HUDMetrics.latencyP50/P95`，`Sources/PS5Stream/HUDView.swift:90-91` 显示为 `Present P50/P95`。

真机 VSync 后段 `latency 3/4 ms` 而 `total 35.1 ms`，证明该数字不是呈现延迟。标题栏里的 `total p50/p95` 才是解码 → presented。需决定：把 HUD 改成显示 `total`，还是把标签改成 `GPU ready P50/P95`（或 `PreRender P50/P95`）。

## 4. 当前代码与验证

- 相关改动：`Sources/PS5Stream/Renderer.swift`（预渲染/present 拆分、槽位、模式切换、pacer 唤醒、HUD 指标）、`Sources/PS5Stream/HUDView.swift`（标签）、`Sources/PS5Stream/SettingsPanel.swift`（低延迟开关）、`Sources/FramePlanning/{ReadySlotRing,LowLatencyPacer}.swift`、`Sources/PS5Stream/ReadyTexturePool.swift`、`Tests/FramePlanningTests/{ReadySlotRingTests,LowLatencyPacerTests}.swift`、`Sources/PS5Stream/Stage0Trace.swift`。
- `swift test --filter FramePlanningTests`：17 tests / 4 suites 全过。
- `Tools/make-app.sh`：构建 `build/PS5Stream.app` 成功。
- 最终源码语义与用户试玩版本一致；试玩后在 VSync 深度上做过的实验均已回退。
- 未提交 commit；`~/Library/Logs/PS5Stream.log` 现在是本地复测内容。

## 5. 请专家判断

1. **VSync 35 ms 是否值得继续压？** 如果值得，正确的预渲染触发方式是什么？直接把 ready 深度限制为 1 会让 display link 饿死（实测 60.5 ms）。候选方向：
   - 由 display link tick 触发下一次 pre-render，利用第 2 个槽提前一帧，同时保持 ready 深度 1；
   - 用 `MTLSharedEvent` 做跨队列同步，让 present 不再排在后续 pre-render 之后；
   - 改 `PresentationGate` / `NativeDrainPolicy` 的节拍；
   - 接受 35 ms 作为无撕裂模式的代价，把低延迟模式作为玩家选项。
2. **低延迟 2 槽 + 深度 1 是否就是终态？** 真机 `total 3.6/8.1` 已达标；本地 1 槽对照 p95 更高。未来上 MetalFX 时，是否应直接换 `MTLSharedEvent` 多槽，而不是继续调深度？
3. **HUD 的 P50/P95 应该显示哪个量？** 建议显示 `total`（解码 → presented），并把 pre-render latency 改名为 `GPU ready`；请确认是否需要同时保留两个数字。
4. **是否还有其他“唤醒块排在常驻串行队列后面”的死锁？** 本次修了两处（hold、no drawable）。请确认 `preRenderWake` / `presentWake` / completion handler 的路径没有同类风险。
5. **`presentedTime == 0` fallback（低延迟段 7 次）** 是否只需在全屏切换时忽略，还是说明有偶发的合成器 fallback 需要单独处理？

## 6. 下一步

等专家意见后再决定是否动 VSync 路径。低延迟模式当前稳定，不再改动；若继续优化，优先按问题 1 的方向做单变量实验，并用真机 60 s 双模式验收。
