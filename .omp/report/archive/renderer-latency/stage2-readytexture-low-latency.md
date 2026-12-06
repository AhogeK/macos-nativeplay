# Stage 2 落地：readyTexture 预渲染 + 低延迟模式（本地片源结果）

日期：2026-11-29  
环境：三屏在线；内置 XDR 2056×1329@2x，120 Hz；原生全屏 2056×1290；本地 1080p60 HEVC 片段，10 秒。  
说明：本轮只验证本地片源；真机 PS5 60 秒双模式验收仍未做。

## 1. 结论

1. **默认 VSync 模式**：`qwait` 从 6.7–7.3 ms 降到 **0.0 ms**；`total` 30.8 → **27.5 ms**；`present gap 16.7/16.7`；`queue peak 1`；60 fps。21 ms 的 present 等待仍在，这是 Direct + VSync 的地板，和预期一致。
2. **低延迟模式**（`displaySyncEnabled = false`）：`qwait 0.0`，`gpu→pres 0.1/0.4 ms`，`total 3.5/4.6 ms`，`shown 60 fps, skipped 0`，`queue peak 1`。达到专家给的 3–6 ms 数据门禁。
3. 低延迟模式的 `present gap` p95 偶尔到 20.9 ms（多数 16.8），不是每帧；真机需要确认是否来自本地 AVPlayer 的帧到达抖动。
4. **ready 环当前是 1 槽，不是 2–3 槽**：3 槽 + 同一条 `MTLCommandQueue` 时，present blit 会排在后续 2–3 个 pre-render 之后，`total` 反而涨到 35 ms；独立 present 队列 + `waitUntilCompleted` 又会死锁。1 槽 + 同一队列 + 完成回调归还槽位是当前稳定解。等 MetalFX 的 GPU 成本上来，再用 `MTLSharedEvent` 做 2–3 槽跨队列同步。
5. 默认和低延迟共用一个 `ReadyTexturePool`（1 槽）和 `preRender` 路径；低延迟开关默认关闭，设置面板 “Latency → Low latency (tearing)”。

## 2. 本地实测

### 2.1 默认 VSync（无撕裂）

```text
native 1080p60 SDR clean · Catmull-Rom | 1920x1080 -> 4112x2580
in 60, shown 60, skipped 0 | GPU 1.9 ms | queue peak 1
present gap 16.7/16.7
stage0 qwait 0.0/0.0 cb-lag 0.5 enc 0.2 gpu 0.3/0.5
       gpu→pres 23.3/23.9 c→pres 27.2 lead 16.7 total 27.5/28.0 zero 0
```

注意：这里的 `gpu→pres` 是 **present blit 的 GPU 结束**到 presented，不是旧基线的整帧 GPU 结束；旧基线 21 ms 和现在的 23.4 ms 不可直接比较，比较看 `total`（30.8 → 27.5）和 `present gap`。

### 2.2 低延迟（sync-off）

```text
in 60, shown 60, skipped 0 | GPU 2.4 ms | queue peak 1
present gap 16.8/20.9
stage0 qwait 0.0/0.0 cb-lag 0.5 enc 0.2 gpu 0.4/0.7
       gpu→pres 0.1/0.4 c→pres 3.3/3.8 lead 3.2/3.7 total 3.5/4.6 zero 0
```

`total` 的 p50/p95 分别是 3.5/4.6 ms；`lead` 不再是 vsync 目标，而是 `presentedTime - 本帧提交时刻`，仅用于对账。

## 3. 实现要点

- `Sources/FramePlanning/ReadySlotRing.swift`：纯逻辑的槽位/代际管理；窗口尺寸变化时 `rebuild()` 使旧槽失效，晚到的归还不会污染新环。
- `Sources/PS5Stream/ReadyTexturePool.swift`：output-size `.rgba16Float` 纹理；`ensure(width:height:format:)` 几何变化重建；`borrow/giveBack` 线程安全。
- `Renderer.preRender`：解码后立即在 `preRenderQueue` 做 cleaner + YCbCr→RGB（1080p 中间）+ Catmull-Rom 到 readyTexture；不再触碰 drawable。
- `Renderer.presentReady`：显示拍只做 `blit` readyTexture → drawable，然后 `present/commit`；present 完成后归还槽位并唤醒 pre-render。
- `Renderer.presentReadyLoop`：低延迟专用串行队列，`nextDrawable` 不在 VideoToolbox 回调线程；`LowLatencyPacer` 10 ms 阈值、8.3 ms 暂留防 Wi-Fi 成对突发。
- `SettingsPanel`：低延迟开关；切换时 `setLowLatency` 重置 gate/nativeDrain/pending/ready/pacer。
- 删除 `PS5STREAM_CLEAR_PASS` / `METAL_LINK` / `PIXEL_FORMAT` / `DRAWABLES` 诊断分支。

## 4. 需要专家确认

1. 1 槽 ready 环作为当前基线是否可接受？它的 `total` p95 4.6 ms 已达标；2 槽 + `MTLSharedEvent` 可以在 MetalFX 前再上，代价是同步复杂度。
2. 低延迟 `present gap` p95 20.9 ms 是否需要继续压？目前 p50 16.8，偶尔 20.9；本地片源可能有 AVPlayer 抖动，真机 60 秒更有说服力。
3. 默认 VSync 的 `total` 27.5 ms（21 ms present 地板 + 1.9 ms GPU + 编码）是否符合预期；是否还需要在默认模式做别的优化。
4. 真机验收：默认/低延迟各 60 秒，重点看 `qwait` p95、`present gap`、`gpu→pres`、`total`，以及 3D 横移的撕裂主观感受。

## 5. 下一步

- 用户真机 PS5 60 秒双模式验收（有线 `en5`、原生全屏 1080p60）。
- 若低延迟 p95 仍高，考虑 2 槽 + `MTLSharedEvent`，或把 present 队列与 pre-render 队列分离但用事件同步；不要再用 `waitUntilCompleted`（已验证会死锁）。
- 默认模式保持 vsync、无撕裂；低延迟默认关闭，作为玩家选项。
