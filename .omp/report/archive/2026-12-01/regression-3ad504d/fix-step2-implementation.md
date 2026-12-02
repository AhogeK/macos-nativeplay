# 实现报告：显式互斥模式 + HDR-only 静态滞回

日期：2026-12-02 · 状态：已实现、已验证、未提交、未推送

## 1. 本轮实现内容

基于 `3ad504d` 和上一轮阶段一止血修复，完成阶段二：

1. Low Latency 与 Frame Generation 显式互斥
   - 新增纯策略 `FrameGenerationPlan.isEffectivelyActive(frameGeneration:lowLatency:)`。
   - `Renderer.effectiveFrameGeneration` 统一冷启动、HUD、队列、presenter gate 的生效状态。
   - `setLowLatency` 开启时先停止 interpolator，再清队列；关闭时恢复用户 frameGeneration 偏好。
   - `setFrameGeneration` 在 lowLatency 开启时只保留偏好、不启动 interpolator。
   - SettingsPanel 显示真实状态：`On · frame generation suppressed by Low Latency`。

2. HDR-only 静态滞回
   - 新增 `FrameGenerationPlan.shouldBypassStaticHDR(currentlyBypassed:sad:)`。
   - 进入阈值 0.0015，退出阈值 0.0025。
   - 显式传入上一帧 bypass 状态，避免连续处于滞回带时丢失记忆。
   - 仅 HDR 入口调用；SDR 完全不受影响。

3. HDR 旁路基线维护
   - 静态旁路期间每帧更新 `previousBuffer`、`previousPTS`、`lastDecodeAt`。
   - 退出旁路进入运动时，VT 不会拿静止前的旧帧插值。

4. 异步覆盖竞态加固
   - `finish()` 保持并确认写回条件：
     `if generation == self.generation, previousBuffer === previousToAdapt { previousBuffer = adapted }`
   - 修复 queued HDR previous 为 raw `x420` 的风险：`process()` 先在锁内快照 `previousBuffer`，解锁后 `adaptSource`，再进入 SAD/插值。

## 2. 用户提出的 4 个细节逐项结果

| 用户指出的问题 | 处理结果 |
|---|---|
| 滞回不能用 `(previousSad, currentSad)` 推导 | 已改为 `shouldBypassStaticHDR(currentlyBypassed:sad:)`，并加 3 个 RED 测试 |
| 冷启动/HUD 必须接入 effectiveFG | 冷启动 `:288`、HUD `:1733-1735`、SettingsPanel `:158` 已接入 |
| HDR 旁路必须持续更新 previous/PTS/timestamp | `FrameInterpolator` 旁路分支已每帧更新 |
| `finish()` 异步覆盖竞态 | 身份判断保留并补注释；另修复 reviewer 发现的 queued HDR raw previous 问题 |

## 3. TDD

先写测试并观察 RED：

```text
type 'FrameGenerationPlan' has no member 'shouldBypassStaticHDR'
type 'FrameGenerationPlan' has no member 'isEffectivelyActive'
```

随后实现最小纯策略，scoped 测试转绿：

```text
Executed 17 tests, with 0 failures
```

新增/修改测试：

- `Tests/FramePlanningTests/FrameGenerationPlanTests.swift`
  - `testStaticHDRBypassEntersAtLowerThreshold`
  - `testStaticHDRBypassRemainsActiveInsideHysteresisBand`
  - `testStaticHDRBypassExitsAtUpperThreshold`
  - `testLowLatencySuppressesEffectiveFrameGeneration`
  - `testHUDHidesFrameGenerationSuppressedByLowLatency`

未写自动单测的部分：Renderer/FrameInterpolator 的真机 displaylink、CAMetalLayer、VT completion 时序。当前测试 target 不依赖可执行 target `PS5Stream`，无法无 mock 地验证这些 host 行为；以静态审查和实机 HUD/画面验收覆盖。

## 4. 独立审查

两轮 reviewer：

- LogicReviewer 初轮发现：
  - P1：queued HDR previous 未 adapt 就进入 SAD。
  - P2：setLowLatency(true) 先清队列后 stop，VT late callback 可能污染低延迟队列。
