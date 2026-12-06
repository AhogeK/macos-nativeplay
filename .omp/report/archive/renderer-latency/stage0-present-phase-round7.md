# Stage 0 round 7：空 Pass / 真全屏 / 像素格式三组实测——合成器固定多吃两拍

日期：2026-11-29  
基线：`dd7139d` + 未提交 Stage 0 / 4 MB 改动  
目标屏：内置 XDR 2056×1329@2x（120 Hz）  
专家纠偏：`lead = 16.7 ms` 对应 `target + 2` 拍（`presentedTime 25.0 ms`），不是一拍。该纠偏成立，本文按此重算。

## 1. 结论先行

1. **空 Pass（clear-only）实验**：GPU 从 2.4 ms 降到 0.04 ms，`lead` 仍是 `16.7 ms`，`gpu→pres` 23.2 ms。  
   → 不是“GPU 2.4 ms 差一点错过 16.67 ms 槽位”；在当前合成模式下，WindowServer 固定多吃 2 拍。
2. **真原生全屏（`--screen builtin`，非 `--test-overlay`）**：XDR 上 `gpu→pres 21.0 ms`、`lead 16.7 ms`、`zero 31`。  
   → 真全屏也没有进入 Direct-to-Display；09:35 的 4.7 ms 很可能是 `presentedTime == 0` 的回退假象。
3. **像素格式 A/B**：`.rgba16Float` 21.0 ms、`.bgr10a2Unorm` 20.9 ms、`.bgra8Unorm` 20.9 ms，`lead` 全部 16.7 ms。  
   → 扫描像素格式不是这一帧的开关。
4. `zero` 计数在真全屏下为 31–33（约 900 帧中 3–4%），证明 `presentedTime == 0` 的回退确实存在；旧日志没有这个计数，所以 09:35 的 4.7 ms 不能作为 Direct-to-Display 的证据。
5. 应用侧预渲染/提前提交**不能删除**合成模式下的这 16.7 ms；它能做的是降低 p95 漏拍和为未来 MetalFX 留余量（专家 Q8.6 的观点成立）。

## 2. 专家纠偏后的时间线

以 `link.timestamp = 0` 为 VSync N：

```text
t = 0.00   VSync N（link.timestamp）
t = 0.50   displayLinkTick（cb-lag 0.5）
t = 0.80   cb.commit()（wake 0 + disp 0.1 + draw 0 + enc 0.2）
t = 3.70   gpuEndTime（gpu 2.4）
t = 8.33   link.targetTimestamp（VSync N+1）
t = 16.67  VSync N+2
t = 25.00  presentedTime（VSync N+3）
```

反算：`c→pres = 24.2`、`gpu→pres = 21.3`、`lead = 16.67`。与日志一致。

## 3. 实验 1：空 Pass（XDR 悬浮窗口）

命令：

```bash
PS5STREAM_CLEAR_PASS=1 build/PS5Stream.app/Contents/MacOS/PS5Stream \
  --file /tmp/ps5-60fps-sample.mov --test-overlay 0 --no-hud --seconds 12
```

结果（稳定段）：

```text
GPU 0.04–0.05 ms
qwait 1.6/2.1   cb-lag 0.5/0.6   wake 0.0/0.0   disp 0.3/0.8
draw 0.1/0.1    enc 0.1/0.3      gpu 0.0/0.0
gpu→pres 23.2/23.9   c→pres 23.8/24.3   lead 16.7/16.7
total 25.7/25.9   zero 0
```

GPU 几乎为零，`lead` 仍为 16.7。**排除“GPU 耗时临界 miss”**；合成器固定 2 拍。

## 4. 实验 2：真原生全屏 + 像素格式

全部使用 `--screen builtin --no-hud --seconds 15`，真正的 Fullscreen Space、活跃前台、无悬浮条；不是 `--test-overlay`。

