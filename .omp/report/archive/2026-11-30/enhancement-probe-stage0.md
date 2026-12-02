# Stage 0 EnhancementProbe: first SDR/HDR measurements

日期：2026-11-30  
输入：`~/Movies/PS5Enhancement/{sdr,hdr10,motion}`，各 120 帧，1920×1080 原生流。  
探针：`Sources/EnhancementProbe/main.swift`，共享 shader `Sources/RenderShaders/RenderShaderSource.swift`。

## 采集确认

| 目录 | 格式 | 帧数 | 单帧 |
|---|---|---:|---:|
| `sdr` | 8-bit `420v`，Rec.709 | 120 | 3.11 MB |
| `hdr10` | 10-bit `x420`，Rec.2020 + PQ | 120 | 6.22 MB |
| `motion` | 8-bit `420v`，Rec.709 | 120 | 3.11 MB |

`hdr10/meta.json` 的 `transfer` 是 `SMPTE_ST_2084_PQ`，`pixelFormat` 是 `x420`，说明 HDR 原始流已经拿到，不是屏幕录制的 SDR 代理。

## 探针做了什么

- 直接读原始 `frame-%03d.yuv`，按 `meta.json` 的 Y/C stride 创建 `.r8/.rg8` 或 `.r16/.rg16` 纹理。
- 两个 arm 都从同一张 YUV 经 `fmain` 转成 1080p RGBA16F：
  - `catmull`：现有 16-tap Catmull-Rom，输出到 1440p/2160p。
  - `spatial`：`MTLFXSpatialScaler`，输出 private texture；探针再 blit/转换到 shared 读回。**计时只包含 scaler 本身**，不含探针读回。
- 指标：GPU 时间、相对 Catmull 的 PSNR、梯度能量、SDR 编码值 / HDR PQ 转 nits 的 p99、max。
- PNG 预览：SDR 直接输出；HDR 先 PQ→linear、简单 tone map，仅用于看内容，不作为 HDR 质量判据。

## 结果

### SDR

| 输出 | arm | 中位 GPU | 梯度 | PSNR vs Catmull |
|---|---:|---:|---:|---:|
| 2558×1440 | Catmull | **0.53 ms** | 0.0162 | — |
| 2558×1440 | Spatial | 0.93 ms | 0.0206 | 39.65 dB |
| 3840×2160 | Catmull | **1.15 ms** | 0.0117 | — |
| 3840×2160 | Spatial | 2.13 ms | 0.0139 | 41.34 dB |

Spatial 的梯度能量高约 19–20%，400% 裁切里树枝/树叶边缘略硬，但不是明显的细节恢复；代价是 **+0.4 ms（1440p）/ +1.0 ms（4K）**。在当前 M2 Max 上，`MTLFXSpatialScaler` 比 16-tap Catmull 更贵，和早期“0.75 ms”估计不一致，以实测为准。

### HDR

HDR 用原始 PQ 值直接喂 `.perceptual`：

| 输出 | arm | 中位 GPU | max nits | PSNR |
|---|---:|---:|---:|---:|
| 3840×2160 | Catmull | **1.15 ms** | 346 | — |
| 3840×2160 | Spatial (.perceptual, raw PQ) | 2.27 ms | 857 | 41.93 dB |

Spatial 的平均亮度接近，但 max nits 从 346 抬到 857；这是把 PQ 当成 perceptual 颜色空间的典型高光过冲，**不能作为 HDR 验收结果**。

尝试 `PQ→linear` + `.hdr` 后，探针读回几乎全是 ~9950 nits；说明当前对 `.hdr` 的输入/输出范围理解还不正确，**HDR Spatial 暂停**，不进入 Renderer。

## 结论

1. **SDR Catmull 仍是低延迟主线**：1440p 0.53 ms、4K 1.15 ms，低于 5–6 ms 预算。
2. **Spatial 不是当前的性能/质量双赢**：1440p +0.4 ms、4K +1.0 ms，质量提升有限；若做“质量优先”可选 arm，只能在 1440p 试，不能替代 Catmull。
3. **HDR Spatial 暂时不可用**：raw PQ `.perceptual` 高光过冲；linear `.hdr` 范围/读回还未跑通。HDR Catmull 基线正常。
4. 下一步优先级应转向 **shader-CNN luma** 或 **更轻的 edge-aware 方案**，而不是继续给 Spatial 加复杂度；Temporal 需要 motion vector/depth，仍属后一阶段。

## 复现

```bash
# 1440p SDR，12 帧
swift build -c release --product EnhancementProbe
.build/release/EnhancementProbe \
  --input ~/Movies/PS5Enhancement/sdr \
  --output /tmp/probe-sdr12-1440 \
  --scale 1.333 --limit 12 --stride 10 --png-every 12

# 4K SDR，12 帧；不写 PNG
.build/release/EnhancementProbe \
  --input ~/Movies/PS5Enhancement/sdr \
  --output /tmp/probe-sdr4k \
  --scale 2 --limit 12 --stride 10 --png-every 0

# 4K HDR，raw PQ + perceptual
.build/release/EnhancementProbe \
  --input ~/Movies/PS5Enhancement/hdr10 \
  --output /tmp/probe-hdr12 \
  --scale 2 --limit 12 --stride 10 --png-every 0
```

## 待决

- 是否接受 SDR Spatial 作为“质量优先”可选 arm（+0.4 ms @1440p）？
- 是否先用 HDR Catmull 做 HDR 基线，Spatial 延后？
- 下一臂优先做 `shader-cnn-luma`（FSRCNNX/ArtCNN）还是轻量 edge-aware？
