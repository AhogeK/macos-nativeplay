# Stage 2 专家反馈落地：Stage 0 埋点拆分与 framebufferOnly 安全检查

日期：2026-11-30  
背景：专家对 `.omp/report/2026-11-30/stage2-live-freeze-fix-and-vsync-queue.md` 的反馈指出两项真机验收前必须核实的隐患：默认 VSync 的 `qwait 0.0` 是埋点口径漂移；`presentReady` 用 `MTLBlitCommandEncoder` 写 `framebufferOnly = true` 的 drawable 有规范冲突。本报告记录核实、修复与验证结果。未提交 commit。

## 1. 结论

1. **规范冲突确实存在，已修复**：`framebufferOnly` 保持 `true`，drawble 只作为 render target；`makeBlitCommandEncoder` 已完全移除，改为 1:1 fragment render pass（新 `copyfrag` 管线）把 ready texture 拷到 drawable。
2. **埋点口径漂移已纠正**：旧 `qwait` 实际是 `decodedAt → preRenderStartedAt`，现明确标为 `dec→pre`；新增 `ready_wait`（preRender commit → present 取走 ready）和 `pres_c→pres`（present commit → presentedTime），并新增每秒 `pacer_hold` 计数。
3. HUD 的 `Present P50/P95` 标签是错的（数据实为 decode → pre-render GPU 结束），已改为 `Pre-render P50/P95`；“HUD 最终应显示哪个量”仍留给专家决定。
4. 全量测试通过，release app 构建成功；本地低延迟 60 fps 无错误。独立双复核均通过（逻辑正确、Metal/风格正确），仅余两个非阻断项：HUD 标签（已修）与既有的 `--test-overlay` 诊断开关（未纳入本次范围）。
5. **真机双模式已完成**：VSync 198 s、低延迟 416 s，全程无冻结。新埋点推翻了“VSync 35 ms 来自 ready 队列积压”的假设：`ready_wait 0.1 ms`、`queue peak 1`，真正的大头是 `pres_c→pres 24.2 ms`。

## 2. 隐患一：framebufferOnly 与 drawable 写入

核实结果：

- `Sources/PS5Stream/Renderer.swift` 中 `metalLayer.framebufferOnly = true` 保持不变，layer 像素格式 `.rgba16Float`。
- 原 `presentReady` 使用 `cb.makeBlitCommandEncoder()` + `blit.copy(... to: drawable.texture)`；这与 `framebufferOnly = true` 的“只能作为 render target”约束冲突。
- 修复：`shaderSource` 新增 `copyfrag`（nearest 采样、沿用 `vmain` 的 UV 约定）；新增 `copyPipeline`；`presentReady` 改为 `MTLRenderPassDescriptor` + `makeRenderCommandEncoder`，drawable 作为 color attachment，viewport 精确等于 ready texture 尺寸，管线为 `copyPipeline`，再 `cb.present(drawable)`。
- 全仓库检索确认 `Sources/` 与 `Tests/` 下不再有 `makeBlitCommandEncoder`。
- 未改用 `framebufferOnly = false`，因此不会引入 Composited 回退条件；本次未再做 Metal HUD 的 Direct 截图，按规范约束保持 Direct 前提。

## 3. 隐患二：Stage 0 埋点拆分

新增纯逻辑 `Sources/FramePlanning/StagePhaseTiming.swift`，先写 `Tests/FramePlanningTests/StagePhaseTimingTests.swift` 并确认 RED（4 个 `Cannot find 'StagePhaseTiming' in scope`），再实现 GREEN。三个量的定义：

| 指标 | 定义 | 用途 |
|---|---|---|
| `dec→pre` | decode 完成 → `preRender` 开始 | 暴露 1 槽背压；替代误导性的旧 `qwait` |
| `ready_wait` | preRender commit → present 取走 ready | 暴露 VSync 等拍与 pacer hold |
| `pres_c→pres` | present commit → presentedTime | 与旧基线 21–24 ms 严格对齐 |

`FrameTrace` 增加 `markPresentTaken` / `markPresentCommitted`；VSync 与低延迟两条路径都在 pacer/gate 放行后、真正进入 present 前打 `presentTaken`，`presentReady` 在 `cb.commit()` 后打 `presentCommitted`。`Stage0Trace.summary()` 现输出 `dec→pre … ready_wait … c→pres … pres_c→pres … pacer_hold …`。

本地低延迟实测样例（01:21:01，3440×1440）：

```text
pacer_hold 0 | stage0 recv 0.0/0.0 in-gap 16.7/16.9 send — dec→pre 0.0/0.1 ready_wait 0.0/0.1
cb-lag 4.9/4.9 wake 0.0/0.0 disp 0.0/0.0 draw 0.0/0.0 enc 0.2/0.5 gpu 1.4/2.7
gpu→pres 2.8/7.8 c→pres 5.0/10.6 pres_c→pres 4.9/10.5 lead 5.0/10.6 total 5.2/10.9 zero 0 ms
```

300 s 量级的用户真机低延迟 `total 3.6/8.1` 数据仍有效；本轮未改低延迟调度语义。

## 4. HUD 标签与复核