| 组 | 像素格式 | `gpu→pres` p50/p95 | `lead` p50/p95 | `total` p50/p95 | `zero` |
|---|---|---:|---:|---:|---:|
| 1 | `.rgba16Float` | 21.0 / 21.4 | 16.7 / 16.7 | 30.9 / 31.2 | 31 |
| 2 | `.bgr10a2Unorm` | 20.9 / 21.3 | 16.7 / 16.7 | 31.1 / 31.4 | 33 |
| 2 | `.bgra8Unorm` | 20.9 / 21.3 | 16.7 / 16.7 | 32.4 / 36.5 | 32 |

组 1 的稳定段：

```text
qwait 6.8/7.2   cb-lag 0.5/0.5   wake 0.0   disp 0.3/0.6
draw 0.0   enc 0.3/0.6   gpu 2.4/2.4
gpu→pres 21.0/21.4   c→pres 23.9/24.2   lead 16.6/16.7
total 30.9/31.2   present gap 16.7/16.7   zero 31
```

三组 `lead` 都是 16.7，像素格式对 21 ms 无影响。

## 5. 09:35 的 4.7 ms 怎么解释

旧日志（同一块 XDR，4112×2580）：

```text
09:35  qwait 10.1  gpu 2.3  gpu→pres 4.7  total 18.0
10:58  qwait 10.6  gpu 2.4  gpu→pres 16.6 total 35.0
```

现在真全屏有效帧是 21.0 ms，且 `zero 31`。最可能的解释：

- 09:35 的 `presentedTime` 大量为 0，代码回退到回调时刻，得到 4.7 ms 的假低值；
- 或者 09:35 确实有一次短暂的直通窗口，但当前三屏 + 缩放环境无法复现。

在 `zero` 计数出现之前，不能把 4.7 当作基线。新的有效帧过滤已经实现：`presentedTime == 0` 的帧不再进入 `gpu→pres / lead / total` 的百分位。

## 6. 现在能确定的与不能确定的

**能确定：**

- 应用提交不是瓶颈：`draw 0.0`、`enc 0.2–0.6`、`wake 0.0`、`cb-lag 0.5`。
- 合成模式固定 2 拍：空 Pass 也救不了 `lead 16.7`。
- 真全屏 + 当前三屏 + 2056×1329 缩放，没有 Direct-to-Display。
- 像素格式（rgba16f / bgr10a2 / bgra8）不是开关。

**不能确定：**

- 只保留内置屏、切原生 1728×1117、固定 60 Hz 是否能触发直通。
- `CAMetalDisplayLink(preferredFrameLatency: 1)` 能否比 `CADisplayLink` 少一拍。
- 09:35 的 4.7 是回退假象还是短暂直通。

## 7. 下一步

1. **用户操作（必须）**：拔掉 Mi Monitor 与 27B1，只保留内置 XDR；系统设置 → 显示器 → 内置屏切到“默认/原生” 1728×1117。然后我重跑 15 秒真全屏，观察 `gpu→pres` 与 `zero`。
2. 若仍 21 ms：在原生分辨率下再测固定 60 Hz；仍 21 ms 则环境直通不可用。
3. 若环境直通不可用：重测 `CAMetalDisplayLink`，`preferredFrameLatency = 1`、60 Hz range，确认能否少一拍。
4. 若 C 也不行：21 ms 是本机合成模式地板；`displaySyncEnabled = false` 作为可选“极低延迟模式”（默认关闭），或接受 21 ms。
5. 预渲染（B）不作为这一帧的解，但可作为未来 MetalFX/帧生成的底座保留。

## 8. 代码与诊断开关

- `PS5STREAM_CLEAR_PASS=1`：用 clear-only Pass 替代视频 Pass，专测合成器地板；默认关闭。
- `PS5STREAM_PIXEL_FORMAT=rgba16f|bgr10a2|bgra8`：切换 `CAMetalLayer.pixelFormat` 与对应 pipeline；默认 `rgba16f`。
- `PS5STREAM_DRAWABLES=2|3`：drawable 数量；默认 3。
- `Stage0Trace` 现在把 `presentedTime == 0` 的帧标记为无效，不进入 `gpu→pres / c→pres / lead / total` 百分位；`zero` 单独累计。
- 诊断开关只用于本轮 A/B，不改变默认产品行为。
