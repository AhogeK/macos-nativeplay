# PS5Stream 30→60 帧生成间歇性掉帧 — 背景 · 实测 · 已失败的路 · 请你给的

2026-11-28 · 分支 `main` · 现象：显式选择 `30→60` 插帧后，真实 PS5 串流仍出现间歇性掉帧；原生模式和直接使用 chiaki-ng 在同一网络与码率设置下正常。

## 背景

PS5Stream 是 macOS 26+ 的原生 PS5 Remote Play 客户端。PS5 以 1080p60 发送画面；30 fps 游戏以重复图片的形式嵌入该 60 fps 流。应用显式选择 `30→60` 后，应在重复图片中生成一张 0.5 相位中间帧，再送出真实帧；选择 Native 时不生成。当前 bitrate 固定为 `100000 kbps`，这不是待排查变量。

当前实现已经经历数轮主干重构，不能把后面的现象当成早期单点 bug：

| # | 改动 | 结果 |
|---|---|---|
| 1 | 用单一 pair scheduler 替换全局 token 队列；一个真实帧最多等待一个 VT 结果，deadline 或更新唯一帧先释放真实帧 | 消除了 token 卡死；本地 still/motion/burst 回放通过 |
| 2 | 把 VT `done.wait` 换成异步 completion + deadline race；epoch 丢弃过期结果 | 真实帧不再被 VT 模型阻塞；真实流仍偶发掉帧 |
| 3 | 解码、日志移出 chiaki/Takion 接收线程；`video_cb` 只复制压缩字节 | 启动期 FEC/日志雪崩减少；后续掉帧仍存在 |
| 4 | `CAMetalDisplayLink` 改成 `CADisplayLink + nextDrawable()`，Metal 编码移到 `renderQueue` | 消除了 7–97 s 回调停摆类症状；仍有间歇性掉帧 |
| 5 | 删除基于 `gameFPS`/cadence latch 的插帧开关；`FrameGenerationPlan` 只看显式 mode、重复帧、静止场景和可生成状态 | 用户确认方向正确；最近真实流仍有约 50 fps 的掉帧窗口 |
| 6 | 静止场景透传全部真实帧，不把 60 fps 素材降到 30 fps；Artifact Clean-up 保留为默认开启 | 静止段 60 fps；暗色渐变分隔感由 Artifact Clean-up 解决 |

**已知仍未解决**：显式插帧模式中的间歇性约 49–58 fps 输出窗口。日志中的 `lost 0`、`decode errors 0`、GPU 约 4 ms 和 `drop g/r 0/0` 不能解释这些窗口；`interp skip` 同期从 36 增长到 146，但当前只有一个累计计数，无法区分 busy / deadline / pool / EOS / recovery 原因。

## 一、涉及的代码

### `Sources/FramePlanning/FrameGenerationPlan.swift` — 显式插帧决策

```swift
public mutating func decide(arrived: Double, repeatFrame: Bool, stillScene: Bool,
                            mode: FrameGenerationMode,
                            canGenerate: Bool) -> Decision {
    guard mode == .fps60 else {
        halfPhase = false
        generateCredit = 1
        consecutiveDrops = 0
        return .real
    }

    if stillScene {
        consecutiveDrops = 0
        halfPhase = true
        lastUniqueAt = arrived
        return .real
    }
    let keep: Bool
    if repeatFrame {
        consecutiveDrops += 1
        if consecutiveDrops > 2 {
            consecutiveDrops = 0
            halfPhase = true
            return .real
        }
        halfPhase = false
        keep = false
    } else {
        consecutiveDrops = 0
        halfPhase = true
        keep = true
    }
    guard keep else { return .drop }
    if lastUniqueAt >= 0 {
        generateCredit = min(generateCredit + (arrived - lastUniqueAt) * 60 - 1, 1.5)
    }
    lastUniqueAt = arrived
    if canGenerate, generateCredit >= 0.5 {
        generateCredit -= 1
        return .generated(0.5)
    }

    return .real
}
```

机制：显式 mode 始终留在 `_fps60_`；重复图片最多被丢弃两次，连续 3 张以上重复时透传一张真实帧以避免静止段冻结。一个唯一图片只有在 `canGenerate` 且 credit 足够时生成中间帧，否则只出真实帧。

### `Sources/PS5Stream/FrameInterpolator.swift` — 单一 VT pair 状态机

