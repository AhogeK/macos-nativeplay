# HDR10 Stage 1 实机验证：x420 + PQ/Rec.2020 + EDR

日期：2026-11-30  
范围：Stage 1 最小 PQ 直通在真实 PS5 会话上的功能验证。只记录观测与实现状态，不做 HDR 校准/色调映射调参。

## 1. 结论

Stage 1 功能目标已经达到：

- 真实 PS5 会话确认 HDR10 请求生效，解码输出为 10-bit `x420`，颜色元数据为 `ITU_R_2020` + `SMPTE_ST_2084_PQ`。
- `CAMetalLayer` 进入 EDR；用户确认画面不再发灰，HUD 显示 `HDR10`。
- 1080p60、低延迟模式下持续约 6 分钟：decode errors 0、lost 0、queue peak 1、per-second fallback `zero 0`。
- 当前剩下的问题不是 HDR 握手或 10-bit 解码，而是 HDR 元数据/重采样/清洗策略是否需要校准。

## 2. 实机证据

### 2.1 会话与格式

```text
stream: connecting to 192.168.5.224 (1920x1080@60 requested, 100000 kbps, HDR10 requested), DualSense features
decoder: HEVC 1920x1080
decoder: format primaries ITU_R_2020 transfer SMPTE_ST_2084_PQ matrix ITU_R_2020
decoder: first frame 1920x1080 format 'x420' transfer SMPTE_ST_2084_PQ primaries ITU_R_2020 matrix ITU_R_2020 mastering false contentLight false
render: HDR EDR on
```

- 输出尺寸：`4112x2580`（XDR 屏幕，2× backing）。
- 同一会话随后持续输出 `native 1080p60 HDR10 · Catmull-Rom`，没有回到 SDR 或 8-bit `420v`。
- 开始时 PS5 曾返回两次 `Remote is already in use`，属于主机端会话占用；第三次 request 成功，不是 HDR 路径问题。

### 2.2 运行指标

会话约 03:20:35–03:27，统计行 358 条，其中 317 条窗口可见（`shown > 0`）。

| 指标 | 观测 |
|---|---|
| 输入/输出 | 1920×1080@60 → 4112×2580 |
| `shown` FPS | 59–62，绝大多数 60 |
| GPU | 1.2–1.5 ms |
| decode | 3–9 ms |
| `gpu→pres` p50/p95 | 约 5.0 / 5.6–10.6 ms（低延迟段落） |
| `total` p50/p95 | 约 7.3 / 7.9–13.4 ms（03:20–03:24） |
| queue peak | 1 |
| `zero` | 0（每秒所有统计行） |
| decode errors / lost | 0 / 0 |
| pipeline | callbacks 19,864，out 19,862，lost 0，errors 0 |

03:25 的一段 `shown 0` 是用户切到终端/窗口被遮挡；03:26 恢复后立刻回到 `shown 59–60 fps`。这不是播放冻结。

### 2.3 停顿诊断

期间产生 10 个 `stage0: dumped stall trace`，最后一个 trace 包含：

```text
present gap 27.5 ms
present gap 25.2 ms
present gap 30.8 ms
present gap 26.4 ms
...
present gap 16128.0 ms
```

最后一条 16.1 s 的 present gap 对应窗口被遮挡/切换 Space 的期间，不是解码或 GPU 停顿；其余 25–31 ms 是窗口可见性变化附近的短暂 present gap。没有 decode error，也没有需要会话重建的 `-12909` storm。该现象仍应按“遮挡期 presentation”处理，而不是当作 HDR 回归。

## 3. 实现摘要

- `Sources/PS5Stream/HEVCDecoder.swift`
  - `hdrEnabled` 为 true 时请求 `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange`；SDR 仍使用 8-bit `420v`。
- `Sources/PS5Stream/StreamClient.swift`
  - 启动前设置 `decoder.hdrEnabled = hdr`，并继续把 `cfg.hdr` 传给 chiaki。
- `Sources/PS5Stream/Renderer.swift`
  - `FrameInfo` 增加 `isTenBit`、`isHDR`；`describe` 接受 8-bit/10-bit video/full 四种格式。
  - 10-bit 使用 `.r16Unorm` / `.rg16Unorm`，采样缩放 `65535/65472`，按 video range 做 Y/C 偏移与 876/896 分母缩放。
  - `fmain` 在 PQ 感知域做 BT.2020 YCbCr→RGB，不手动 EOTF；10-bit 时跳过 `ArtifactCleaner`。
  - 检测到 `SMPTE_ST_2084_PQ` 时设置 `wantsExtendedDynamicRangeContent`、`CGColorSpace.itur_2100_PQ`、`CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000, opticalOutputScale: 10000)`；回到 SDR 时撤销。
- `Sources/PS5Stream/HUDView.swift` / `Renderer.swift`
  - HUD 的 `Stream ...` 行和窗口 mode 从硬编码 `SDR` 改为真实 `HDR10`/`SDR`。

## 4. 请专家判断

1. **EDR 元数据**：PS5 的 `mastering false`、`contentLight false`，没有 mastering display / MaxCLL / MaxFALL。当前固定 `hdr10(maxLuminance: 1000, opticalOutputScale: 10000)` 是否合适？在没有内容元数据时，应该继续用 1000 nit 容器，还是改成 4000 nit/系统默认映射？这里的目标是“PQ 直通，不额外做 tone mapping”，不应由我们猜一个峰值亮度。
2. **PQ 域 Catmull-Rom**：1080p→4K 在 PQ 编码域重采样，是否会在高光边缘产生 ringing/过冲？是否需要在线性光域重采样，或只对 HDR 使用更保守的滤波器？
3. **10-bit 清洗**：HDR 路径跳过 `ArtifactCleaner`，目前没有 deband/cleanup。10-bit 下是否仍需要独立的高精度 deband，还是保持直通更安全？
4. **10-bit range 公式**：当前按 video range 处理 `x420`（Y 64–940、C 64–960，分母 876/896，P010 高 6 位左对齐），并让矩阵把 offset 一并缩放。请确认这与 VideoToolbox `420YpCbCr10BiPlanarVideoRange` 的实际布局一致。
5. **SDR 回归**：HDR 改动只在 `hdrEnabled`/PQ 分支生效，但尚未在同一构建上跑一次 SDR 实机确认 `420v`、sRGB、cleaner 和 60 fps。是否需要在进入 HDR 校准前先补这个回归？

## 5. 建议的下一步

功能上 Stage 1 可以关闭；下一步优先做 HDR 校准而不是继续改主路径：

- 用本地 HDR10 PQ ramp/greyscale 测试片验证 0–1000/4000 nit 的映射与高光裁剪；
- 在同一构建上补 SDR 回归；
- 再进入 MetalFX spatial scaler。

在专家回答第 1、2 条之前，不建议继续调整 EDR 峰值亮度或 HDR 重采样算法，否则会把“直通是否正确”和“色调映射偏好”混在一起。
