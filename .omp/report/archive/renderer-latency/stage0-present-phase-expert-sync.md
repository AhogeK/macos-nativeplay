# 专家同步：XDR 21 ms —— “差一点错过合成截止时间”还是 WindowServer 固定多一帧？

日期：2026-11-29  
项目：macOS 原生 PS5 Remote Play 客户端（Swift/AppKit/Metal + chiaki-ng C 传输层）  
说明：你看不到仓库，本文自带必要的代码、测量定义和原始数据；请基于这些内容判断。

## 0. 需要你判断的核心问题

1. XDR 上 `gpu→pres = 21.3 ms`、`lead = presentedTime − targetTimestamp = 16.7 ms`，而 `nextDrawable` 0.0–0.1 ms、编码提交 0.2–0.4 ms。**这是“提交晚于 WindowServer 的合成截止时间，差一点错过一整帧”，还是“合成器无条件多等一帧”？**
2. 如果是前者：应该做“解码即提交”（early commit），还是“解码预渲染 + 在 vsync 前提交”，还是改用 `CAMetalDisplayLink` / `present(atTime:)`？
3. 09:35 同一块 XDR 上 `gpu→pres 4.7 ms`，10:16 后变成 21 ms；应用侧唯一变化是 4 MB UDP 接收缓冲。**这更像帧到达相位变化导致的临界 miss，还是显示/多屏/WindowServer 状态变化？**
4. 如果最终确认合成器固定多一帧，除了 `displaySyncEnabled = false`（撕裂）还有别的受支持路径吗？

## 1. 数据路径与硬件

- 输入：PS5 Remote Play 固定 1080p60 SDR HEVC，约 5–50 Mbit/s。
- 解码：VideoToolbox 输出 `CVPixelBuffer`（420v，1920×1080）。
- 渲染：两个 Metal pass：
  1. YCbCr → `rgba16Float` 的 1080p 中间纹理（可选 artifact cleanup）。
  2. 一次 Catmull-Rom 采样，缩放到 drawable 的 16:9 区域。
- 上屏：`CAMetalLayer`，`framebufferOnly = true`，`isOpaque = true`，`maximumDrawableCount = 3`，默认 `displaySyncEnabled`。
- 目标屏：内置 XDR，2056×1329 点 @2x，120 Hz，drawable 4112×2658。
- 对照屏：Mi Monitor 3440×1440 @1x，120 Hz。
- 源是 60 fps，面板是 120 Hz；应用按 60 Hz 网格上屏（每两拍一张），避免 60 fps 内容在 120 Hz 上出现 8.3/16.7 ms 不均匀节奏。

## 2. 当前提交路径（关键代码）

### 2.1 显示回调只记录并唤醒渲染队列

```swift
@objc private func displayLinkTick(_ link: CADisplayLink) {
    let now = CACurrentMediaTime()
    let targetAt = link.targetTimestamp
    Stage0Trace.shared.displayLinkTick(now, timestamp: link.timestamp)
    lock.lock()
    ticks += 1
    renderRequestedAt = now
    renderTargetAt = targetAt
    renderLinkDuration = link.duration > 0 ? link.duration : 1.0 / 60.0
    let shouldWake = window != nil
    lock.unlock()
    if shouldWake { renderWake.signal() }
}
```

`CADisplayLink` 加在主 run loop 的 `.common` mode。回调本身不渲染，只唤醒一个专用 `DispatchQueue`。

### 2.2 渲染队列：60 Hz gate → nextDrawable → 编码 → present → commit