```swift
func push(_ frame: CVPixelBuffer, repeatFrame: Bool = false, stillScene: Bool = false,
          mode: InterpolationMode = .fps60, generate: Bool = true,
          emit: @escaping (CVPixelBuffer, Bool) -> Void) {
    let arrived = CACurrentMediaTime()
    workQueue.async { [self] in
        let now = CACurrentMediaTime()
        if failed && now >= retryAfter { failed = false }
        let interval = lastArrivalAt > 0 ? now - lastArrivalAt : 1.0 / 60.0
        lastArrivalAt = now
        cooldown.observeArrival(now, interval: interval)
        noteCooldownState()

        let wantsEndpoints = mode != .off
        if let pair = inFlightPair, (!repeatFrame || stillScene),
           pairScheduler.expire(pair.id) == .releaseReal {
            pair.emit(pair.real, false)
            bumpSkipped()
            if pair.epoch == epoch, !stillScene { bumpVTLate() }
        }

        if recoveryPriming {
            recoveryPriming = false
            if wantsEndpoints { remember(frame) }
            emit(frame, false)
            return
        }

        let ready = generate && !failed && inFlightPair == nil && cooldown.allowsGeneration(at: now)
        let decision = planner.decide(
            arrived: arrived, repeatFrame: repeatFrame, stillScene: stillScene,
            mode: mode == .off ? .off : .fps60,
            canGenerate: ready)

        switch decision {
        case .drop:
            bumpDropped()
            if wantsEndpoints && stillScene { remember(frame) }
        case .real:
            if wantsEndpoints { remember(frame) }
            if wantsEndpoints && generate && !ready { bumpSkipped() }
            emit(frame, false)
        case .generated:
            if #available(macOS 26.0, *), ready {
                startGeneration(frame, emit: emit)
            } else {
                if wantsEndpoints { remember(frame) }
                bumpSkipped()
                emit(frame, false)
            }
        }
    }
}
```

```swift
deadlineQueue.asyncAfter(deadline: .now() + .milliseconds(28)) { [weak self] in
    guard let self else { return }
    self.workQueue.async { self.resolveDeadline(pair) }
}
deadlineQueue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
    guard let self else { return }
    self.workQueue.async { self.resolveLost(pair) }
}
```

```swift
private func resolve(_ pair: PendingPair, output: CVPixelBuffer, error: Error?) {
    guard inFlightPair === pair else { return }
    let elapsed = (CACurrentMediaTime() - pair.started) * 1000
    noteVTExecution(elapsed)
    let outcome = pairScheduler.complete(pair.id)

    inFlightPair = nil
    counters.lock(); _inFlight = 0; counters.unlock()
    if error != nil || pair.epoch != epoch {
        if let error { print("interpolation: failed (\(error)); showing real frames") }
        if error != nil { hardFailure() }
        if outcome == .emitPair { pair.emit(pair.real, false) }
        return
    }
    guard outcome == .emitPair else { return }
    CVBufferPropagateAttachments(pair.real, output)
    bumpGenerated()
    cooldown.noteSuccess()
    pair.emit(output, true)
    pair.emit(pair.real, false)
}
```

`bumpSkipped()` 被 8 个不同分支共用：新唯一帧使旧 pair 过期、planner 返回 real 但 `!ready`、session/model 未准备好、参数或 pool 构造失败、pair scheduler 拒绝、deadline、lost callback、生成的 pair 在 completion 时已被 deadline 释放。当前日志只输出总和，无法归因。

### `Sources/PS5Stream/Renderer.swift` — 提交、队列和显示

```swift
private var queueLimit: Int {
    guard interpolating else { return 1 }
    if buffered { return maxQueued + 4 }
    switch interpolationMode {
    case .fps60: return 3
    case .off: return maxQueued
    }
}
```

```swift
func submit(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval = CACurrentMediaTime()) {
    let on = interpolationMode != .off
    if on != wasInterpolating {
        wasInterpolating = on
        interpolator?.reset()
        cadence.reset()
    }
    let repeatFrame = cadence.observe(pixelBuffer)
    let stillScene = cadence.stillScene

    let cadenceAt = CACurrentMediaTime()
    let mode = interpolationMode
    if let ip = interpolator {
        ip.push(pixelBuffer, repeatFrame: repeatFrame, stillScene: stillScene,
                mode: mode, generate: on,
                emit: { [weak self] pb, generated in
                    self?.enqueue(pb, decodeAt: decodeAt, cadenceAt: cadenceAt, generated: generated)
                })
    } else {
        enqueue(pixelBuffer, decodeAt: decodeAt, cadenceAt: cadenceAt)
    }
}
```

```swift
while pending.count > limit {
    if let i = pending.firstIndex(where: { $0.generated }) {
        pending.remove(at: i)
        droppedGenerated += 1
    } else {
        pending.removeFirst()
        droppedReal += 1
    }
    dropped += 1
}
```

