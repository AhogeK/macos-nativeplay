# PS5Stream 30→60 帧生成/卡顿问题：专家交接材料

> 面向看不到本仓库代码和日志的专家。本文尽量自包含；文件路径、关键代码、日志证据和待确认问题都列在下面。
>
> 用户明确约束：**码率 100000 kbps 是有意设置，一直如此，不要讨论降低码率，也不要把它当根因。** Native Remote Play / 直接 chiaki 正常；问题只出现在 PS5Stream 的 30→60 路径。
>
> 当前阶段不要再局部缝补代码。请基于本文先判断方向。

---

## 1. 项目和运行环境

- 仓库：`/Users/ahogek/ghq/github.com/AhogeK/macos-nativeplay`
- macOS：27.2.1
- 设备：Apple Silicon Mac，内建屏 120 Hz
- 远程主机：PS5，本机地址 `192.168.50.48`
- 用户连接设置：1080p60，SDR，H.265，DualSense 开启，码率 **100000 kbps**
- 本项目目标：把 PS5 Remote Play 的 30 fps 游戏（在 60 fps 传输流里以重复图片出现）生成到 60 fps；Native 路径不应受影响。
- 当前 HEAD：`2ca54c5 Fix 30-to-60 frame generation stalls`
- 工作区：有大量未提交改动（见第 8 节）。不要假设代码和 HEAD 完全一致。

关键代码文件：

- `Sources/CPS5/ps5.c`：封装 chiaki-ng 的 C 层回调
- `Sources/PS5Stream/StreamClient.swift`：chiaki session、视频/音频/事件回调
- `Sources/PS5Stream/HEVCDecoder.swift`：VideoToolbox H.265 解码
- `Sources/PS5Stream/Renderer.swift`：呈现、队列、CADisplayLink、状态统计
- `Sources/PS5Stream/FrameCadence.swift`：判断 30 fps 重复帧 latch
- `Sources/PS5Stream/FrameInterpolator.swift`：VTFrameProcessor 插帧调度
- `Sources/FramePlanning/*.swift`：纯状态机

---

## 2. 用户观察到的问题

用户原话/意图整理：

- “native，或者直接 chiaki 玩一点问题没有”
- 30→60 模式会严重掉帧，最近“现在这个版本甚至一打开就在卡”
- 有一次用户描述“整个流都在卡，声音什么的全卡”
- 用户不接受“静止画面 shown 30 fps 是设计行为”，因为 PS5 Remote Play 传输是 1080p60，PS5 主页也是 60 fps，只有部分游戏是 30 fps。
- 用户要求：不要继续补丁式试错；需要完整看代码；如果需要问专家，问题要专业、携带代码和日志。

---

## 3. 当前完整日志证据

日志文件：`~/Library/Logs/PS5Stream.log`

当前这份日志共 374 行。相关进程已在 11:36:54 停止。

### 3.1 连接初期就出现 FEC / corrupt frame

日志开头附近（约 22–140 行）：

```text
chiaki: FEC failed
chiaki: Missing unit 0x1
chiaki: Missing unit 0x2
...
chiaki: Missing unit 0x138
chiaki: StreamConnection reporting corrupt frame(s) from 2 to 2
chiaki: Failed to complete frame 2
chiaki: Video receiver could not flush frame.
chiaki: Detected missing or corrupt frame(s) from 2 to 10
```

这类日志在后面又多次重复：

```text
~/Library/Logs/PS5Stream.log:140
chiaki: StreamConnection reporting corrupt frame(s)

:162
chiaki: Failed to complete frame 16

:176
chiaki: Video receiver could not flush frame.

:237
chiaki: Video receiver could not flush frame.

:257
chiaki: Video receiver could not flush frame.

:324
chiaki: Failed to complete frame 577

:356
chiaki: Failed to complete frame 632
```

### 3.2 应用层随后看到源间隔空洞

多处出现：

```text
interpolation: discontinuity (FEC lost 1 frame(s)); generation history reset
interpolation: discontinuity (source gap 100 ms); generation history reset
interpolation: discontinuity (source gap 136 ms); generation history reset
interpolation: discontinuity (FEC lost 3 frame(s)); generation history reset
interpolation: discontinuity (source gap 194 ms); generation history reset
```

典型行：

