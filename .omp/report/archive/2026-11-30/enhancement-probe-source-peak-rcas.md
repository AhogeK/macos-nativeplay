# Stage 0 修正：源峰值、RCAS、Fast/HQ 真相

日期：2026-11-30  
关联：`enhancement-probe-stage0.md`、`enhancement-probe-cnn-first.md`（均已发出，不改）。  
本轮只动探针；`Renderer` 行为未变。

## 1. 三个异常点的核查结果

### 1.1 Fast 与 HQ 之前都是 ~6.1 ms：preset 没有真正切换

上一轮探针的 `NeuralUpscaler` 初始化写死为 `fsrcnnxFast`，所以所谓 “HQ 6.11 ms” 实际仍是 Fast 权重。现在加了 `--cnn fast|hq` 并在初始化时选择网络：

| preset | 4K 单帧 | 说明 |
|---|---:|---|
| Fast (8ch) | **6.10 ms** | texture fallback |
| HQ (16ch) | **15.5–16.6 ms** | 仍未走打包后的 buffer/matrix 路径，明显是 texture fallback |

因此不能再说“8 通道和 16 通道耗时相同”；真实情况是 **HQ 在未优化路径上更慢**。要得到专家预期的 `2–3 ms`，必须先把 HQ 的 `half4`/buffer 路径真正跑通，当前探针没有做到。

### 1.2 原始 1080p 的 HDR 峰值是 312 nits，不是 344

新增读取 **缩放前 1080p RGB 转换** 后的峰值：

| 来源 | max nits |
|---|---:|
| 原始 1080p RGB | **312.0** |
| Catmull 4K | 344.5 (+10.4%) |
| RCAS 4K | 454.8 (+45.8%) |
| CNN Fast 4K | 370.6 (+18.8%) |
| Spatial 4K | 864.0 (+177%) |

这证明 **Catmull 自己就过冲了约 10%**，不能把 `344 nits` 当作 HDR 真值。按“相对原始 1080p ±2%”的门禁，**当前没有任何 arm 通过**，包括 Catmull。HDR 基线本身需要局部/软钳位，而不是拿 Catmull max 当参考。

### 1.3 裁切仍无“明显细节恢复”

- FSRCNNX 在 400% 裁切上没有明显纹理重建；硬 3×3 clamp 改成 **soft 0.5 + residual + 高光衰减** 后，SDR 梯度仍只从 `0.01165` 到 `0.01225`。
- 这符合历史 FSRCNNX 的保守 L1/L2 定位，也说明当前网络没有能力补出“类 DLSS”微纹理。

## 2. RCAS 臂（新）

在 Catmull 输出上追加 **Luma RCAS**（FSR RCAS 的 5-tap 版本）：

- 只改亮度，RGB 保留色度；
- 高 PQ 区域做衰减；
- 单帧 GPU **0.47 ms**。

### SDR 4K，12 帧

| arm | 中位 | p95 | 梯度 |
|---|---:|---:|---:|
| Catmull | 1.16 ms | 1.92 ms | 0.01165 |
| RCAS | **0.47 ms** | 0.84 ms | **0.01353** |
| Spatial | 2.11 ms | 2.85 ms | 0.01393 |
| CNN Fast | 6.10 ms | 6.89 ms | 0.01225 |

RCAS 在 SDR 上 **0.47 ms、梯度 +16%**，400% 裁切能看出对比度和边缘更紧，云层/树线没有明显黑边；这是目前唯一在速度上明显有优势的增强臂。

### HDR

RCAS 的 max 是 **455 nits**，相对源 312 仍 +46%；HDR 峰值保护未通过。原因不是 RCAS 单独造成的，Catmull 本身已经 +10%，RCAS 又把局部对比拉高。**HDR RCAS 需要局部源域 clamp 后才能重测**。

## 3. EASU 状态

本轮实现的是 **Catmull + Luma RCAS**，还没有接 FSR1 EASU 的 12-tap 方向性核。  
因此不能把当前 RCAS 数据说成 “EASU+RCAS 已通过”；下一步需要在 RCAS 之前加 EASU，重跑同一组 400% 裁切和运动序列。

## 4. 当前结论

1. **Fast/HQ 异常已解释**：此前 preset 没切换；HQ 走未优化路径，15+ ms，不是 6 ms。
2. **HDR 参考已纠正**：原始 1080p 是 312 nits；Catmull/RCAS/CNN 全部超过 ±2%，当前 HDR 安全门禁无人通过。
3. **RCAS 是 SDR 唯一有希望的轻量臂**：0.47 ms，画质有可见提升，但 HDR 需 clamp。
4. **CNN 仍不晋级**：Fast 6.1 ms、HQ 15+ ms，裁切细节不足；`Renderer` 继续锁定 Catmull。
5. ArtCNN 仍未测；在 CNN 主路径未压到 4 ms 前不应继续堆模型。

## 5. 下一步（按优先级）

1. 在探针里加 **HDR 局部源域 clamp**（3×3 源 luma min/max + 高光软限制），重跑 Catmull / RCAS / CNN，确认能否把 312→±2%。
2. 实现 **EASU 12-tap**，与 RCAS 串联，和 Catmull 做 400% + motion 对比。
3. 只有 EASU/RCAS 先过 HDR 与画质门禁，才接 `Renderer.preRender`；CNN 继续留在探针，先解决 HQ 的 `half4` 打包与 4 ms 上限。

## 复现

```bash
swift build -c release --product EnhancementProbe

# SDR 12 帧：Catmull / Spatial / RCAS / CNN Fast
.build/release/EnhancementProbe \
  --input ~/Movies/PS5Enhancement/sdr \
  --output /tmp/probe-final12 \
  --scale 2 --limit 12 --stride 10 --png-every 0 --strength 1.0 --cnn fast

# HDR 源峰值与 RCAS
.build/release/EnhancementProbe \
  --input ~/Movies/PS5Enhancement/hdr10 \
  --output /tmp/probe-source \
  --scale 2 --limit 1 --stride 1 --png-every 0 --strength 1.0 --cnn fast
```