```swift
if interpolating && interpolationMode == .fps60,
   tickAt - lastPresentAt < min(max(duration, 1.0 / 60.0), 1.0 / 30.0) - 0.004 {
    skipThrottle += 1
    lock.unlock()
    return
}
```

机制：显式插帧模式始终使用 3 帧 pending 队列；生成帧优先被丢弃，真实帧优先保留。显示 tick 仍然执行一次约 16.7 ms 的节流，但节流发生在 `renderQueue`，不是 chiaki 接收线程。`in fps` 统计的是 `enqueue` 的帧数，`shown fps` 统计的是完成 present 的帧数。

### `Sources/PS5Stream/StreamClient.swift` — 接收线程与解码队列

```swift
private struct DecodeJob {
    let data: Data
    let framesLost: Int32
    let recovered: Bool
}
```

```swift
func enqueue(_ job: DecodeJob) {
    condition.lock()
    defer { condition.unlock() }
    guard !stopped else { return }
    if jobs.count >= capacity {
        jobs.removeFirst()
        dropped += 1
    }
    jobs.append(job)
    condition.broadcast()
}
```

```swift
cfg.video_cb = { buf, size, lost, recovered, user in
    let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
    let started = DispatchTime.now().uptimeNanoseconds
    let data = buf.map { Data(UnsafeBufferPointer(start: $0, count: size)) } ?? Data()
    me.decodeInbox.enqueue(DecodeJob(data: data, framesLost: lost, recovered: recovered))
    me.metricsLock.lock()
    me._videoCallbacks += 1
    me._bytesReceived += size
    me._largestFrame = max(me._largestFrame, size)
    me._framesLost += Int(lost)
    me.recordCallbackDurationLocked(DispatchTime.now().uptimeNanoseconds - started)
    me.metricsLock.unlock()
    return !me.decodeInbox.consumeIDRRequest()
}
```

```swift
private func process(_ job: DecodeJob) {
    if job.framesLost > 0 || job.recovered {
        var detail: [String] = []
        if job.framesLost > 0 { detail.append("FEC lost \(job.framesLost) frame(s)") }
        if job.recovered { detail.append("FEC recovered reference") }
        onDiscontinuity?(detail.joined(separator: ", "))
    }
    let ok = job.data.withUnsafeBytes { decoder.decode($0.bindMemory(to: UInt8.self)) }
    if !ok {
        metricsLock.lock()
        _decodeFailures += 1
        metricsLock.unlock()
        decodeInbox.markNeedsIDR()
        onDiscontinuity?("decode failed")
    }
}
```

`videoCallbackMaxMs` / `videoCallbackP95Ms` 已在代码中统计，但没有进入当前每秒日志；`DecodeInbox.dropped` 也没有进入当前每秒日志。因此，最近掉帧窗口无法从现有日志直接判定 chiaki 回调或 8 帧解码 inbox 是否溢出。

## 二、实测

### 方法

1. 读取 `~/Library/Logs/PS5Stream.log` 中 2026-11-28 12:51–12:52 的真实 PS5 会话。该日志由应用每秒调用 `Renderer.record` 写出一次，包含显示、生成、网络和解码计数。
2. 对 12:52:11–12:52:31 的连续 21 秒逐秒读取 `in fps`、`shown fps`、present gap、VT percentiles、`lost`、`decode errors`、`drop g/r`、`interp skip`。
3. 对照组包括：同一构建播放 `/tmp/ps5-motion-phases.mov` 的 16 秒确定性回放、同一实现关闭插帧的历史日志、以及 `cadence` 自动门控尚未删除时的 12:04 日志。

### 数据