```text
:148-150
interpolation: discontinuity (FEC lost 1 frame(s)); generation history reset
interpolation: discontinuity (source gap 136 ms); generation history reset
render: emit gap 136.4 ms ...

:193-200
interpolation: discontinuity (FEC lost 3 frame(s)); generation history reset
interpolation: discontinuity (source gap 139 ms); generation history reset
interpolation: discontinuity (source gap 107 ms); generation history reset
11:36:43 ... shown 32 fps, skipped 11

:273-274
interpolation: discontinuity (FEC lost 4 frame(s)); generation history reset
interpolation: discontinuity (source gap 194 ms); generation history reset

:336-338
interpolation: discontinuity (FEC lost 1 frame(s)); generation history reset
interpolation: discontinuity (source gap 100 ms); generation history reset
interpolation: discontinuity (source gap 100 ms); generation history reset
11:36:52 ... shown 35 fps, skipped 5
```

### 3.3 同时本地渲染/解码指标并不差

同一批统计行里：

```text
GPU 3.70–4.25 ms
decode 1.0–4.0 ms
drop g/r 0/0
```

但显示结果是：

```text
shown 32 fps / 35 fps / 49–51 fps
skipped 5–13
present gap p95 58.3–132.2 ms
interp skip 10 → 88
```

这说明当前日志里，至少 11:36:42 这次“一打开就卡”的主要证据是**源头/FEC/接收链断流**，不是本地 GPU 或 VT 队列先爆掉。  
但因为 native / chiaki 正常，还需要专家判断：是不是 PS5Stream 的回调路径把 chiaki 接收线程堵住了，尤其音频和画面一起卡时更像接收线程问题。

---

## 4. 前置历史：几次改动和已排除的问题

### 4.1 静止画面 30 fps 的错误设计

之前逻辑把 `stillScene` 当成“30 fps 游戏”：

- 静止画面里所有帧都像重复帧；
- cadence latch 进入 halfRate；
- 插帧跳过 VT；
- 但渲染层 real/drop 交替，导致 shown 30 fps。

用户指出这不合理，因为 PS5 Remote Play 本身是 1080p60，PS5 主页也是 60。  
已改为：`stillScene` 时每帧真实帧都透传，不调用 VT，不丢真实帧。

对应代码 `Sources/FramePlanning/FrameGenerationPlan.swift:55-61`：

```swift
if stillScene {
    consecutiveDrops = 0
    halfPhase = true
    lastUniqueAt = arrived
    // A 1080p60 stream still carries 60 pictures when the picture is static. Never drop
    // half of them: only skip VT work, because identical in-betweens have no value.
    return .real
}
```

### 4.2 `visible=no` 曾经导致真实定住

之前根据专家建议加了窗口遮挡保护：`window.occlusionState.contains(.visible)` 为 false 时不调用 `nextDrawable()`。  
结果 live log 显示：

```text
visible no
hidden-skip 328 → 448 → 568 → 688
taken 1373 不变
pending 3
decode age 0.0 s
emit age 0.0 s
link ticks 一直涨
```

也就是说视频 presentation 被挡住，用户反馈整个流/声音卡。  
目前已移除这个 gate。

当前 `Sources/PS5Stream/Renderer.swift:590-593`：

```swift
// Occlusion must not stop presentation: macOS can report `visible=no` while the window is
// still on screen and the user is actively playing. `allowsNextDrawableTimeout` already
// bounds a hidden drawable request, so keep draining the live stream.
guard presentProbe == .link, window != nil else { lock.unlock(); return }
```

### 4.3 8 帧快速退出 halfRate 导致 30↔60 抖动

曾经加过“连续 8 帧 unique 就立刻退出 halfRate”。  
live log 里出现频繁：

```text
cadence: game looks like 30 fps
cadence: game looks like 60 fps
cadence: game looks like 30 fps
```

已移除这个快速退出，恢复原来的两窗口退出逻辑。

---

## 5. 关键代码路径（专家看不到代码，这里完整复述）

### 5.1 C 层日志回调和视频回调

文件：`Sources/CPS5/ps5.c:112-127`

```c
static void log_cb(ChiakiLogLevel level, const char *msg, void *user)
{
    PSSession *s = user;
    (void)level;
    if(s->cfg.event_cb)
    {
        PSEvent e = { .type = PS_EVENT_LOG, .message = msg };
        s->cfg.event_cb(&e, s->cfg.user);
    }
}

static bool video_cb(uint8_t *buf, size_t size, int32_t frames_lost, bool recovered, void *user)
{
    PSSession *s = user;
    (void)recovered;
    return s->cfg.video_cb ? s->cfg.video_cb(buf, size, frames_lost, s->cfg.user) : true;
}
```