```swift
private func renderFromDisplayLink(tickAt: CFTimeInterval, targetAt: CFTimeInterval,
                                   duration: CFTimeInterval) {
    lock.lock()
    guard !renderStop, cachedHasWindow else { lock.unlock(); return }
    let interval = max(1.0 / 60.0, duration)
    if !presentationGate.canPresent(targetAt: targetAt, minFrameInterval: interval) {
        if nativeDrainBeats > 0 { nativeDrainBeats -= 1 }
        else { skipThrottle += 1; lock.unlock(); return }
    }
    guard !pending.isEmpty else { skipNoPending += 1; lock.unlock(); return }
    var frame = pending.removeFirst()
    let backlogAfterPop = pending.count
    lock.unlock()
    frame.emittedAt = tickAt
    frame.trace.markTick(tickAt)
    frame.trace.markTarget(targetAt)
    frame.trace.markDrawableRequested(CACurrentMediaTime())
    presentLock.lock()
    guard let drawable = metalLayer.nextDrawable() else { ... return }
    frame.trace.markDrawableAcquired(CACurrentMediaTime())
    let rendered = renderFrame(frame: frame, drawable: drawable)
    presentLock.unlock()
    ...
}
```

`PresentationGate` 只看 `targetTimestamp`：

```swift
public func canPresent(targetAt: Double, minFrameInterval: Double,
                       slack: Double = 0.004) -> Bool {
    guard lastPresentedTargetAt > 0 else { return true }
    return targetAt - lastPresentedTargetAt >= minFrameInterval - slack
}
public mutating func notePresented(targetAt: Double) {
    lastPresentedTargetAt = targetAt
}
```

### 2.3 present/commit 的顺序

```swift
// present() before commit() hands the drawable to the window server.
cb.present(drawable)
lock.lock(); cbCommitted += 1; lock.unlock()
cb.commit()
frame.trace.markCommitted(CACurrentMediaTime())
```

`renderFrame` 里没有 `present(atTime:)`，没有显式 target timestamp；`present` 后立即 `commit`。

### 2.4 解码线程只入队，不碰 Metal

```swift
func submit(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval,
            receivedAt: CFTimeInterval) {
    let trace = FrameTrace(receivedAt: receivedAt > 0 ? receivedAt : decodeAt,
                           decodedAt: decodeAt)
    Stage0Trace.shared.received(trace.receivedAt)
    enqueue(pixelBuffer, decodeAt: decodeAt, trace: trace)
}
```

`enqueue` 里只做 `pending.append` 和队列上限裁剪。所有 `nextDrawable`/编码都在渲染队列。

## 3. 新埋点的定义

所有时间都用 `CACurrentMediaTime()`，与 `CADisplayLink.timestamp/targetTimestamp`、`CAMetalDrawable.presentedTime` 同一时钟域。

| 字段 | 定义 |
|---|---|
| `in-gap` | 相邻两次 `video_cb` 到达的 `receivedAt` 差 |
| `cb-lag` | `displayLinkTick` 的 `now − link.timestamp` |
| `wake` | `markDrawableRequested − tickAt`（回调到渲染队列请求 drawable） |
| `disp` | `renderStartedAt − tickAt`（回调到 `renderFrame` 开始） |
| `draw` | `nextDrawable()` 调用耗时 |
| `enc` | `renderStartedAt → cb.commit()` |
| `c→pres` | `cb.commit() → presentedTime` |
| `lead` | `presentedTime − link.targetTimestamp` |
| `gpu` | `cb.gpuEndTime − cb.gpuStartTime` |
| `gpu→pres` | `cb.gpuEndTime → presentedTime` |
| `total` | `decodedAt → presentedTime` |
| `qwait` | `renderStartedAt − decodedAt` |
| `zero` | `presentedTime <= 0` 的回退次数（累计） |

`presentedTime` 取自 `drawable.addPresentedHandler`。如果 `presentedTime <= 0`，当前代码回退到回调时刻 `CACurrentMediaTime()`；这次新增 `zero` 计数来识别这种假数据。

## 4. 实测数据

测试方法：本地 1080p60 HEVC 片源，同一渲染路径；`--test-overlay <screen>` 在指定屏幕创建无边框、置顶、不激活的 3440×1440 / 4112×2658 窗口，避免焦点显示器干扰。每段 12 秒，`--no-hud`。

### 4.1 目标屏 XDR，`maximumDrawableCount = 3`

```text
render: drawable 4112×2658 (view 2056×1329 @2.0x)
in 60, shown 60, skipped 0, no_pend 0
present gap 16.7/16.7

qwait 7.3/7.5   cb-lag 0.5/0.5   wake 0.0/0.0   disp 0.1/0.1
draw 0.0/0.1    enc 0.2/0.4      gpu 2.4/3.1
gpu→pres 21.3/21.5   c→pres 24.2/24.3   lead 16.7/16.7
total 31.7/32.0
```

