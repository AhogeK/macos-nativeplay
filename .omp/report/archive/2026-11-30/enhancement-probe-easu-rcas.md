# EASU + Luma RCAS：探针门禁结果

日期：2026-11-30  
代码：`Sources/EnhancementProbe/`、`Sources/RenderShaders/RenderShaderSource.swift`；`Renderer` 未接入。  
前序：`enhancement-probe-stage0.md`、`enhancement-probe-cnn-first.md`、`enhancement-probe-source-peak-rcas.md`。

## 实现

- **Catmull clamp**：Catmull 16-tap 后，用已读取的最近 2×2 源像素 luma min/max 钳位。
- **EASU**：FSR1 EASU 12-tap，简化分析分支，输入 Y/C，直接输出目标分辨率 RGB；保留中心 2×2 的 min/max 钳位。
- **Luma RCAS**：EASU 输出后单独一 pass，5-tap 极值钳位；HDR 只衰减正向提亮 (`PQ > 0.48` 渐弱)，保留压暗增量；色度不动，ΔY 等量加到 RGB。
- 输出倍率：`1.333×` 固定为 **2560×1440**，`2.0×` 为 **3840×2160**。

## SDR 结果

| 输出 | arm | 中位 | p95 | 梯度 |
|---|---|---:|---:|---:|
| 2560×1440 | Catmull | 0.53 ms | 0.53 ms | 0.01623 |
| 2560×1440 | EASU | 0.66 ms | 1.44 ms | 0.01609 |
| 2560×1440 | **EASU+RCAS** | **0.88 ms** | 1.66 ms | **0.01786** |
| 3840×2160 | Catmull | 1.16 ms | 1.64 ms | 0.01165 |
| 3840×2160 | EASU | 1.44 ms | 1.98 ms | 0.01148 |
| 3840×2160 | **EASU+RCAS** | **1.90 ms** | **2.45 ms** | **0.01249** |
| 3840×2160 | RCAS only | 0.47 ms | 1.24 ms | 0.01264 |
| 3840×2160 | CNN Fast | 5.52 ms | 6.97 ms | 0.01225 |

- **1440p**：EASU+RCAS 中位 `0.88 ms`，满足 `≤1.0 ms`。
- **2160p**：EASU+RCAS 中位 `1.90 ms`、p95 `2.45 ms`，满足 `≤2.0 / ≤2.8 ms`。
- 400% 裁切：右侧 EASU+RCAS 在树线、建筑边缘、HUD 小字上比 Catmull 更紧实，未见明显黑晕/白边；EASU 单独更平滑，锐度主要来自后续 RCAS。

## HDR 结果（1 帧，4K）

| arm | max nits | 相对源 312 |
|---|---:|---:|
| 原始 1080p RGB | 312.0 | 基准 |
| Catmull（未钳位） | 344.5 | +10.4% |
| Catmull clamp | 298.9 | -4.2% |
| EASU | 306.3 | **-1.8%** |
| **EASU+RCAS** | **306.3** | **-1.8%** |
| RCAS on Catmull clamp | 298.9 | -4.2% |
| CNN Fast | 370.6 | +18.8% |

**EASU+RCAS 的 306.3 nits 落在 306–318 的 ±2% 区间内**；Catmull clamp 因为 2×2 硬钳位偏低，反而没过。高光云层没有出现死白截断（目测）。

## 动态稳定性

`motion` 已跑 12 帧采样，EASU+RCAS 耗时与 SDR 一致；但**尚未做 120 帧连续横移的闪烁量化**，也没有逐帧 shimmer 指标。  
因此动态门禁**未完成**，不能声称四项全过。

## 结论

1. **EASU+RCAS 是当前唯一同时满足 SDR 速度、HDR 峰值和静态观感的 arm。**
2. **Catmull clamp** 峰值过低（298.9），不能替代 EASU 作为 HDR 基线。
3. **CNN Fast/HQ** 仍不达标，正式留在探针。
4. **没有接入 `Renderer`**：动态门禁未完成；`SettingsPanel` 也未改。

## 下一步

- 用 `motion` 120 帧跑 EASU+RCAS，并输出帧间高频差/闪烁指标；确认无 shimmer 后再接 `Renderer.preRender`。
- 接入时保持 `Off (Catmull)` / `Crisp (EASU+RCAS)` 和 `1440p` / `2160p` 两档；`ReadyTexturePool` 固定 `2560×1440` / `3840×2160`。
- HDR 仍以原始 1080p `312.0 nits` 为基准，EASU+RCAS 的 306.3 为当前合法值。

## 复现

```bash
swift build -c release --product EnhancementProbe
.build/release/EnhancementProbe --input ~/Movies/PS5Enhancement/sdr \
  --output /tmp/probe-final4k --scale 2 --limit 12 --stride 10 --png-every 0 --cnn fast
.build/release/EnhancementProbe --input ~/Movies/PS5Enhancement/sdr \
  --output /tmp/probe-final1440 --scale 1.333 --limit 12 --stride 10 --png-every 0 --cnn fast
.build/release/EnhancementProbe --input ~/Movies/PS5Enhancement/hdr10 \
  --output /tmp/probe-easu-hdr --scale 2 --limit 1 --stride 1 --png-every 1 --cnn fast
```