重点：

- chiaki 传入了 `frames_lost` 和 `recovered`；
- 当前 C 层直接 `(void)recovered`，Swift 层看不到 `recovered`；
- `log_cb` 同步把每条 chiaki 日志通过 `event_cb` 送到 Swift。

### 5.2 Swift 视频/音频/事件回调

文件：`Sources/PS5Stream/StreamClient.swift:117-139`

```swift
cfg.video_cb = { buf, size, lost, user in
    let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
    me.videoCallbacks += 1
    me.bytesReceived += size
    me.largestFrame = max(me.largestFrame, size)
    me.framesLost += Int(lost)
    if lost > 0 { me.onDiscontinuity?("FEC lost \(lost) frame(s)") }
    let ok = me.decoder.decode(UnsafeBufferPointer(start: buf, count: size))
    if !ok { me.decodeFailures += 1 }
    return ok
}
cfg.audio_cb = { pcm, frames, channels, rate, user in
    let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
    me.audio.play(pcm: pcm!, frames: frames, channels: Int(channels), rate: Double(rate))
}
cfg.haptics_cb = { pcm, frames, user in
    let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
    me.feedback.haptics(pcm!, frames: frames)
}
cfg.event_cb = { event, user in
    let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
    me.handle(event!.pointee)
}
```

文件：`Sources/PS5Stream/StreamClient.swift:188-189`

```swift
case PS_EVENT_LOG:
    print("chiaki: \(text)")
```

重点：

- `video_cb` 里同步调用 `decoder.decode(...)`；
- `event_cb` 里的 `PS_EVENT_LOG` 同步 `print`；
- 日志里有 200+ 行 Missing unit/corrupt frame，全部走同步打印。

### 5.3 VideoToolbox 同步解码

文件：`Sources/PS5Stream/HEVCDecoder.swift:174-203`

```swift
samplesIn += 1
let t0 = CACurrentMediaTime()
var ok = false
// No async flag: the handler runs before DecodeFrame returns.
let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], infoFlagsOut: nil) {
    [weak self] status, _, image, _, _ in
    if status == noErr, let image {
        let decodedAt = CACurrentMediaTime()
        ok = true
        guard let self else { return }
        self.framesOut += 1
        ...
        self.onFrame?(image, decodedAt)
    } else if status != noErr {
        print("decoder: frame error \(status)")
        self?.onDiscontinuity?("decode error \(status)")
    }
}
lastDecodeMs = (CACurrentMediaTime() - t0) * 1000
if status == kVTInvalidSessionErr { self.session = nil }
if status != noErr { onDiscontinuity?("decode status \(status)") }
return status == noErr && ok
```

重点：

- `flags: []`，没有异步 flag；
- `onFrame` 在 `DecodeFrame` 返回前同步执行；
- chiaki `video_cb` 又同步调用这个 decode。

### 5.4 main.swift 里的 wiring

文件：`Sources/PS5Stream/main.swift:300-302`

```swift
client.decoder.onFrame = { [weak view] pb, decodedAt in view?.submit(pb, decodeAt: decodedAt) }
client.decoder.onDiscontinuity = { [weak view] reason in view?.noteDecoderDiscontinuity(reason) }
client.onDiscontinuity = { [weak view] reason in view?.noteDecoderDiscontinuity(reason) }
```

重点：

- 解码完立即进入 renderer submit；
- transport FEC 和 decoder discontinuity 都进入 `noteDecoderDiscontinuity`。

### 5.5 当前呈现路径

文件：`Sources/PS5Stream/Renderer.swift:583-620`

```swift
@objc private func displayLinkTick(_ link: CADisplayLink) {
    let now = CACurrentMediaTime()
    let targetAt = link.targetTimestamp
    lock.lock()
    ticks += 1
    // Occlusion must not stop presentation...
    guard presentProbe == .link, window != nil else { lock.unlock(); return }
    let duration = link.duration > 0 ? link.duration : 1.0 / 60.0
    if interpolating && interpolationMode == .fps60 && cadence.halfRate,
       now - lastPresentAt < min(max(duration, 1.0 / 60.0), 1.0 / 30.0) - 0.004 {
        skipThrottle += 1
        lock.unlock()
        return
    }
    var frame = pending.isEmpty ? nil : pending.removeFirst()
    if frame == nil { skipNoPending += 1 }
    lock.unlock()
    guard var frame else { return }
    frame.emittedAt = now
    presentLock.lock()
    guard let drawable = metalLayer.nextDrawable() else {
        presentLock.unlock()
        lock.lock()
        noDrawable += 1
        lock.unlock()
        return
    }
    let rendered = renderFrame(frame: frame, drawable: drawable,
                               tickAt: now, targetAt: targetAt)
    presentLock.unlock()
    lock.lock()
    if rendered { lastPresentAt = CACurrentMediaTime() } else { dropped += 1 }
    lock.unlock()
}
```