12 秒内稳定，无漂移。

### 4.2 目标屏 XDR，`maximumDrawableCount = 2`

```text
qwait 1.7/1.9   cb-lag 0.5/0.5   draw 0.1/0.1   enc 0.2/0.4
gpu→pres 21.2/21.5   c→pres 24.2/24.3   lead 16.7/16.7
total 26.0/26.3
```

`qwait` 降 5.6 ms，`total` 从 31.7 降到 26.0，但 `gpu→pres` 不变。

### 4.3 对照屏 Mi Monitor，3 drawable

```text
render: drawable 3440×1440 (view 3440×1440 @1.0x)
cb-lag 7.2/7.3   wake 0.0/0.0   disp 0.0/0.1   draw 0.0/0.1   enc 0.1/0.5
gpu 1.8/2.9   gpu→pres 15.3/23.9   lead 16.7/25.0   total 26.1/34.4
```

Mi 的回调晚 7.2 ms，但合成器只多等约 1 帧；XDR 回调准时，却多等 2 帧。用户实际游玩的是 XDR。

### 4.4 历史对照（同一块 XDR，原生全屏）

09:35（`4112×2580`，view 2056×1290）：

```text
qwait 10.1   gpu 2.3   gpu→pres 4.7   total 18.0
```

10:58（同样 `4112×2580`）：

```text
qwait 10.6   gpu 2.4   gpu→pres 16.6   total 35.0
```

09:35 的 `gpu→pres 4.7` 与现在的 `21.3` 正好差 16.7 ms。09:35 时还没有 `zero` 计数，无法排除 `presentedTime == 0` 的回退假象。

## 5. 时间线推演（我的主假设）

以 XDR 的一次 60 Hz 上屏为例：

```text
t = 0.0    vsync（link.timestamp）
t = 0.5    CADisplayLink 回调（cb-lag 0.5）
t = 0.6    渲染队列开始，nextDrawable（draw 0.0）
t = 0.8    cb.commit()（enc 0.2）
t = 3.2    GPU 完成（gpu 2.4）
t = 7.8    link.targetTimestamp（下一个 120 Hz vsync）
t = 16.7   实际 presentedTime（lead 16.7）
```

如果 WindowServer 在 **t=0 的 vsync** 就构建了 60 Hz 的下一帧，那么任何在 t=0 之后提交的帧都赶不上 t=7.8 的目标，只能等到 t=16.7。这解释：

- `cb-lag 0.5`（回调在 vsync 之后）
- `enc 0.2`（提交很快，但已经在截止时间之后）
- `lead 16.7`（正好一个 60 Hz 槽）
- `gpu→pres 21.3`（GPU 在 t=3.2 完成，等到 t=24.5？这里需要你确认 presentedTime 与 target 的对应关系）

反过来，如果帧在 **t=0 之前** 就已经提交（解码早于 vsync），它就能进入 t=0 构建的目标帧，在 t=7.8 上屏，`lead` 变 0，`total` 减少约 8–16 ms。09:35 的 `qwait 10.1 > 8.33` 意味着帧在上一拍就已可用；现在 `qwait 7.3 < 8.33`，差约 1 ms 赶不上上一拍。4 MB 缓冲可能正是把解码相位推后了这 1 ms。

**这就是为什么我认为“解码即提交/预渲染”仍然值得做，而不是简单认定合成器无条件多一帧。**

## 6. 已排除的假设

1. **`nextDrawable()` 阻塞**：`draw 0.0–0.1 ms`，不是。
2. **编码/提交耗时**：`enc 0.2–0.4 ms`，不是。
3. **渲染队列唤醒晚**：`wake 0.0`、`disp 0.1 ms`，不是。
4. **drawable 数量**：2 只降 `qwait`，`gpu→pres` 不变，不是。
5. **HUD 叠加层**：`--no-hud` 仍是 21 ms，不是。
6. **CADisplayLink 回调晚到**：XDR 上 `cb-lag 0.5 ms`，不是。Mi 上 7.2 ms 是另一块屏的合成路径差异。