- 两项均已修复，re-review 结论：无剩余 blocker。
- StyleConsistencyReviewer 初轮发现：
  - `lastDecodeAt` 在 reset 块被替换掉。
  - suppression 文案不一致。
  - SettingsPanel 重复推导 effectiveFG。
  - finish guard 缺少 rationale。
- 全部已修复，re-review 结论：无 P0/P1/P2 blocker。

## 5. 验证

最后一次代码修改后的验证：

```text
swift_test=0
diff_check=0
build=0
Executed 92 tests, with 0 failures
Test run with 17 tests in 4 suites passed
git diff --check clean
build/PS5Stream.app built (build 58)
```

构建有既存 Homebrew libnghttp2 的 macOS 27.2 object 链接到 macOS 26.0 deployment target 警告；与本次改动无关。

## 6. 包

```text
build/PS5Stream-step2-fix-2026-12-02.zip
SHA-256 c7ac190393824ee186daf597b8e6ee1fe9e462047ea06b00375490689d521ca2
```

完整工作树 diff：

```text
.omp/report/2026-12-01/regression-3ad504d/fix-step2-implementation.diff
```

## 7. 实机只需核对两点

1. Low Latency 开启：
   - HUD 不再显示插帧生效。
   - SettingsPanel 明确显示 `frame generation suppressed by Low Latency`。
   - 移动视角不应再出现 SDR lowLatency+插帧的抖动/额外延迟。

2. Frame Generation 开启且 Low Latency 关闭：
   - HDR 静态文字不应再奇偶帧闪烁。
   - 转视角应保持插帧流畅，不应恢复运动断层。

## 8. Git 状态

- 未提交、未推送。
- `HEAD` 仍为 `3ad504d`。
- 工作区包含阶段一和阶段二修改，以及报告目录。

## 9. 最终清理（不因“非本次引入”跳过）

最终构建还可能观察到的 warning 也已全部处理：

- `FrameGenerationPlan.isHUDActive` 接收 `frameGeneration` 与 `lowLatency`，低延迟抑制进入纯策略；Renderer 传原始状态，测试不再同义反复。
- `FrameGenerationPlan.isEffectivelyActive` 文档说明只处理模式冲突，刷新率 gate 仍在 `isActive` / `isHUDActive`。
- `FrameGenerationSourceTests` helper 移到所有测试之后。
- 删除 `Renderer.swift` 未使用 `hdr` 绑定；`configureEDR` weak capture 改为显式 `[weak self = self]`，保留原生命周期语义。
- 删除 `Stage0Trace.swift` 中未使用的 `preEncode`、`presentEncode`、`encode` 绑定。
- 所有链接时 `minos 27.x > 26.0` 的静态库重建到 `minos 26.0` 并 vendored：
  - `vendor/openssl/lib/libssl.a`
  - `vendor/openssl/lib/libcrypto.a`
  - `vendor/miniupnpc/lib/libminiupnpc.a`
  - `vendor/libevent/lib/libevent.a`
  - `vendor/libevent/lib/libevent_pthreads.a`
  - `vendor/libnghttp2/lib/libnghttp2.a`
- `Package.swift` 保持 `platforms: [.macOS("26.0")]`，不靠抬高 deployment target 或 `-w` 屏蔽 warning。

最终验证：

```text
swift_test=0
diff_check=0
build=0
warnings=0
```

两轮最终独立 reviewer（logic/style）均无 blocker。

## 10. 设置页交互修复

- 新增 `Sources/FramePlanning/StreamMode.swift`：`VSync 60` / `Low latency` / `Frame generation 60→120` 三选一互斥模式。
- `Sources/FramePlanning/SettingsMigration.swift` 将旧的两个 boolean 迁移为单一 mode；若 `lowLatency=true` 且 `frameGeneration=true`，统一归并为 `.lowLatency`。
- `Renderer` 内部改为单一 `streamMode` 状态，派生 `lowLatency` / `frameGeneration`，冷启动写回互斥后的两个兼容键。
- `SettingsPanel` 删除两个并列 checkbox，改为单个 `Mode` 下拉框与模式说明。
- 新增 `Tests/FramePlanningTests/StreamModeTests.swift`，先 RED 后 GREEN，覆盖 legacy 双开归并、FG-only、none、互斥 flags。