文件：`Sources/PS5Stream/Renderer.swift:638-654`

```swift
let visible = window.occlusionState.contains(.visible)
lock.lock()
viewVisible = visible
lock.unlock()
occlusionObserver = NotificationCenter.default.addObserver(
    forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
) { [weak self] note in
    guard let window = note.object as? NSWindow else { return }
    self?.lock.lock()
    self?.viewVisible = window.occlusionState.contains(.visible)
    self?.lock.unlock()
}
guard presentProbe == .link, displayLink == nil else { return }
let dl = self.displayLink(target: self, selector: #selector(displayLinkTick(_:)))
dl.preferredFrameRateRange = preferredFrameRateRange()
dl.add(to: .main, forMode: .common)
displayLink = dl
```

重点：

- 当前未提交工作区从 `CAMetalDisplayLink` 改成了 `CADisplayLink + nextDrawable()`；
- `nextDrawable()` 在主 run loop 上同步调用；
- `allowsNextDrawableTimeout = true` 已启用；
- occlusion 状态仍在记录，但已经不再 gate presentation；
- 如果 `nextDrawable()` 返回 nil，当前代码直接 return，已经从 `pending` 移除的帧会丢失。

### 5.6 source gap / discontinuity / submit

文件：`Sources/PS5Stream/Renderer.swift:825-865`

```swift
func noteDecoderDiscontinuity(_ reason: String) {
    guard interpolationMode != .off else { return }
    interpolator?.noteDiscontinuity(reason)
}
func submit(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval = CACurrentMediaTime()) {
    if lastSourceDecodeAt > 0, decodeAt - lastSourceDecodeAt > 0.1 {
        noteDecoderDiscontinuity("source gap \(Int((decodeAt - lastSourceDecodeAt) * 1000)) ms")
    }
    lastSourceDecodeAt = decodeAt
    ...
    let repeatFrame = cadence.observe(pixelBuffer)
    let stillScene = cadence.stillScene
    ...
    let needsGeneration = on && cadence.halfRate
    if let ip = interpolator {
        ip.push(pixelBuffer, repeatFrame: repeatFrame, stillScene: stillScene,
                halfRate: cadence.halfRate, sourceFPS: 0, mode: mode,
                generate: needsGeneration,
                emit: { [weak self] pb, generated in
                    self?.enqueue(pb, decodeAt: decodeAt, cadenceAt: cadenceAt, generated: generated)
                })
    } else {
        enqueue(pixelBuffer, decodeAt: decodeAt, cadenceAt: cadenceAt)
    }
}
```

重点：

- FEC lost 触发一次 discontinuity；
- decoder error 触发一次；
- 下一帧发现 >100 ms source gap 又触发一次；
- 一次 FEC 事件可能清三次 generation history。

### 5.7 cadence reset / still scene

文件：`Sources/PS5Stream/FrameCadence.swift:30-43`

```swift
func reset() {
    previous.removeAll(keepingCapacity: true)
    motion = 2.0
    history.removeAll(keepingCapacity: true)
    halfRate = false
    stillScene = false
    halfVotes = 0
    fullVotes = 0
    uniqueThisSecond = 0
    uniqueRun = 0
    secondStart = CFAbsoluteTimeGetCurrent()
    gameFPS = 0
}
```

注意：`repeatRun` 没有被清空。

文件：`Sources/PS5Stream/FrameCadence.swift:55-68`

```swift
let isRepeat = diff < min(1.0, max(0.25, motion * 0.2))
if isRepeat {
    repeatRun += 1
    uniqueRun = 0
} else {
    repeatRun = 0
    uniqueRun += 1
    motion = motion * 0.9 + diff * 0.1
}
stillScene = isRepeat && (motion < 0.6 || repeatRun >= 6)
```

### 5.8 interpolator discontinuity/reset