| 时间 / 来源 | `in fps` | `shown fps` | present p95 | GPU | decode | `lost` / decode errors | `drop g/r` | VT p50/p95/p99 | `interp skip` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 12:52:10 真实流 | 60 | 59 | 16.7 ms | 3.92 ms | 1.9 ms | 0 / 0 | 0/0 | 20.3/23.5/25.0 | 34 |
| 12:52:11 真实流 | 53 | 55 | 33.3 ms | 3.61 ms | 1.6 ms | 0 / 0 | 0/0 | 20.3/24.2/25.3 | 36 |
| 12:52:14 真实流 | 52 | 51 | 33.3 ms | 3.88 ms | 2.4 ms | 0 / 0 | 0/0 | 20.5/25.0/26.9 | 62 |
| 12:52:19 真实流 | 51 | 49 | 41.7 ms | 3.69 ms | 2.6 ms | 0 / 0 | 0/0 | 21.0/25.3/26.6 | 76 |
| 12:52:21 真实流 | 56 | 56 | 33.3 ms | 3.97 ms | 2.2 ms | 0 / 0 | 0/0 | 21.1/25.4/26.4 | 100 |
| 12:52:26 真实流 | 52 | 53 | 41.7 ms | 3.79 ms | 2.9 ms | 0 / 0 | 0/0 | 20.9/25.6/26.0 | 126 |
| 12:52:31 真实流 | 54 | 54 | 33.3 ms | 3.69 ms | 2.9 ms | 0 / 0 | 0/0 | 20.6/25.6/26.0 | 146 |
| 12:52:32 真实流 | 59 | 59 | 16.7 ms | 3.86 ms | 2.1 ms | 0 / 0 | 0/0 | 20.5/25.5/26.0 | 146 |
| 本地确定性回放 16 s | 58–60 | 58–60 | 16.7–16.9 ms | 3.2–4.2 ms | 未单独采样 | 0 / 0 | 0/0 | 18.6–19.4/19.4–20.7/24.1–26.7 | 4 |

`interp skip` 在 12:52:11 到 12:52:31 的 20 秒内从 36 增长到 146，增加 110 次，平均约 5.5 次/秒。30 fps 源若每秒生成 30 张中间帧，少生成约 5.5 张会把输出压到约 54.5 fps，和同期 `in/shown` 的 49–58 fps 同量级。这是相关性推断，不是对 skip 原因的直接测量。

12:51:05–12:51:07 另有独立 FEC 事件：

```text
heartbeat: record age 2.0 s, decode age 0.0 s, emit age 0.0 s, link ticks 212, taken 0, pending 0, visible yes, hidden-skip 0, vt 0, gen cool=no late=0 hard=0, gen-overwrite 0, cb c/e/x 0/0/0, present cb/fb 0/0, throttle/pending 0/212, fail d/t/p/c/e 0/0/0/0/0
interpolation: discontinuity (parameter sets); generation history reset
chiaki: FEC failed
chiaki: StreamConnection reporting corrupt frame(s) from 2 to 2
chiaki: Detected missing or corrupt frame(s) from 2 to 11
12:51:06 ... in 0 fps, shown 0 fps ... GPU 11.59 ms ... net 0.3 Mbit/s (0.7 Mbit/2.69s)
interpolation: discontinuity (FEC lost 1 frame(s)); generation history reset
render: emit gap 54.5 ms (max 54.5), input age -0 ms, queue 0/3, interp 0, generated no
chiaki: Missing unit x34 (coalesced)
```

该事件与 12:52:11–12:52:31 的掉帧窗口相隔约一分钟，不能合并为同一次故障。`lost 0` 只表示 chiaki 传入的 `frames_lost` 在该秒为 0；`recovered` 标志会触发 discontinuity，但没有单独进入统计行，因此不能把 `lost 0` 解释为“完全没有传输损伤”。

### 仪器可靠性

- `Renderer.record` 每秒打印一次，是应用内时钟，可重复；其 `in fps` 是 `enqueue` 计数，不等于 chiaki 收包率。
- `interp skip` 是累计计数，不区分 8 个 skip 分支，是当前最关键的盲点。
- `vt p50/p95/p99` 只记录真实 completion，不记录 deadline 超时前的估算值，也不记录根本没提交的 job。
- `videoCallbackMaxMs`、`videoCallbackP95Ms`、`DecodeInbox.dropped`、`logQueueDropped` 存在于代码但没有打印，不能用于这轮日志判断。
- 本地确定性回放证明 scheduler 在“无真实网络抖动、固定 30 fps 重复图样”下稳定，不能证明真实 Wi‑Fi/FEC/恢复路径稳定。
- 用户的主观“明显掉帧”是现象报告；本文不把它当作帧计时数据。运行时数字只说明 12:52 窗口确有 49–58 fps、present p95 25–41.7 ms。

## 三、结论

1. 最近的掉帧不是由 GPU、解码 CPU 时间、VT 模型超时到 300 ms，或 renderer 队列溢出直接造成：GPU 3.6–4.2 ms，decode 1.6–3.5 ms，VT p99 约 26 ms，deadline 28 ms，`drop g/r 0/0`。
2. 同一窗口也不是已经观察到的 FEC 爆发：12:52:11–31 没有 `chiaki: FEC failed` / Missing unit / discontinuity；12:51 的 FEC 是独立事件。
3. 输出帧数下降与 `interp skip` 增长同量级；最直接的未解释点是“为什么每秒约 5–6 次生成没有发生”，而现有 `interp skip` 计数不能回答它。
4. 显式插帧门控已删除，cadence 只负责重复和静止判断；因此当前故障不能再用“自动切回 60 fps”解释。
5. 本地确定性测试与真实网络流之间的主要差别是到达时间抖动、FEC/recovered、参数集变化，以及 `DecodeInbox` 排队行为；这些路径尚未被逐项隔离。