## 7. 候选方案，请评估优先级

### A. 解码即提交（early commit）

帧解码后，如果 60 Hz gate 允许（距上一个目标 ≥16.7 ms），立即在解码线程/专用渲染队列上 `nextDrawable`、编码、`present`、`commit`，不再等 `CADisplayLink` 回调。回调只负责在 gate 不允许时补一拍。

- 目标：让 commit 发生在 vsync **之前**，进入当前合成帧。
- 风险：Wi-Fi 成对到达时两帧可能在连续 120 Hz 拍上提交；需要继续用 target gate 保持 60 Hz 网格。`nextDrawable` 从解码线程调用是否安全/是否会阻塞。
- 预期：若主假设成立，`lead` 16.7→0，`total` 31.7→15–23 ms。

### B. 解码预渲染 + vsync 前提交

解码时把 1080p 颜色转换/cleaner 做到 2–3 槽环形纹理；在**上一个**显示拍（target−8.3 ms）只做最终 Catmull-Rom + present + commit。相比 A，GPU 工作更早完成，但提交仍在显示回调之后；除非在回调之前提交，否则不解决截止时间。

### C. `CAMetalDisplayLink` / `present(atTime:)`

- 之前版本用过 `CAMetalDisplayLink`，测得 `target-lead ≈16.63 ms`（两个 120 Hz 间隔）、`pres-lag ≈8.33 ms`；当时没有现在的 `cb-lag/lead` 埋点。
- `MTLCommandBuffer.present(_:atTime:)` 能否指定目标上屏时间并绕开合成截止时间？在 `CAMetalLayer` + WindowServer 下是否可靠？

### D. 显示模式 / 多屏 A/B

当前 XDR 是 2056×1329 缩放模式；可切到原生 1728×1117（drawable 3456×2234），并对比“三屏在线”vs“只保留内置屏”。这能验证 09:35 的 4.7 是否是直通扫描出。

### E. `displaySyncEnabled = false`

历史诊断 p50 可到 5.23 ms，但会撕裂；60 fps 内容在 120 Hz 上是否可接受，需要产品判断。

## 8. 请你回答的问题

1. 在 macOS 上，60 Hz 内容的合成截止时间是否确实在**前一个 120 Hz vsync**？如果是，`CADisplayLink` 回调在 vsync 之后 0.5 ms 是否意味着“同一拍提交必错过”，只能靠提前一拍提交？
2. `lead = 16.7 ms` 与 `gpu→pres = 21.3 ms` 的组合，是否足以判定是“临界 miss”而不是“固定多一帧”？还需要什么最小实验来区分？
3. A/B/C 哪个优先级最高？A 的“解码即提交”是否会破坏 60 Hz 网格，应该用 `targetTimestamp` 还是实际 `presentedTime` 做 gate？
4. 09:35 的 4.7 ms 与 10:16 后的 21 ms，最可能的单一环境变量是什么？建议的 A/B 顺序（显示缩放、多屏、ProMotion、EDR、WindowServer 重启）？
5. 如果所有应用侧方案都失败，是否有受支持的 direct scanout 路径可用于 2x 缩放的内置 XDR 全屏窗口？还是只能接受 21 ms 或 `displaySyncEnabled=false` 的撕裂？
6. 预渲染（B）在 `gpu→pres` 不变的前提下，是否还有降低 p95 漏拍/GPU 峰值的价值，值得作为独立优化保留？

## 9. 附：当前代码的约束

- 帧队列上限 3；Wi-Fi 可能成对到达，队列峰值 1–2。
- 60 Hz gate 用 `targetTimestamp`，slack 4 ms；`nativeDrainBeats` 允许积压时泄放一拍。
- `maximumDrawableCount = 3`（2 已测，不解决 `gpu→pres`）。
- `presentedTime <= 0` 时回退到回调时刻；新加 `zero` 计数。
- 所有测量是应用侧软件时间戳，不是 click-to-photon / glass-to-glass。