文件：`Sources/PS5Stream/FrameInterpolator.swift:253-284`

```swift
func noteDiscontinuity(_ reason: String) {
    workQueue.async { [self] in
        if let pair = inFlightPair, pairScheduler.invalidate() == .releaseReal {
            pair.emit(pair.real, false)
        }
        epoch &+= 1
        previous = nil
        previousPTS = nil
        planner.reset()
        print("interpolation: discontinuity (\(reason)); generation history reset")
    }
}

func reset() {
    workQueue.async { [self] in
        if let pair = inFlightPair {
            if pairScheduler.invalidate() == .releaseReal { pair.emit(pair.real, false) }
        } else {
            pairScheduler.reset()
        }
        epoch &+= 1
        previous = nil
        previousPTS = nil
        planner.reset()
        failed = false
        retryAfter = 0
        cooldown.reset()
    }
}
```

### 5.9 generation plan 的 sourceFPS guard 未启用

文件：`Sources/FramePlanning/FrameGenerationPlan.swift:42-52`

```swift
let in30Band = sourceFPS == 0 || (sourceFPS >= 20 && sourceFPS <= 42)
guard mode == .fps60, halfRate, in30Band else {
    halfPhase = false
    generateCredit = 1
    consecutiveDrops = 0
    return .real
}
```

但 `Renderer.submit` 永远传 `sourceFPS: 0`，所以生产环境不检查 20–42 fps 区间。日志里出现过 `game 4 fps`, `game 8 fps`, `game 12 fps`, `game 18 fps`, `game 22 fps`。

---

## 6. 当前构建/验证状态

已执行并通过：

```text
git diff --check
swift build -c release
swift test --filter FramePlanningTests
Tools/make-app.sh
```

测试结果：19/19 通过。

本地确定性播放：

- `/tmp/ps5-motion-phases.mov`
- `PS5STREAM_BURST=1`
- 30→60 / 2160p / MetalFX / deband
- 没有崩溃，静止段不再被人为降到 30 fps
- 但该模拟无法覆盖真实 chiaki FEC/音频同卡问题。

当前 git：

```text
HEAD 2ca54c5
工作区有大量未提交改动
```

不要 commit/push，等专家结论。

---

## 7. 请专家回答的问题

### A. 传输 / 接收线程 / 音频一起卡

#### Q1

日志中：

```text
chiaki: StreamConnection reporting corrupt frame(s)
chiaki: Video receiver could not flush frame.
```

对应 `video_cb` 的 `frames_lost` 和 `recovered` 分别是什么？

当前 `Sources/CPS5/ps5.c:123-127` 丢弃了 `recovered`：

```c
static bool video_cb(..., int32_t frames_lost, bool recovered, void *user)
{
    (void)recovered;
    return s->cfg.video_cb(buf, size, frames_lost, s->cfg.user);
}
```

是否应该把 `recovered` 传给 Swift 层，避免把 FEC 恢复后的帧误判成新的不连续？

#### Q2

当前 `StreamClient.swift:117-127` 在 chiaki 视频回调里同步调用：

```swift
let ok = me.decoder.decode(...)
```

而 `HEVCDecoder.swift:174-203` 使用：

```swift
VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], ...)
```

没有异步 flag，回调在 `DecodeFrame` 返回前执行。

请判断：

- 这条路径是否会阻塞 chiaki/Takion 接收线程？
- 是否会把视频问题扩大成音频也一起卡？
- 是否必须把解码移出接收线程，或使用异步 VT decode？

#### Q3

当前 `ps5.c:112-120` 的 `log_cb` 同步把每条 chiaki 日志经 `event_cb` 送到 Swift；`StreamClient.swift:188-189` 同步 `print("chiaki: \(text)")`。

日志里有 200+ 行 Missing unit / corrupt frame。

请判断：

- 这是否会在 FEC 爆发时阻塞接收线程？
- 是否应改成有界后台日志队列、合并重复 missing-unit 输出？

### B. 展示路径

#### Q4

上轮专家建议放弃 `CAMetalDisplayLink`，改 `CADisplayLink + nextDrawable()`。

但仓库已有验证显示 `CAMetalDisplayLink` 曾把 `cad-tick` 从约 5.6 ms 降到约 1.1 ms；当前 commit `2ca54c5` 仍是 `CAMetalDisplayLink` 路径。未提交工作区换成了：

