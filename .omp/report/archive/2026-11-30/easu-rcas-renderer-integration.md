# EASU + luma RCAS：动态门禁与 Renderer 接入报告

日期：2026-11-30 · 状态：已接入，待真机 PS5/XDR 封板冒烟

> 已被 `.omp/report/2026-11-30/easu-rcas-blur-fix.md` 取代：该文修正了二次缩放、RCAS 参数方向和 HDR 阈值；本文保留为接入阶段记录。

## 1. 结论

`EASU + Luma RCAS` 已正式接入 `Renderer`，默认 `Crisp`、默认目标 `2160p (4K)`；`Off` 保持原来的 Catmull-Rom 路径不变。接入后本地 SDR/HDR 合成片均已验证 60 fps、GPU 约 **2.1–2.8 ms**、`queue peak 1`，没有 decode/present 失败。

动态门禁结果：`motion` 120 帧，119 个帧间高通差样本，**ratio mean 1.19**（min 1.06，max 1.34）。没有出现数倍级异常高频跳变；`Renderer` 使用探针验证时的 RCAS `sharpness = 0.2`，没有改成未经复测的 1.0。

## 2. 动态门禁

探针新增 `--temporal`：

- 对输出 RGB 的亮度做 4 邻域拉普拉斯，按 4 像素步长采样；
- 对相邻两帧的拉普拉斯图求 `mean(|Δ²Y_t − Δ²Y_{t−1}|)`；
- 分别对 Catmull 与 EASU+RCAS 计算，输出 `crisp/catmull` 比值；
- 原始序列：`~/Movies/PS5Enhancement/motion`（120 帧、1920×1080）。

结果写入 `/tmp/probe-temporal/temporal.json`：

```json
{"n":119,"mean":1.1919,"min":1.0558,"max":1.3446}
```

这条门禁只排除了“动态高频跳变达到数倍”的异常；**没有替代 120 帧左右分屏肉眼复核**。若真机平移镜头出现草/斜边闪烁，按同一 shader 参数把 `sharpness` 从 `0.2` 降到 `0.15`/`0.10` 并复测，不需要改架构。

## 3. Renderer 接入

### 3.1 管线

- `Off`：`fmain`（解码平面 → 1080p RGBA16F）→ `pfrag` Catmull-Rom → ready slot；与旧路径一致。
- `Crisp`：`easu`（直接从解码后的 luma/chroma → 目标尺寸 RGBA16F）→ `rcas`（目标尺寸 → ready slot）。

Crisp 没有走“先 `fmain` 再做 EASU”的 1080p RGB 中间态，原因是：

- 探针验证的 EASU 着色器本来就是直接读 luma/chroma；直接复用同一条已验证路径，避免新增一个未测的 RGB EASU 变体；
- 省掉一次 1080p RGB pass（约 0.4 ms）和一张 1080p 中间纹理；
- HDR 的 PQ/Rec.2020 矩阵仍在 EASU 的 `Uniforms` 中完成，输出仍是 PQ RGB，色彩契约没有变化。

两个 pass 编码在同一条 `MTLCommandBuffer` 中，`preRenderInFlight` 计数不增加；`easuTexture` 是目标尺寸私有纹理，只在目标尺寸变化/关闭 Crisp 时释放，不逐帧分配。

### 3.2 尺寸与呈现

- `TargetResolution.p1440 = 2560×1440`，`p2160 = 3840×2160`。
- `ReadyTexturePool` 按目标尺寸重建 2 张 ready 纹理；`preRender` 使用目标尺寸，不再强制等于 drawable。
- `presentReady` 不再要求 drawable 尺寸等于 ready 尺寸；它按 `ready.out` 的宽高比在 drawable 内做 aspect-fit，黑边由 clear 填充，避免 16:9 目标被拉到 XDR 的 4112×2658 有效区。
- `copyfrag` 从 `filter::nearest` 改为 `filter::linear`，覆盖 4K/1440p 到 XDR 的轻微适配缩放。

### 3.3 热切换

`setUpscaling` / `setTargetResolution`：

1. 写入 `UserDefaults`；
2. `resetPipelineState()`：递增 `settingsGeneration`，清空 `pending`/`ready`，归还 ready slot，重置 presentation gate、native drain、pacer；
3. 置空 `easuTexture`，下次按新目标尺寸重建；
4. 唤醒 pre-render/present。


本地用临时自动化（已删除，不留在产品代码）按 `Off → 1440p → 4K + Crisp` 顺序调用同一组 setter，16 s 内完成三次切换：每次切换后都继续 60 fps，`queue peak 1`，`zero 0`，GPU 1.79–2.53 ms，没有 fail/crash。该测试覆盖了 generation/清队列/纹理重建路径；没有覆盖设置面板的真实鼠标点击和切换瞬间的肉眼闪烁。