- `Sources/PS5Stream/HUDView.swift:90` 由 `Present P50/P95` 改为 `Pre-render P50/P95`，与 `latencySamples`（decode → pre-render GPU 结束）一致。
- 两位独立 reviewer：
  - 逻辑复核：marks 位置、`StagePhaseTiming` 语义、`pacerHolds` 锁内递增、快照顺序与 trims、无新增锁序/串行队列唤醒死锁、copy pass 与旧 blit 等价 —— 无正确性问题。
  - Metal/风格复核：无 blit 残留、`framebufferOnly=true`、copy shader 管线与 UV 约定正确、summary 标签不再误导、测试非同义反复 —— 通过。
- 非阻断项：`--test-overlay` 是早期 Stage 0 的诊断开关，仅在显式传 flag 时生效，未纳入本次改动，保留供后续诊断。

## 5. 验证

- TDD：新增 4 个 `StagePhaseTimingTests`，先 RED 后 GREEN。
- `swift test` 全量通过（含新增用例）；`git diff --check` 干净。
- `Tools/make-app.sh` 成功产出 `build/PS5Stream.app`。
- 本地 1080p60、低延迟 15 s：60/60 fps，`skipped 0`，`pacer_hold 0`，新指标齐全，无 Metal/assert 错误。
- 本地 VSync 15 s 遇到 `window: fullScreen true` 后的 drawable 交接停顿（`present gap 275/729 ms`，`draw 0.7/542.9 ms`，`ready_wait 16.9/555.5 ms`，`gpu` 仅 0.2/2.0 ms，`pres_c→pres` 14–23 ms）。复核结论：这是全屏 Space 切换时 CAMetalLayer/WindowServer drawable 供给问题，不是新 copy pass 或 pacing 回归；新埋点正好把它暴露出来。

## 6. 真机验收结果（已完成）

数据：2026-11-30 01:28:02–01:38:29，内置 XDR 4112×2580 @120 Hz，1920×1080 60 Hz 源，原生全屏。模式切换过渡秒（01:31:21–26、01:38:26–29）单独排除。`decode errors` 全程为 0，无 assert/崩溃。

| 模式 | 时段 | 秒数 | in / shown | skipped | dec→pre | ready_wait | gpu→pres | pres_c→pres | total p50/p95 | present gap | queue peak | pacer_hold | zero |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| VSync | 01:28:02–01:31:20 | 198 | 60 / 60 | 1 | 0.0 | 0.1 | 23.0 | 24.2 | **35.0 / 39.5** | 16.7 | 1.0 | 0（max 4） | 62 |
| Low latency | 01:31:27–01:38:25 | 416 | 60 / 60 | 2 | 0.0 | 0.0 | 0.2 | 3.3 | **3.7 / 9.0** | 15.45 | 1.0 | 1（max 31） | 88 |

逐项核对：

- **VSync**：`ready_wait 0.1 ms`、`queue peak 1`，不存在常驻 2 帧积压；`present gap 16.7` 稳定，`skipped 1/198 s`。关键修正：`total 35.0 ms` 的主因是 `pres_c→pres 24.2 ms`（present commit → presentedTime），不是 ready 队列深度。此前 `.omp/report/2026-11-30/stage2-live-freeze-fix-and-vsync-queue.md` 中“2 槽队列积压导致 35 ms”的假设被新埋点证伪；优化方向应转向显示/合成提交后的地板。
- **Low latency**：`total p50 3.7 ms` 达标，`p95 9.0 ms` 略高于 3–6 ms 目标；`dec→pre 0.0`、`ready_wait 0.0`，没有上游背压。`pacer_hold` 中位 1/s、最大 31/s；68/460 个低延迟秒 ≥20 次。按 `pacer_hold <20` 与 `≥20` 分组，`total p95` 分别为 9.1 和 9.6 ms，说明 pacer 没有把正常帧大幅误拦，`p95 9.0 ms` 更可能来自真机帧到达抖动。
- **fallback**：VSync 62、低延迟 88 个秒窗口出现 `presentedTime == 0` fallback；没有伴随冻结，但数量不小，需专家判断是否需要单独处理。
- `in/shown 60/60`、`skipped` 合计 3 秒、无解码错误，两模式均完成真机 60 s 以上验证。
- 撕裂主观验收：用户反馈匀速转视角时“撕裂感不算明显”。这是用户表述，日志不可验证；未额外推断 59.94/60 Hz 与 120 Hz 慢漂移是否产生扫过式撕裂线。

## 7. 仍开放

- HUD 的 P50/P95 最终应显示 `total` 还是 `Pre-render`（专家尚未明确回复）。
- VSync 优化方向需改：新埋点是 `ready_wait 0.1`、`queue peak 1`、`pres_c→pres 24.2`，之前的队列深度假设已证伪。
- 低延迟 `total p95 9.0 ms` 略高于 3–6 ms 目标；`pacer_hold` 数据已补，分组对 p95 影响很小。
- `presentedTime == 0` fallback：VSync 62、低延迟 88 个秒窗口，是否需单独处理。
- 低延迟未来是否上 `MTLSharedEvent` 多槽（专家上一轮问题 2）。
- 主观撕裂：用户已反馈“撕裂感不算明显”；按用户表述记录，日志不可验证。