```text
Renderer.swift:285     CADisplayLink?
Renderer.swift:585-620 main run loop 上 nextDrawable()
Renderer.swift:638-654 displayLink.add(to: .main, forMode: .common)
Renderer.swift:477     allowsNextDrawableTimeout = true
```

请明确：在 macOS 27.2 / 120 Hz / 远程视频场景，最终应使用哪条路径？

#### Q5

如果保留 `CADisplayLink + nextDrawable()`：

当前 `displayLinkTick` 在 main run loop 同步调用 `nextDrawable()`。drawable 暂时不可用时是否可能等待最长约 1 秒，从而卡住主线程、输入和设置面板？

`allowsNextDrawableTimeout = true` 是否足够，还是必须把渲染移出 main run loop？

#### Q6

当前 `Renderer.swift:601-613` 在调用 `nextDrawable()` 前已从 `pending` 移除帧；如果 drawable 为 nil，这帧直接丢失。

请确认应该：

- 放回 `pending` 头部；
- 还是计入 generated/real drop 并允许丢弃？

哪个计数器应作为权威？

#### Q7

`frameLatency` 现在在 `Renderer.swift:683-688` 已无实际展示效果，只是保存并打印。CADisplayLink 没有 `preferredFrameLatency`。

请确认：

- 删除 UI/CLI 的 Present 1/2；
- 还是映射到当前路径中某个真实参数？

### C. 插帧状态机

#### Q8

`FrameGenerationPlan.swift:46-47` 有：

```swift
let in30Band = sourceFPS == 0 || (sourceFPS >= 20 && sourceFPS <= 42)
```

但 `Renderer.swift:856-858` 永远传 `sourceFPS: 0`，生产环境禁用 20–42 fps guard。日志中出现过：

```text
game 4 fps
game 8 fps
game 12 fps
game 18 fps
game 22 fps
```

请确认是否应把 debounce 后的 `cadence.gameFPS` 传给 planner？

#### Q9

`FrameCadence.reset()` 当前未清 `repeatRun`：

```swift
func reset() {
    previous.removeAll(keepingCapacity: true)
    motion = 2.0
    history.removeAll(keepingCapacity: true)
    halfRate = false
    stillScene = false
    halfVotes = 0
    fullVotes = 0
    uniqueThisSecond = 0
    uniqueRun = 0
    secondStart = CFAbsoluteTimeGetCurrent()
    gameFPS = 0
}
```

请确认 reset 是否必须同时清：

- `halfRate`
- `stillScene`
- `repeatRun`
- history
- uniqueRun
- votes

#### Q10

一次 FEC/source gap 可能触发三次 discontinuity：

1. `StreamClient.swift:122-123` FEC lost
2. `HEVCDecoder.swift:147/159/172/197/202` decoder discontinuity
3. `Renderer.swift:830-833` source gap >100 ms

日志里能看到成对出现：

```text
interpolation: discontinuity (FEC lost ...)
interpolation: discontinuity (source gap 100 ms)
```

请确认是否应按 frame index / recovery epoch 合并，只清一次 interpolation history？

#### Q11

VT deadline 当前是 28 ms，但 README/roadmap 写的是 25 ms。另有 latency 在 callback 和 deadline 两条路径都会记录，p99 可能被 deadline 采样污染。

请确认：

- 正确 deadline 是 25、28，还是动态？
- 每个 pair 是否只应记录一次 VT latency？
- deadline 和 callback latency 是否应分开统计？

#### Q12

静止场景现在是：

- 60 fps 真实帧全部透传；
- 不调用 VT；
- 不做 real/drop 交替。

这个方向是否正确？如果不正确，请说明 PS5 Remote Play 静止 60 fps 流下应如何处理。

---

## 8. 当前工作区主要未提交改动

用于专家了解代码状态：

```text
 M README.md
 M Sources/FramePlanning/FrameGenerationPlan.swift
 M Sources/FramePlanning/GenerationCooldown.swift
 M Sources/PS5Stream/FrameCadence.swift
 M Sources/PS5Stream/FrameInterpolator.swift
 M Sources/PS5Stream/Renderer.swift
 M Tests/FramePlanningTests/FrameGenerationPlanTests.swift
 M Tests/FramePlanningTests/GenerationCooldownTests.swift
 M assets/readme/hero.svg
 M plans/2026-11-28-mac-veyra-roadmap.md
?? Tests/FramePlanningTests/FrameGenerationDropSimulationTests.swift
```

本阶段不要在专家未答复前继续改代码。