## 四、未确定

- `interp skip` 分别来自 busy、deadline、session/model 未准备好、pool/参数失败、pair scheduler 拒绝、recovery、lost callback 中的哪一类 — 需要按原因输出计数器才能确定。
- chiaki 回调耗时和 8 帧 decode inbox 是否在 12:52 窗口溢出 — 指标已实现但未进入日志。
- `recovered == true && frames_lost == 0` 发生的频率，以及它触发 discontinuity 后是否造成额外 prime — 当前只打印 discontinuity 文本，没有计数。
- 120 Hz DisplayLink 上 `present gap p95 33.3/41.7 ms` 是显示调度抖动还是 pending 短暂空队列 — 当前日志没有同一时刻的 pending 深度逐帧记录。
- `in fps` 低于 60 是否全部由少生成一张中间帧造成，而不是源帧本身缺失 — 当前没有在同一个统计周期输出 chiaki `videoCallbacks`、decode 输出帧数、planner decision 计数。
- 主观“动起来模糊”是否有剩余独立成因 — 本文没有像素级 A/B；Artifact Clean-up 已解决暗色渐变分隔感，不等于验证运动清晰度。

## 已失败的路

1. **20 ms VT deadline** —— 本地回放中每个 callback 都超过 20 ms，全部生成被丢弃；提高后恢复生成。
2. **25 ms VT deadline + soft-late cooldown** —— 本地 p95 约 25–26 ms，正常尾部被误杀；cooldown 进一步造成连续 30 fps 段。现在 deadline 为 28 ms，soft late 只丢生成帧，不进入 cooldown。
3. **基于 cadence/gameFPS 的插帧硬门控** —— 12:04 日志出现 `cadence: game looks like 60 fps` 后立即关插帧，一秒后再打开，引起可见 flapping；已删除。
4. **静止帧隔帧丢弃** —— 把 1080p60 的静止段降到 30 fps；改成静止段全部真实帧透传、跳过 VT。
5. **`CAMetalDisplayLink + nextDrawable()` 混用** —— 触发 `CAMetalLayerInvalidOperation: -nextDrawable should not be called when using CAMetalDisplayLink`；`CAMetalDisplayLink` 自身还出现 7–97 s 回调停摆，已整体移除。
6. **主线程同步 `nextDrawable()` + dispatch timer fallback** —— 在真实流中出现长暂停；Metal 编码已移到 `renderQueue`。
7. **全局严格 token  emission queue** —— 任一 token 缺失会阻塞后续全部真实帧；已替换为单一 pair scheduler。
8. **只靠源帧率 / 运动 FPS 判断场景** —— 菜单、低动作、FEC 后 unique count 会掉到 4–22 fps，不能代表游戏目标帧率；`gameFPS` 现在只作统计。
9. **把 12:51 FEC 当成 12:52 掉帧原因** —— 两者相隔约一分钟，日志证据不支持合并。

## 请你给的

1. 在当前代码结构下，既不接受“自动关插帧”，又要避免每次 stalled VT 少输出一张中间帧，是否已有成熟做法？请给出具体调度状态和参数，不要只在现有 deadline / cooldown 数值中挑选。
2. 对于 VT completion 在 p95 25–26 ms、deadline 28 ms 但仍出现约 5.5 次/秒 `interp skip` 的系统，哪种 instrument 最能一次分清原因：按 skip reason 分桶、逐帧 decision trace、chiaki/decode inbox 计数，还是别的？请给出需要同时记录的最小字段集与采样窗口。
3. 在 120 Hz 主机上做 30→60 输出时，present gap p95 25–41.7 ms 与 `in` 50–58 fps 同时出现，业内通常如何区分“源帧没到”“生成被跳过”“显示节流”三层？请给出可判别的因果顺序。
4. 如果不允许未来帧、depth/motion vector 或游戏状态，且必须保持真实帧顺序不变，是否有比“deadline 后只出真实帧”更低可见抖动的处理方式？请给出代价与反例。
5. 如果只能先做一个实验来定位这轮 12:52 窗口，提出一个最值钱的单变量实验，并说明预期在哪个数字上出现分化。
