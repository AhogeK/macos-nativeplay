# Stage 0 CNN probe: FSRCNNX luma result and HDR corrections

日期：2026-11-30  
关联：`.omp/report/2026-11-30/enhancement-probe-stage0.md`（上一轮 Spatial 报告，保留不改）。  
代码：`Sources/EnhancementProbe/`，`Renderer.swift` 未改动。

## 先修正上一轮的 3 个度量问题

1. **HDR `max nits` 不是 2.48× 的码值变化**：346 nits ≈ PQ `0.640`，857 nits ≈ PQ `0.733`，码值只过冲 `+0.093`；PSNR 41.93 dB 不能说明 HDR 安全。
2. **HDR linear 的 100-nit 标尺已修**：探针此前把 `.hdr` 的 `1.0 = 100 nits` 当成 `1.0 = 10000 nits`，并叠加了 PQ 逆变换指数错误。现在 `pqlinear` 输出 100-nit 线性，`linearpq` 先 `/100` 再编码；HDR linear Spatial 的 max 从 `~9953` 降到 `491 nits`，但仍比 Catmull 的 `344 nits` 高 **+42%**，不满足 ±5%。
3. **PSNR vs Catmull 已降级为诊断值**：它奖励“更像模糊基线”，不能作为 CNN 画质判据。后续只看 400% 裁切、`motion` 帧间闪烁、HDR 峰值/灰阶。

## 本轮实现了什么

- 复用历史 `f1413e5` 之前的 `NeuralUpscaler`、`FSRCNNX Fast/HQ` 权重；在 `EnhancementProbe` 内跑 **Luma-only 2×** 网络，输出 3840×2160。
- 网络输出与原 Y/C 经新 `lumacnn` shader 合并：
  - 3×3 输入邻域 min/max 软钳位（Anti-Ringing Clamp）；
  - `strength` 可调（默认 0.75；本轮另跑 1.0）；
  - 色度仍走原线性采样，不经过网络。
- **Renderer 零改动**；CNN 只存在于探针。

## 结果（M2 Max）

### SDR 4K，12 帧（stride 10）

| arm | 中位 GPU | p95 GPU | 梯度 |
|---|---:|---:|---:|
| Catmull | **1.17 ms** | 1.66 ms | 0.01165 |
| Spatial | 2.45 ms | 3.46 ms | 0.01393 |
| FSRCNNX HQ luma | 6.11 ms | 7.55 ms | 0.01210 |

- CNN **超过 4.5 ms 中位 / 6.0 ms p95 门禁**。
- 400% 裁切（左 Catmull / 中 Spatial / 右 CNN）肉眼几乎一致；HUD 小字没有更紧实，CNN 没有明显纹理重建。
- FSRCNNX Fast luma 单帧 6.09 ms，同样不达标。

### HDR 4K，1 帧

| arm | GPU | max nits | 相对 Catmull |
|---|---:|---:|---:|
| Catmull | 1.16 ms | 344 | — |
| Spatial linear `.hdr` | 3.86 ms | 491 | +42% |
| FSRCNNX HQ luma | 6.12 ms | 291 | -15% |

- CNN 的 max nits **低于 ±5% 门禁**（291 vs 344）。
- Spatial 修正标尺后仍高光过冲；HDR Spatial 继续停用。
- HDR Catmull 仍是唯一稳定基线。

## 结论

1. **FSRCNNX luma 本轮未晋级**：速度 6.11/7.55 ms，超门禁；画质裁切无可辨细节增益；HDR 峰值 -15%。
2. **Spatial 不进 Renderer**；HDR Spatial 不进 Renderer。
3. **不要用 PSNR vs Catmull 选模型**；本轮数值只作为诊断。
4. ArtCNN C4F16/C4F32 权重不在仓库历史里，本轮未测；在 FSRCNNX 已不达标的前提下，不应先接 Renderer。
5. 若继续，下一步只能是 **网络级优化/更轻结构**（例如更小通道、跳过低收益层）或 **ArtCNN 权重实测**；必须先满足 4.5/6.0 ms 和 HDR ±5%，否则不进入主渲染管线。

## 复现

```bash
swift build -c release --product EnhancementProbe

# SDR 4K 12 帧，CNN + Catmull + Spatial
.build/release/EnhancementProbe \
  --input ~/Movies/PS5Enhancement/sdr \
  --output /tmp/probe-cnn-hq12 \
  --scale 2 --limit 12 --stride 10 --png-every 0 --strength 1.0

# SDR 4K 单帧带 PNG（裁切对比）
.build/release/EnhancementProbe \
  --input ~/Movies/PS5Enhancement/sdr \
  --output /tmp/probe-cnn-hq-png \
  --scale 2 --limit 1 --stride 1 --png-every 1 --strength 1.0

# HDR：linear Spatial 100-nit 校验
.build/release/EnhancementProbe \
  --input ~/Movies/PS5Enhancement/hdr10 \
  --output /tmp/probe-hdr-linear-fixed2 \
  --scale 2 --limit 1 --stride 1 --png-every 0 --spatial-hdr-linear
```