实机 UI 截图核对：设置面板只显示 `Mode` 下拉框，选中 `Low latency`，说明为 `Direct present · may tear · no frame generation`；没有独立的 Low Latency / Frame Generation checkbox。

最终 UI 改动后的验证：`swift test` 97 XCTest + 17 Swift Testing 全通过，`git diff --check` 干净，`Tools/make-app.sh` 构建成功且零 warning。

## 11. 最终用户核对与延迟结论

用户已完成真机核对：之前列出的所有验证项都通过；唯一剩余观察是开启帧生成相比不开至少多约 50 ms 延迟。

结论：这不是新引入的交互/渲染 bug，而是当前插帧模式的固有代价，属于已接受的 Fixed-cadence Frame Generation 模式权衡。

代码依据：

- `Sources/PS5Stream/Renderer.swift:1437` 的 HUD `latency` 是 `readyAt - submittedAt`，其中 `submittedAt` 是帧的 `decodeAt` / PTS，不是输入时间戳；它反映管线排队与呈现节拍，不是网络 RTT。
- `Sources/PS5Stream/Renderer.swift:1066-1074`：插值帧的 `decodeAt` 使用 midpoint PTS，真实帧和插值帧都在 VT completion 后成对入队。
- `Sources/FramePlanning/FrameGenerationPlan.swift:58-65`：插帧模式 `realOnlyOutputCount=2`、`queueLimit=8`；非插帧为 1 / 3。
- `Sources/PS5Stream/Renderer.swift:791-794`：插帧模式使用 `frameGenerationInterval` 的固定节拍 gate；low-latency presenter 在 `generationActive` 时停用。
- 60 fps 源生成 120 fps 需要先拿到当前真实帧才能生成 midpoint，当前实现还把真实帧/插值帧成对排队并按固定节拍呈现，端到端 HUD 延迟增加约 50 ms 与这条链路一致。

决策：不继续在 Low Latency 模式下“优化插帧延迟”，因为产品状态已经明确互斥：

- Low Latency：低延迟、直出、无插帧。
- Frame Generation：118–120 FPS 平滑度，接受约 1–2 帧以上的固有延迟。

该 50 ms 记录为已知模式代价，不作为 blocker；若未来目标是低延迟插帧，需要换预测式/外插式架构，而不是继续调当前 midpoint interpolation + fixed-cadence 管线。

## 12. 后续降延迟计划修正（封版后执行，本版不改）

用户确认先封版，再推进 Frame Generation 降延迟。进入 Phase 1 前必须纳入两项队列耦合修正，否则直接收紧 `queueLimit` 会造成半对丢帧和时序抖动。

### 12.1 `readyPool` 容量与 `queueLimit` 必须联动

- 当前 `readyPool` 容量为 3，插帧模式下 `queueLimit` 若为 4，`preRenderQueue` 可先把 `ready` 填满到 3，使新帧对只能入队第一帧，第二帧被直接丢弃，破坏 `[T(n-0.5), T(n)]` 完整性。
- Phase 1 必须同时约束：
  - `queueLimit = 4`
  - 插帧模式 `maxReadyFrames = 2`
  - 预留 1 个 readyPool slot 给正在上屏的帧
- 目标是不变量：`ready + pending` 最多容纳 2 组完整帧对，不能出现半对。

### 12.2 `enqueueInterpolated` 必须原子成对入队

- 当前 `enqueueInterpolated` 连续调用两次独立 `enqueue`，两次各自加锁并 signal。
- 高并发下 `preRenderQueue` 可能在第一帧入队后、第二帧入队前取走半对，导致按对淘汰误判。
- Phase 1 必须新增单次持锁的 `enqueuePair(first:second:)`：
  - 一次 lock 内完成旧对淘汰、两帧写入、一次 `preRenderWake.signal()`；
  - `onRealOnly` 在插帧态输出两拍真实帧时也必须走同一路径。