`startPreRenderLoop` 在取帧时记录 generation；pre-render 完成后若 generation 已变化，释放 slot、丢弃该帧，不追加到 `ready`，避免旧尺寸帧被新管线呈现。

### 3.4 UI / HUD

`SettingsPanel` 新增：

- `Upscale`: `Off (Catmull)` / `Crisp (EASU + RCAS)`
- `Target`: `1440p (1.33×)` / `2160p (2.0×)`

HUD 的 `future` 行显示 `Latency: … · Upscale: EASU+RCAS 4K`；stream 行仍是 `1080p60 · HDR10/SDR`。窗口统计行包含 `EASU+RCAS 4K` 或 `Catmull-Rom`。

## 4. 本地验证

环境：内置 XDR，drawable `4112×2658`，120 Hz 面板；本地 HEVC 1080p60 合成片，低延迟默认开启。

| 模式 | 输出 | GPU | shown | queue peak | zero |
|---|---|---:|---:|---:|---:|
| Crisp 4K SDR | 3840×2160 | 2.06–2.65 ms | 60 | 1 | 0（偶发 1） |
| Crisp 4K HDR 合成片 | 3840×2160 | 2.22–2.81 ms | 60 | 1 | 0（偶发 1） |
| Crisp 1440p SDR | 2560×1440 | 1.70–1.81 ms | 60 | 1 | 0 |
| Off Catmull | 4112×2658 | 1.72–2.08 ms | 60 | 1 | 0 |

典型日志：

```text
native 1080p60 SDR clean · EASU+RCAS 4K | 1920x1080 -> 3840x2160 | in 60 fps, shown 60 fps, skipped 0 | GPU 2.52 ms | latency p50 3 ms p95 4 ms | queue peak 1 ... zero 0
native 1080p60 HDR10 clean · EASU+RCAS 4K | 1920x1080 -> 3840x2160 | in 60 fps, shown 60 fps | GPU 2.50 ms | ... zero 0
native 1080p60 SDR clean · EASU+RCAS 1440p | 1920x1080 -> 2560x1440 | ... GPU 1.70 ms
native 1080p60 SDR clean · Catmull-Rom | 1920x1080 -> 4112x2658 | ... GPU 1.72 ms
```

HDR 本地测试的局限：`Sources/PS5Stream/main.swift:100` 的 `FileSource` 强制请求 `420v` 8-bit，虽然色彩附件是 PQ/Rec.2020，实际走的是 **8-bit HDR 输入**，不是 PS5 真机的 `x420` 10-bit。因此它只能证明 EASU/RCAS/EDR 管线可跑，不能替代 `x420` 10-bit 真机冒烟。

## 4.1 独立复核收口

- P2：`Off` 帧在窗口/全屏几何变化后可能带着旧 letterbox 被重新适配；现在 `presentReady` 按 `ReadyFrame.crisp` 丢弃尺寸已不匹配的 `Off` 帧，Crisp 仍可跨任意 drawable 尺寸呈现。
- P2：`HUDView.update` 丢失了 `graph.values = metrics.frameTimes`，帧时间曲线会一直为空；已恢复。
- P3：Upscale 为 `Off` 时切换 Target 不再清空 `pending`/`ready`（此时输出尺寸不变，重置只会丢一帧）；切到 Crisp 时由 `setUpscaling` 统一重置。
- `V` 解码帧 dump 快捷键恢复；`sharpness` 与探针一致为 `0.2`。

## 5. 验证命令与结果

```bash
swift build
swift test --filter FramePlanningTests   # 17 tests / 4 suites passed
Tools/make-app.sh                        # build 43
```

`swift build` 通过；17 个 FramePlanning 测试通过；app bundle 构建并签名成功。

## 6. 尚未覆盖

1. **真实 PS5 的 XDR HDR10 + 低延迟 + Crisp 4K**：需要真机 5 分钟冒烟，确认 `shown 60`、`queue peak 1`、`zero 0`、GPU 2.2–2.6 ms、无高光过冲/黑边渗色。
2. **面板热切换**：setter/generation 路径已用临时自动化验证；真实面板点击、切换瞬间零闪烁与内存曲线仍需在 XDR 上确认。
3. **120 帧肉眼复核**：只有量化时域指标，没有合成左右分屏视频逐帧看草/斜边。
4. **4K 目标长跑内存**：XDR drawable 3 张 + 2 张 4K ready + 1 张 4K easu + EASU/RCAS 管线，稳态占用比 Catmull 高约 200 MB；MemoryGuard 阈值未改。

## 7. 改动文件

- `Sources/PS5Stream/Renderer.swift`
- `Sources/PS5Stream/SettingsPanel.swift`
- `Sources/PS5Stream/HUDView.swift`
- `Sources/RenderShaders/RenderShaderSource.swift`
- `Sources/EnhancementProbe/main.swift`（temporal 指标）
- `.omp/report/index.md`