### 12.3 阶段计划

| 阶段 | 内容 | 目标 |
|---|---|---|
| Milestone 0 | 当前工作树封版并提交、打 tag | 70–90 ms 已知基线，可回退 |
| Phase 1 P0 | `queueLimit=4`、`maxReadyFrames=2`、原子成对入队、按整对淘汰 | 42–52 ms，无半对撕裂 |
| Phase 2 P1 | HDR 10↔8 bit 转换迁至 Metal Compute | 40–48 ms，HDR 对齐 SDR |
| Phase 3 P2 | 独立分支验证预测式外插 $T_{n+0.5}$ | 25–35 ms，评估边缘伪影 |

Phase 1 验收：118–120 FPS 稳定、无半对撕裂、Wi-Fi 抖动后可自动排空、SDR/HDR HUD Latency P50/P95 同步下降。

### 12.4 Phase 1 追加并发边界修正

用户补充推敲后，Phase 1 还必须堵住两项并发边界，否则 `enqueuePair` 仍可能留下半对：

1. **preRender 解锁执行期间的半对悬空**
   - `startPreRenderLoop()` 加锁取出 `pending.removeFirst()` 后会释放 `self.lock` 再执行 `preRender(...)`。
   - 若此时 `pending` 从完整一对 `[A1, A2]` 变成只剩 `A2`，新帧对 `[B1, B2]` 到达时仅靠 `pending.count >= 2` 会误判，形成 `[A2, B1, B2]`，后续出现 `A1 -> B1` 半对错位。
   - 修正：维护 `preRenderInFlight` 状态；`enqueuePair` 淘汰时发现 `pending.count % 2 == 1`，先删除半对残余；`preRender` 写回 `ready` 时如发现配对后半帧已被淘汰，直接释放 slot 不入 ready。

2. **onRealOnly 双拍必须统一走 enqueuePair**
   - 插帧模式下 `onRealOnly` 的首帧、HDR 静态滞回旁路、场景硬切都输出两拍真实帧。
   - 这两拍不能用两次独立 `enqueue`，必须调用同一个持锁 `enqueuePair`，否则静态旁路切换瞬间也会破坏偶数对齐。
   - `PresentationGate` 在帧生成模式下只按 `frameGenerationInterval ≈ 8.33 ms` 节拍放行，不绑定帧序号；整对跳过陈旧帧后下一拍自然呈现最新帧对，不需要额外 reset。

### 12.5 Phase 2 / Phase 3 架构边界

- Phase 2 的 HDR 10↔8 bit Metal Compute 转换必须封装为独立轻量转换器，自持 `CVMetalTextureCache` 与 compute pipeline，仅注入共享 `MTLDevice`，不反向耦合 `RenderView` 的 readyPool / slot 状态。
- Phase 3 的外插路线不能复用 `VTLowLatencyFrameInterpolationConfiguration`：它只支持 `0 < interpolationPhase < 1` 的内插且不暴露运动矢量；需要独立分支自研 Metal block matching / optical flow 与前向重投影。

### 12.6 修订后的阶段表

| 阶段 | 核心改动 | 目标延迟 | 验收 |
|---|---|---:|---|
| Milestone 0 | 当前工作树拆两笔 commit 并打 baseline tag | 70–90 ms | test/build 全绿，工作树干净 |
| Phase 1 P0 | `maxReadyFrames=2`、`queueLimit=4`、原子 `enqueuePair`、`preRenderInFlight` 半对防护 | 42–52 ms | SDR/HDR 同步下降，118–120 FPS，无半对跳变 |
| Phase 2 P1 | 独立 Metal Compute 替代 CPU LUT | 40–48 ms | HDR 转换 < 0.3 ms，减少 busy 重排 |
| Phase 3 P2 | 独立分支自研前向光流外插 | 25–35 ms | 评估快速转视角遮挡拉伸伪影 |
