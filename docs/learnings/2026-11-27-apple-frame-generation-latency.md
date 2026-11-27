# Apple 帧生成 / 超分能否真正降低操作延迟？

> 状态：研究备忘，**不是已批准的实施方案**，本轮没有修改产品代码。  
> 日期：2026-11-27  
> 适用项目：`PS5Stream`（macOS PS5 Remote Play，Swift + Metal）  
> 目的：给另一位评审 AI 复核结论、证据和实验计划。

---

## 0. 给评审 AI 的说明

请把这份文档当作**可证伪的研究报告**，不要默认接受结论。

重点复核以下 4 条：

| 编号 | 结论 | 置信度 | 如果要推翻它，需要证明 |
|---|---|---|---|
| C1 | Apple 的 AI 帧插值按设计增加输入延迟，不能降低“按键→光子”延迟 | 高 | Apple 存在一个公开 API，能在不等待未来帧的情况下重投影/外推，并且你的项目可用 |
| C2 | 超分本身不降低延迟，只在 GPU 受限时通过缩短渲染时间间接降低 | 高 | 有测量表明超分单独降低了端到端延迟，且不是 GPU 瓶颈带来的 |
| C3 | Apple 公开 API 中没有 Reflex Frame Warp 等价的 late-latch 能力 | 中高 | 找到 Apple 公开文档/源码中的等价 API，或确认 `CAMetalDisplayLink` 能做内容重投影 |
| C4 | 项目仍有约 1 帧级的展示层延迟可挖，主要是 `CAMetalDisplayLink` + `preferredFrameLatency=1` + 2 drawables | 中 | A/B 实测没有收益，或直接导致不可接受的丢帧 |

另外请检查：

- 是否漏掉了 2025–2026 年 Apple 的新 API、WWDC session、Game Porting Toolkit 源码；
- 是否把“没有公开 API”误写成“绝对不可能”；
- 是否把“原生游戏 GPU 受限”的结论错误套到“远端视频流”；
- 论文里的外推方案是否真的适用于“只有解码颜色帧、没有深度/运动向量”的场景；
- 代码行号和队列语义是否与当前仓库一致。

文档中的证据分级：

- **一手官方**：Apple 文档、WWDC、Apple 官方 GitHub 源码；
- **独立测量**：Digital Foundry 等第三方实测；
- **论文/厂商**：arXiv、ACM、Meta/NVIDIA 等；
- **本地实证**：当前仓库代码、本机探针、历史运行日志。

---

## 1. 结论

### 1.1 最短回答

**Apple 的 AI 帧生成不能真正减少操作延迟；按 Apple 自己的定义，它会增加输入延迟。超分也不直接减少延迟，只有在 GPU 是瓶颈时，才通过“少渲染一点”间接缩短帧时间。**

但这不等于“已经没有任何办法”。当前项目还有**非 AI 的展示层延迟**可挖：

1. 当前使用 `CADisplayLink`，Apple 官方推荐 `CAMetalDisplayLink`，后者允许 `preferredFrameLatency = 1`（默认 2）。
2. 30→60 插值模式的 `queueLimit=3` 存的是**插值后的输出帧**；重复的 60 Hz 帧在 `FrameInterpolator.push` 已被丢弃，队列满时又优先丢生成帧。所以降到 2 不一定能省满 16.7 ms，收益要用“真实帧年龄”实测。
3. 是否真正进入 direct-to-display 尚未用 Metal HUD 验证。

### 1.2 一句话版本

> **AI 插值：越用越延迟。AI 超分：省 GPU，不省网络。AI 外推：理论上有机会，工程上对闭源 PS5 串流是高风险研究项，不是现成 API。**

---

## 2. 概念与判定标准

### 2.1 操作延迟的定义

本文的“操作延迟”指：

```text
手柄/键鼠输入事件
  → 输入到达游戏逻辑
  → 游戏渲染
  → 编码/网络/解码（本项目特有）
  → 本地合成/显示
  → 屏幕光子变化
```

不是：

- fps；
- 帧生成后的“显示帧率”；
- 画面平滑度；
- GPU 完成时间。

### 2.2 五种机制的区别

| 机制 | 需要什么输入 | 最早何时能显示 | 对操作延迟的影响 |
|---|---|---|---|
| **帧插值**（MetalFX / DLSS FG / FSR FG） | 前一帧 + 当前帧 + 运动/深度 | 当前帧到达**之后** | **增加**约半帧到数帧 |
| **帧外推**（extrapolation / prediction） | 过去帧 + 运动/深度/游戏状态 | 当前帧到达**之前** | 可能降低，但内容是猜的 |
| **空间/时序超分**（MetalFX SR） | 当前低分辨率帧 | 与当前帧同时 | 不直接降低；GPU 受限时间接降低 |
| **Late-stage reprojection / Frame Warp** | 当前帧 + 最新输入 + 深度/运动 | 扫描输出前 | 可降低；Apple 无公开等价 API |
| **多帧队列** | 多帧缓存 | 更晚 | **增加**，每多一帧约 +16.7 ms@60Hz |

核心区别：

- **插值**：用过去和未来补中间，必须等未来。
- **外推**：用过去猜未来，可以不等，但会猜错。
- **超分**：把已经有的低分辨率画面变大，不产生更早的信息。

---

## 3. Apple 2025–2026 的证据

### 3.1 Apple 自己明确说：帧插值有输入延迟代价

Apple WWDC 2026 Session 357 的原话：

> “Frame interpolation doubles the effective frame rate by generating every other frame, **at the cost of some input latency**.”

来源：[S1]

这不是第三方解读，是 Apple 在介绍 MetalFX 帧插值时的官方表述。

同一 session 还提到：

- direct-to-display presentation 可以降低延迟；
- 使用专用 present thread；
- 精确安排插值帧和真实帧的呈现顺序。

这意味着 Apple 自己把“帧插值”和“低延迟呈现”当成两件不同的事：

- 帧插值：提升有效帧率；
- direct-to-display / present thread：降低呈现延迟。

### 3.2 MetalFX 插值器的输入决定它不能提前

> 本项目实际用的是 `VTLowLatencyFrameInterpolationParameters`，不是 `MTLFXFrameInterpolator`。本节只证明“Apple 平台同类插值在语义上必须等两帧”，项目实现见 6.1；两者不能混为同一条证据。

`MTLFXFrameInterpolator` 需要：

- `previousColorTexture`；
- `colorTexture`；
- depth；
- motion vector；
- UI 纹理；
- 相机矩阵等。

然后 `encode(commandBuffer:)` 在两个**已渲染帧**之间生成中间帧。[S3]

它没有“未来帧”输入，也没有“外推模式”。因此：

```text
真实帧 t0 已渲染
真实帧 t1 已渲染
  → 才能生成 t0.5
  → 先显示 t0.5
  → 再显示 t1
```

t1 被压后，真实内容只会更晚，不会更早。

### 3.3 Apple 官方 GPTK 源码：真实帧被故意压后

Apple Game Porting Toolkit 的 `present-thread.md` 描述了实际流水线：

1. 渲染线程渲染真实帧；
2. 提交给 PresentThread；
3. PresentThread 编码插值；
4. 获取 drawable；
5. blit 插值帧并 present；
6. 等待约 **48% 帧时间**；
7. blit 真实帧并 present；
8. 最多允许 2 帧在飞。

源码中的关键行：

```cpp
timeStamp = time + ((delta * 31) >> 6);  // ~48% of frame time
```

以及：

```cpp
while ((m_framesInFlight >= 2) || (m_numQueued >= 2)) { ... }
```

来源：[S6] [S7]

这不是实现 bug，而是双帧呈现的结构性代价：**为了让插值帧先上屏，真实帧必须等。**

### 3.4 超分是“省渲染时间”，不是“省延迟”

MetalFX Spatial/Temporal Scaler 的官方定义都是：

> 先以较低分辨率渲染，再放大，从而“在放大前节省时间”。[S4] [S5]

WWDC 2025 Session 205 的说法：

> “The combined time to render your final image is reduced … use the time saved to render the next frame sooner.”

这只在 **GPU 是瓶颈**时改善帧时间。它不会让已经通过网络到达的画面变新。

### 3.5 VideoToolbox 低延迟超分：能力有上限

本机探针（macOS 27.2.1，Apple M2 Max）结果：

- 支持 1.5×、2×、4×；
- 2× 最大输入约 **960×960 / 921,600 像素**；
- 4× 最大输入约 **480×480 / 230,400 像素**；
- 2× 最多输出 1920×1920，**无法把 1080p 拉到 4K**。

来源：[S15]，本地探针 [S22]

Apple 2026 年 M5 Pro/Max 的 MetalFX 时序超分改用 Neural Engine + Neural Accelerators，官方只说“能从更低渲染分辨率重建细节、维持帧率”，没有承诺降低输入延迟。[S2]

而且当前机器是 M2 Max，这条硬件升级路径不在现有机器上。

### 3.6 Apple 没有公开的 late-latch / Frame Warp API

NVIDIA Reflex 2 的 Frame Warp 是：

> 在帧送到显示器前，用最新鼠标/手柄输入重新投影。

所以它能降低延迟。Apple 公开 API 中没有对应能力：

- `CAMetalDisplayLink` 只控制呈现时机；
- MetalFX 只做超分/插值；
- Metal 4 ML encoder 只是执行 Core ML 网络；
- 没有“用最新输入重投影当前帧”的公开接口。

来源：[S10] [S11] [S12]

**注意**：这只能说明“截至 2026 年公开文档没有”，不能证明 Apple 永远不会加。评审时请把这条当作“公开能力缺口”，不是“物理不可能”。

---

## 4. 独立测量：帧生成确实增加延迟

### 4.1 Digital Foundry：DLSS 4 Frame Generation

测试：Cyberpunk 2077，RTX 5080，2025-01。

| 模式 | PC 延迟 |
|---|---:|
| 1 个生成帧 | 50.97 ms |
| 2 个生成帧 | 55.5 ms |
| 3 个生成帧 | 57.3 ms |

原文关键句：

> “When DLSS 3 launched, frame generation was achieved by buffering an extra frame then calculating the intermediate one. Both of these factors add latency …”
>
> “The majority of the extra latency still comes from buffering that extra frame.”

来源：[S16]

### 4.2 Digital Foundry：Lossless Scaling 对比

测试：Cyberpunk 2077，LG C1，2024-07。

| 模式 | 延迟 |
|---|---:|
| 关闭帧生成 | 44 ms |
| DLSS Frame Generation | 59 ms |
| Lossless Scaling 2× | 99 ms |
| Lossless Scaling 3× | 92 ms |

原文结论：

> 帧生成“comes with a penalty to input lag.”

来源：[S17]

### 4.3 这些数字对本项目意味着什么

这些是原生 PC 游戏。云串流还要在链路末端再加：

- 网络抖动；
- 解码；
- 本地队列；
- 合成/显示。

所以“帧生成在本地加 7–13 ms”不能直接套到本项目；但方向是明确的：**帧生成不会让远端画面更早到。**

---

## 5. 论文：外推是唯一可能绕过结构性延迟的路线

### 5.1 GFFE（ACM TOG 2024）

论文：G-buffer Free Frame Extrapolation for Low-latency Real-time Rendering。

关键句：

> “Frame extrapolation methods, which don’t introduce additional latency as opposed to frame interpolation methods such as DLSS 3 and FSR 3, boost the frame rate by generating future frames based on previous frames.”
>
> “The latency of interpolation methods is increased by at least one rendering time interval.”

来源：[S18]

但 GFFE 的前提是：

- 已渲染帧的 **depth + motion vectors + camera pose**；
- 在 Unreal Engine 里做 30→60；
- 它自己说，云游戏客户端拿不到场景信息，是“未来可能的应用”，不是已解决。

对本项目：

- PS5 串流只给解码颜色帧；
- 没有 depth；
- 没有 motion vector；
- 没有相机姿态；
- 只能从颜色帧估计光流，遮挡/新内容会崩。

**结论：GFFE 是研究方向，不是可移植实现。**

### 5.2 IFRVP（2025）

论文：Real-time Video Prediction With Fast Video Interpolation Model and Prediction Training。

它用两帧预测未来帧，目标是抵消网络延迟。

实测规模：

- 352×288 下 130 fps；
- 512×512 下 70 fps；
- RTX 3070；
- Cityscapes 数据集，不是 1080p 游戏画面。

来源：[S19]

它的“实时”是**演示级尺寸**，不是 1080p60 游戏流。M2 Max 上 1080p60 的预算不到 16.7 ms/帧，模型必须非常小。

### 5.3 Meta ASW

Meta 的 Asynchronous Spacewarp：

- 用上一帧预测下一帧；
- 做动画检测、相机/头部平移；
- “almost halves CPU/GPU time”；
- 对**线性运动**预测更好，非线性运动会出伪影。

来源：[S20]

它依赖引擎/runtime 数据，不是“纯视频外推”。

### 5.4 Microsoft Outatime

Outatime 用“预测未来输入 + 服务器提前渲染 + 检查点回滚”来掩盖最高约 120 ms RTT。

来源：[S21]

它需要：

- 控制游戏服务器；
- 能保存/回滚游戏状态；
- 能修正错误预测。

PS5 Remote Play 是闭源黑盒，做不到。

### 5.5 论文路线对比

| 方案 | 能否不等未来帧 | 需要什么 | 对本项目可行性 |
|---|---|---|---|
| 插值 | 否 | 前后两帧 + 运动/深度 | 现成，但增加延迟 |
| GFFE | 是 | 渲染帧 depth/motion/camera | 低：PS5 不给 |
| IFRVP | 是 | 两帧颜色 + 预测模型 | 中低：1080p60 实时性/伪影未证 |
| ASW | 是 | 引擎动画/相机数据 | 低：闭源 |
| Outatime | 是 | 服务器预测/回滚 | 不可能：闭源 PS5 |

---

## 6. 本项目代码与运行事实

### 6.1 渲染/队列

| 位置 | 事实 |
|---|---|
| `Sources/PS5Stream/Renderer.swift:373` | 使用 `CADisplayLink`，不是 `CAMetalDisplayLink` |
| `Sources/PS5Stream/Renderer.swift:754` | 每帧调用 `metalLayer.nextDrawable()` |
| `Sources/PS5Stream/Renderer.swift:910` | `gpuMs = cb.gpuEndTime - cb.gpuStartTime`，是真实 GPU 执行时间，不含 `nextDrawable` 等待 |
| `Sources/PS5Stream/Renderer.swift:237` | `maxQueued = 2` |
| `Sources/PS5Stream/Renderer.swift:241-249` | 未插值时队列 1；30→60 半帧率队列 3；120 半帧率队列 5；buffered 为 6 |
| `Sources/PS5Stream/Renderer.swift:228-230` | `pending` 存的是 `QueuedFrame { buffer, submittedAt }`，即**插值后的输出帧** |
| `Sources/PS5Stream/Renderer.swift:330` | `framebufferOnly = false`；Apple 的 direct-to-display 清单没有把它列为条件，但它关闭 renderTarget-only/压缩优化 |
| `Sources/PS5Stream/Renderer.swift:911` | p50 是 `submit → GPU ready` 的下界，不含网络/解码/显示 |
| `Sources/PS5Stream/FrameInterpolator.swift:107-180` | 30→60 半帧率时先丢弃重复的 60 Hz 帧，再按 `[in-between, real]` 顺序 emit |
| `Sources/PS5Stream/FrameInterpolator.swift:197-222` | 必须先有 previous + current，再调用 `VTLowLatencyFrameInterpolationParameters` |
| `Sources/PS5Stream/FrameInterpolator.swift` 注释/实测 | 1080p 中间帧约 15 ms |
| `Sources/PS5Stream/main.swift:35` | 默认全屏 |
| `Sources/PS5Stream/main.swift:173-174` | 非 `--windowed` 时进入全屏 |
| `Tools/make-app.sh:32` | `LSApplicationCategoryType = public.app-category.games` |
| `Tools/make-app.sh:37` | `GCSupportsGameMode = true` |

有一个容易误读的细节：

```swift
private var queueLimit: Int {
    guard interpolating else { return 1 }
    if buffered { return maxQueued + 4 }
    switch interpolationMode {
    case .fps60: return cadence.halfRate ? 3 : 1
    case .fps120: return cadence.halfRate ? 5 : 3
    case .off: return maxQueued
    }
}
```

`.off` 分支写着 `maxQueued`，但因为 `guard interpolating else { return 1 }` 先短路，**实际 Motion Off 时队列是 1**。如果未来重构，注意这个“看起来是 2、实际是 1”的分支。

### 6.2 运行日志与 P0a 实测

此前运行中看到：

- 30→60 插值，p50 约 57–81 ms；
- GPU 约 12–13.6 ms；
- 插值中间帧约 15–19 ms；
- 解码约 1.1–2.8 ms；
- 队列峰值 3。

2026-11-27 23:47 的 P0a 实测（Motion Off，`1920x1080 -> 4112x2312`，202 个 1 秒样本，p50/min/max）：

| 阶段 | p50 / min / max (ms) |
|---|---|
| 解码回调 → cadence 完成 | 0.17 / 0.10 / 0.23 |
| cadence 完成 → DisplayLink tick | 4.19 / 1.16 / 6.86 |
| tick → `nextDrawable` | 0.03 / 0.02 / 0.13 |
| drawable → command buffer 提交 | 0.16 / 0.11 / 0.71 |
| 提交 → GPU 完成 | 13.57 / 12.66 / 16.77 |
| 解码回调 → 上屏（`dec-pres`） | 28.57 / 3.37 / 34.22 |
| FSRCNNX | 10.00 / 8.26 / 10.63 |
| Lanczos | 1.74 / 1.72 / 1.99 |
| 后处理 | 0.43 / 0.40 / 0.65 |
| 最终 blit | 0.42 / 0.41 / 1.53 |
| 整段 GPU | 13.59 / 9.96 / 15.27 |

这组数据说明：

- FSRCNNX 占 GPU 的约 74%，后处理链只有约 2.6 ms，最终 blit 约 0.4 ms；要继续降 GPU，优先换更小的网络/融合 pass，而不是怀疑“RGB/FP32”——当前已经是 luma-only、half precision。
- `FrameCadence` 在 Motion Off 下仍每帧执行，成本约 0.17 ms；它不是零成本，但远小于 16.7 ms，不能解释主要延迟。
- `cadence → tick` 的 4.19 ms 是等下一次 DisplayLink 的平均相位；`tick → drawable → 提交` 只有约 0.2 ms，说明 CPU 提交路径不是瓶颈。
- `dec-pres` 的 p50 约 28.6 ms 是 **解码回调到上屏**，不含网络/解码；它包含约 4.2 ms 的 DisplayLink 相位等待和 13.6 ms GPU。


这里有一个必须纠正的语义：`queueLimit=3` 的 3 个槽位不是“3 个 30 Hz 源帧”，而是“3 个插值后的输出帧”。

```text
30 Hz 源帧 n 到达
  → 生成 in-between(n)
  → emit in-between(n), real(n)
  → 两者都进入 pending
```

`FrameInterpolator.push` 在 30→60 半帧率下先丢弃重复的 60 Hz 帧（`droppedRepeats`），所以一个独立源帧只产生 `[in-between, real]` 两帧。`Renderer.enqueue` 在超限时又**优先丢 generated 帧**，再丢最老帧。因此：

- 3 个输出槽位 = 50 ms 的**显示时间**，不等于 50 ms 的**源帧年龄**；
- 把 3 降到 2，只有在“丢掉一张生成帧、让后面的真实帧提前一个槽位”时才降低真实帧年龄；如果真实帧仍被更老的帧挡住，就只是少显示生成帧；
- 要判断收益，必须记录真实帧从 `submittedAt` 到被 `tick` 消费的年龄，不能只看 `queue peak`。

所以 p50 的构成仍然主要是“队列等待 + 插值 + GPU”，但 queue 的精确毫秒数不能用“2 帧 × 16.7 ms”直接断言。

### 6.3 direct-to-display 状态：本轮实测为 Composited

2026-11-27 P0a 运行使用了 `MTL_HUD_ENABLED=1`，HUD 原始读数：

```text
M2 Max | macOS 27.2
4112x2312 | Composited
Game Mode On
FPS 56.14 | GPU 14.46ms | Frame Interval 17.81ms
```

窗口是 2056×1290、带标题栏的普通窗口（不是全屏），所以这一轮**没有走 direct-to-display**；HUD 也没有显示 `Present Delay`。这不是“应用永远不能 direct”的结论，而是“本轮基线不是 direct，必须在真正全屏下重测”。

仍待验证的代码条件：

- `maximumDrawableCount` 未显式设置（默认通常为 3，以运行时为准）；
- `framebufferOnly = false` 会关闭 renderTarget-only 的压缩/优化；它不是 Apple direct-to-display 清单中的条件，`blit` 到 drawable 在 `true` 下是否合法需要单独实测，不能直接断言“破坏 direct-to-display”；
- 进入真正全屏后，HUD 必须显示 `Direct`（而不是 `Composited`）才说明生效。

### 6.4 Zero-copy 现状（与 chiaki-ng 对比）

先说结论：**当前解码→Metal 已经是 zero-copy，不需要再引入一个“zero copy 开关”。**

证据：

- `Sources/PS5Stream/HEVCDecoder.swift:73-76` 给 VideoToolbox 的输出加上 `kCVPixelBufferMetalCompatibilityKey: true`；
- `Sources/PS5Stream/Renderer.swift:739-746` 用 `CVMetalTextureCacheCreateTextureFromImage` 把同一个 `CVPixelBuffer` 的 luma/chroma plane 直接映射成 `MTLTexture`；
- 这条路径没有 `memcpy`，也没有 CPU 像素上传；`CVPixelBuffer` 由 IOSurface 支撑，Metal 纹理是它的别名。

仍然存在的 CPU 接触点：

- `Sources/PS5Stream/FrameCadence.swift:71-88` 每帧 `CVPixelBufferLockBaseAddress`，按 8×8 采样 luma（约 3 万字节），用于判断 30/60 fps 和重复帧；
- `Sources/PS5Stream/HEVCDecoder.swift:94-121` 每 120 帧扫描一次 10-bit luma 的直方图，用于 HDR 峰值统计；
- 这两处是**采样读取**，不是整帧拷贝，但 lock/unlock 可能触发 CPU/GPU 缓存同步。若要继续抠，应该把 cadence/峰值统计移到 compute shader，或让解码器侧直接给统计信息，而不是复制整帧。

chiaki-ng 的 “zero copy” 在本项目语境里容易被误解：

- `vendor/chiaki-ng/gui/src/qmlbackend.cpp:198-213` 的 `frame_can_use_direct_render` 只对 `AV_PIX_FMT_VULKAN` 和 Linux 的 `AV_PIX_FMT_VAAPI` 返回 true；
- macOS 自动选的是 `videotoolbox`（`qmlbackend.cpp:1073-1078`），它的帧格式不在白名单里，于是 `qmlbackend.cpp:464-503` 走 `av_hwframe_transfer_data`，把硬件帧传成软件帧；
- 所以 **chiaki-ng 在 macOS 的 VideoToolbox 路径并不是 zero-copy**；它的 zero-copy 主要是 Windows/Linux 的 Vulkan/VAAPI 直通。PS5Stream 在“解码→Metal”这一段反而更彻底。

最后一个全屏 `blit.copy(from: out, to: drawable.texture)`（`Renderer.swift:882-884`）是 GPU 到 GPU 的拷贝，约 76 MB@4112×2312 RGBA16F；理论带宽成本约 0.2 ms 量级，不是 12 ms 的主因。它可以作为 P2 清理，但不该被当成 zero-copy 缺失。

---

## 7. 反方观点与边界

### 7.1 反方：原生游戏里，超分确实可能降低延迟

成立。如果 GPU 是瓶颈，原生 4K 跑 40 fps，改用 1080p 渲染 + MetalFX 超分跑到 60 fps，帧更早完成，输入延迟会下降。

但本项目的场景不是“本地 GPU 渲染 4K”，而是“远端已经编码好的 1080p 视频流”。超分只改变最后一帧的像素数量，不改变这一帧的年龄。

### 7.2 反方：帧生成让画面更顺，主观上更跟手

也可能。30 fps 游戏插到 60 fps，画面连续性和瞄准手感会变好；这是“感知流畅度”，不是“操作到画面的真实延迟”。

两者可以同时成立：**更顺，但更晚。**

### 7.3 反方：Apple 未来可能补上 late-latch

可能。Apple 的 M5 神经加速器、Metal 4 ML encoder 都为更复杂的实时模型留了空间。但截至 2026 年公开文档，没有 Frame Warp 等价 API。

不能把“未来可能有”当成现在的方案。

对，但要加两个前提：

1. 当前回调内做 12 ms GPU 时，先把 `preferredFrameRateRange` 固定到 60 Hz，预算为 16.7 ms；这是稳妥起点，不是永久结论；
2. 先保持 `maximumDrawableCount = 3`，只 A/B `preferredFrameLatency = 2 → 1`；确认稳定后，再单独测 drawable 2。两个变量一起改，丢帧时无法归因。

所以“有约 1 帧可挖”仍成立，但它是**条件性收益**，不是无脑替换。

### 7.5 本项目不能直接套用论文的边界

- 没有 depth；
- 没有 motion vector；
- 没有游戏状态；
- 不能回滚 PS5；
- 不能改 PS5 的渲染/编码；
- 1080p60 的实时预算很紧；
- 伪影在赛车/射击中比在 Cityscapes 上更不可接受。

---

## 8. 未解决问题

1. **当前是否真的进入 direct-to-display？**  
   已实测（P0a）：本轮 HUD 显示 `Composited`，不是 `Direct`；窗口带标题栏，说明这次是窗口合成路径，direct-to-display 根本没有被触发。应用默认会请求全屏，但本轮没有处于全屏，因此不能据此断言“应用不能 direct”。下一步必须在真正全屏下重测 HUD；`framebufferOnly=false` 是否阻止 direct 仍未证实，它确定会关闭 renderTarget-only 优化，属于候选实验。

2. **`preferredFrameLatency=1` 在本项目能省多少？**  
   理论上最多一帧（60 Hz 约 16.7 ms），但可能因 GPU 来不及时丢帧。

3. **30→60 队列从 3 降到 2 的代价？**  
   不能直接按“省 16.7 ms”记账：队列存的是插值后的输出帧，且优先丢生成帧。需要测真实帧年龄、生成帧丢失率和 p95；它可能让真实帧提前一个槽位，也可能只减少生成帧，必须以测量为准。

4. **端到端延迟没有测过。**  
   当前 p50 是“提交→GPU 完成”的下界，不含网络、解码、显示。要测“按键→光子”，需要高速相机或 240 fps 手机拍屏幕 + 手柄 LED/音频同步。

5. **纯视频外推在 1080p60 的实时性和伪影率未知。**  
   GFFE/IFRVP 都不是为“只有 H.264 解码帧、没有 depth/motion”的场景设计的。

6. **PS5 串流是否提供任何运动/深度元数据？**  
   目前看没有；只有解码后的颜色帧。

7. **`CAMetalDisplayLink` 迁移是否会影响现有 120 Hz / VRR 节奏？**  
   需要 A/B，不是无脑替换。
8. **GPU 的 12 ms 能否移出临界路径？**  
   P0a 已拆分：FSRCNNX 10.0 ms、Lanczos 1.74 ms、后处理 0.43 ms、最终 blit 0.42 ms，合计 13.6 ms。把超分/后处理改成“解码后立即渲染到离屏纹理”本身不会让这 12 ms 从单帧 `decode→上屏` 的下界消失；它只消除解码后等 DisplayLink 的空等，并在原本会错过 vsync 时把上屏提前一个刷新周期。收益是 0–16.7 ms@60Hz，取决于当前是否跨 vsync。Veyra 的实现还要求：离屏结果和 present 走同一条 `MTLCommandQueue`/`MTLEvent`，2–3 个 ring slot，DisplayLink 到达时只能追加在 GPU 工作之后；真实帧 deadline 优先，生成帧来不及时丢弃或换快模型，绝不等待。

9. **纯视频外推的根本边界？**  
   外推只能延续它从颜色帧估计出的运动，不知道玩家刚刚反打方向、踩刹车或触发新动画。它可以减少“等下一帧”的结构性延迟，但不能保证新输入被反映；对赛车/射击，这不是调参能解决的，必须靠离线伪影率实验决定是否值得。

---

## 9. 建议实验

> 以下是研究建议，不是已实施改动。


#### 实验 1：确认 direct-to-display

```bash
MTL_HUD_ENABLED=1 open -n build/PS5Stream.app --args --host 192.168.50.48
```

观察：

- HUD 是否显示 direct/compressed 路径；
- Present Delay；
- 是否出现 composited 路径。

如果已经是 direct，这一项没有空间；如果显示 composited，再查 `framebufferOnly`、颜色空间、窗口模式。

#### 实验 2：`CAMetalDisplayLink` + `preferredFrameLatency=1`

改动点：

- `Sources/PS5Stream/Renderer.swift:222`：`CADisplayLink?` → `CAMetalDisplayLink?`；
- `Renderer.swift:373`：创建 `CAMetalDisplayLink`，设置 `preferredFrameLatency = 1`，实现 delegate；
- `Renderer.swift:754`：不再 `nextDrawable()`，改用 `update.drawable`；
- 先保持 `maximumDrawableCount = 3`，设置 `preferredFrameRateRange` 为 60 Hz（30→60/60 fps 输出时），A/B `preferredFrameLatency = 2 → 1`；
- 确认 `latency=1` 稳定后，再单独测 `maximumDrawableCount = 2`；
- layer 属性变更放到 present 之后。

验收：

- p50 降低 ≥ 8 ms，或至少稳定减少一个刷新周期；
- p95 不恶化超过 5 ms；
- dropped frames / missed deadline 不增加；
- 画面无撕裂/闪烁。

如果 `preferredFrameLatency=1` 导致频繁 miss，再回退 2。

#### 实验 3：30→60 队列 3 → 2

只对 30→60 插值模式做开关，比较：

- p50 / p95；
- **真实帧年龄**（`submittedAt` → 被消费），不是只看 queue peak；
- 生成帧丢失率；
- 快速转身、开车场景的卡顿。

由于队列满时优先丢 generated 帧，这项可能只减少生成帧、不降低真实帧年龄。若真实帧年龄不变，应回退，不要为了“数字上队列更短”牺牲流畅度。

#### 实验 4：解码驱动预渲染

这是比“换超分模型”更值得做的非 AI 优化：

1. 解码/插值产出一帧后，立即把 4K 超分、Lanczos、CAS、调色渲染到离屏纹理；
2. DisplayLink 回调只取最新离屏纹理，blit 到 drawable 并 present；
3. 离屏纹理至少三缓冲，旧结果在新帧到达时标记作废；
4. 先只对 Motion Off / 60 fps 原生做 A/B，再推广到 30→60；
5. 验收：p50 降低接近 `gpuMs`，p95 不恶化，且没有“显示旧帧”的倒退。

它不改变单帧 `decode + GPU` 的下界，也不会让 12 ms 从物理关键路径上消失；它消除的是解码后等 DisplayLink 的空等，并在原本会错过 vsync 时把上屏提前一个刷新周期。收益因此是 **0–16.7 ms@60Hz**，取决于当前是否跨 vsync，不能按 `gpuMs` 记账。

Veyra-NRVideo 的同赛道实现提供了几条可直接借用的约束（不是让 macOS 照搬 Windows/DX12 代码）：

- **真实帧 deadline 优先**：生成帧来不及就丢弃或换更快的模型，绝不为了“帧数完整”让真实帧等下一刷新；Veyra 在 `docs/FG_NO_LATENCY_GROWTH_2026-11-01.md` 里把这条作为不可接受的延迟增长。
- **同一条队列/事件排序**：离屏预渲染和 present 必须用同一 `MTLCommandQueue` 或 `MTLEvent` 串起来；DisplayLink 到达时只能把 present 追加在已在跑的 GPU 工作之后，不能复用上一帧的 drawable。Veyra 的 `PresentationScheduler` 也是“处理完成不重新锚定 deadline”。
- **独立 present/send 线程**：单线程既处理又上屏，会在 7–12% 的 present 上错过 deadline；分开后才有稳定相位。PS5Stream 目前是主线程 DisplayLink 同时做提交，这是 P0b 的结构性差异。
- **移动比较/拷贝，不移动 deadline**：Veyra 把 4K 帧去重从 0.5 ms 降到 0.001 ms，靠的是提前退出 + 把参考帧拷贝移出临界路径；对应到本项目就是 `FrameCadence.sample` 的每帧 lock/采样，应该改成 GPU 统计或解码器侧元数据。
- **不要用队列吸收抖动**：Veyra 的 `FG_LATENCY_BUDGET` 已退役，因为扩大缓冲只增加延迟、不提高持续吞吐；PS5Stream 的 30→60 三槽队列应先用 P0a 的真实帧年龄验证，不能默认“多缓冲更稳”。

### P1：如果 P0 还不够，再做“外推”研究原型

不要直接进产品。先离线：

1. 录 3 段 1080p60 游戏视频（赛车、射击、快速转身）；
2. 用轻量光流 + 遮挡掩码做 t+1 外推；
3. 目标：M2 Max 上 < 8 ms/帧，1080p；
4. 评估：PSNR/SSIM 不够，必须看“新内容出现时是否撕裂/糊成一片”；
5. 失败标准：快速转身出现明显拖影，或延迟收益 < 8 ms，就放弃。

论文路线可参考 GFFE 的“无 G-buffer 外推”思路，但它的输入仍然比本项目多；只能从颜色帧估计运动，难度更高。[S18]

### P2：上游优化仍然比本地 AI 更值钱

- 有线千兆/2.5G，避免 Wi-Fi 抖动；
- PS5 输出 1080p/60，降低编码和网络压力；
- 码率不要盲目拉高，场景切换时 FEC/IDR 恢复会造成卡顿；
- 手柄用有线或低延迟蓝牙；
- Motion Off 仍是“最低瞄准延迟”模式，保留它作为竞技选项。

---

## 10. 对评审意见的回应（2026-11-27）

这一节逐条回应外部评审。结论按“接受 / 部分接受 / 反对”标注，反对的地方给出仓库或文档依据。

| 评审点 | 判定 | 回应 |
|---|---|---|
| C1 证据错位：文档主要讲 `MTLFXFrameInterpolator`，项目实际用 `VTLowLatencyFrameInterpolationParameters` | **接受** | 已在 3.2 加注。项目实现以 6.1 的 VideoToolbox 路径为准；MetalFX 只作为“Apple 平台同类插值语义”的旁证。纯视频 30→60 的代价确实更重：要等下一个独立源帧（33.3 ms），再付 15–19 ms 插值和队列。 |
| C2 漏了“PS5 串流 720p + 本地超分” | **部分接受** | 这是唯一类似“原生降分辨率渲染”的路径。但局域网有线下 1080p→720p 通常只省 1–4 ms 编码/传输/解码，而本地超分本身要加 1–3 ms，净收益可能接近零；UI/文字/细纹理的损失却不可逆。可作为实验，不应作为主路线。 |
| C3 Frame Warp 对闭源 PS5 不可用 | **接受，且应更强** | 不只是“没有公开 API”：Frame Warp 需要深度、相机矩阵、摇杆到视角的映射和游戏状态。Mac 端只有解码颜色帧，无法知道右摇杆是在转视角、移菜单还是动画硬直。即使 Apple 明天开放 API，本项目也不能直接用。 |
| C4 `preferredFrameLatency=1` 高风险，120 Hz 必然超时 | **部分接受** | “12 ms GPU 对 16.7 ms 预算余量很小”成立；“120 Hz 必然每帧超时”不成立：`CAMetalDisplayLink` 可把 `preferredFrameRateRange` 设到 60 Hz，预算仍是 16.7 ms。正确做法是先固定 60 Hz callback、保持 3 drawables，只 A/B latency 1 vs 2。 |
| GPU 12 ms 异常，可能包含 `nextDrawable` 等待或 VTFrameProcessor 争用 | **反对** | `Renderer.swift:910` 的 `gpuMs` 是 `cb.gpuEndTime - cb.gpuStartTime`，只算 GPU 命令缓冲执行时间；`nextDrawable()` 在命令缓冲创建之前（`:754`），不在这个区间。12–13.6 ms 是 4112×2312 上 FSRCNNX16 + Lanczos + CAS + 调色的真实 GPU 成本。它是否“偏高”可以再优化，但不是计时 bug。 |
| 队列 3 的单位不清：60 Hz 解码帧还是 30 Hz 唯一帧 | **接受** | 已重写 6.2。`pending` 存插值后的输出帧；30→60 时重复 60 Hz 帧先在 `FrameInterpolator.push` 被丢弃，队列满时优先丢 generated。3 个槽位是 50 ms 显示时间，不是 50 ms 源帧年龄；降到 2 的真实收益必须测。 |
| P1 纯视频外推不知道新输入，应砍掉 | **接受** | 这是根本边界，不是算力问题。外推只能延续估计出的运动；玩家突然反打、刹车、触发新动画时，它没有信息。P1 降级为离线伪影率研究，不进入产品路线。 |
| `framebufferOnly=false` 会直接破坏 direct-to-display | **反对（证据不足）** | Apple 的 direct-to-display 条件是全屏、opaque `CAMetalLayer`、RGB、Apple silicon；文档没有把 `framebufferOnly` 列为必要条件。它确定会关闭 renderTarget-only 的压缩/优化，是性能成本；是否允许 blit destination 需要单独实测。不能把它当成已证实的根因，更不能和 `CAMetalDisplayLink` 一起改。 |
| 漏了 VideoToolbox DPB/重排延迟 | **部分接受** | `HEVCDecoder.swift:85` 已设 `kVTDecompressionPropertyKey_RealTime = true`，`lastDecodeMs` 约 1.1–2.8 ms；没有证据显示 DPB 卡住。但 `lastDecodeMs` 只包住 `DecodeFrame` 调用，回调/重排的端到端年龄仍应纳入四段计时。 |
| 漏了手柄输入上行 | **反对** | `Input.swift:49` 用 `valueChangedHandler` 事件驱动，`Input.swift:72-126` 同步 `onChange`，`main.swift:251` 直接 `client.send(state)`；运动采样另有 250 Hz 定时器（`Input.swift:34`）。输入没有绑在 60 Hz 渲染循环里。真正缺的是“按键→网络包”和“网络包→PS5”的端到端测量，不是发包节拍。 |
| 用全屏三角形直接渲染到 drawable，去掉 blit | **部分接受** | 当前已经是全屏三角形渲染到 `out`（`Renderer.swift:806`），再 blit 到 drawable（`:882-884`）；不是清屏/采样。直接把最后一个 pass 指向 drawable 可以省一次全屏 blit，并可能允许 `framebufferOnly=true`，但要把色彩转换/锐化/调色一起搬过去，且 drawable 尺寸必须与 `out` 一致。属于 P2 清理，不是 P0 延迟杠杆。 |
| 解码驱动预渲染，把 GPU 工作藏进等 vsync 的空窗 | **接受，提升为 P0/P1** | 当前 12 ms GPU 在 DisplayLink 回调里才提交，容易错过刷新；预渲染把 GPU 移到回调前，减少等 DisplayLink 和错过的 vsync。单帧下界仍是 `decode + GPU`；收益是 0–16.7 ms，不是 12 ms 必得。见实验 4。 |
| 120 Hz 吃 60 fps 流可把相位等待砍半 | **部分接受** | 当前回调里做 12 ms GPU 时，锁 60 Hz 是稳妥起点；预渲染把回调压到 <1 ms 后，应再测“120 Hz 最近槽位”vs“锁 60 Hz”。相位等待和面板扫描时间可能减半，但 cadence 抖动要实测，不能直接按平均 8.3 ms 记账。 |
| 先做四段计时再改 | **接受** | 顺序应为：网络/解码 → 队列真实帧年龄 → DisplayLink 等待/`nextDrawable` 阻塞 → GPU/present。没有这四段，任何“省 16.7 ms”都只是推断。 |

### 10.1 评审之后修正的结论

原文档的 C1–C4 方向不变，但表述需要更精确：

- **C1**：项目用的是 VideoToolbox 纯视频插值，代价比原生游戏 MetalFX 插值更重；结论仍是“增加延迟”，不是“可能降低”。
- **C2**：超分不直接降延迟；720p 上游 + 本地超分是唯一可能间接降延迟的变体，但净收益通常很小。
- **C3**：不是“Apple 没有 API”这么简单；即使有，闭源 PS5 流也缺游戏状态，Frame Warp 类方案不可用。
- **C4**：仍有约 1 帧级展示延迟可挖，但必须固定 60 Hz callback、分开测 latency 和 drawable 数；12 ms GPU 使 `latency=1` 属于有条件收益。

### 10.2 现在最值得做的顺序

1. **四段计时**：把 `submittedAt → 出队 → nextDrawable 返回 → GPU 完成 → present` 分开记录；先知道 57–81 ms 里每一段各占多少。
2. **解码驱动预渲染**：把 4K 超分/后处理移出 DisplayLink 临界路径，DisplayLink 只 blit + present；这是最可能拿到真实毫秒的非 AI 改动。
3. **direct-to-display 验证**：`MTL_HUD_ENABLED=1` 看 direct/composited 和 Present Delay；不要先改 `framebufferOnly`。
4. **`CAMetalDisplayLink` 单独 A/B**：固定 60 Hz callback、3 drawables，先只改 latency 2→1；稳定后再测 2 drawables。
5. **队列 3→2 最后做**：先测真实帧年龄和生成帧丢失率，避免只丢生成帧却牺牲流畅度。

## 11. 参考来源

### Apple 一手文档 / 源码

1. [S1] Apple WWDC 2026 Session 357：https://developer.apple.com/videos/play/wwdc2026/357/
2. [S2] Apple Metal — What’s new：https://developer.apple.com/metal/whats-new/
3. [S3] `MTLFXFrameInterpolator`：https://developer.apple.com/documentation/metalfx/mtlfxframeinterpolator
4. [S4] `MTLFXSpatialScaler`：https://developer.apple.com/documentation/metalfx/mtlfxspatialscaler
5. [S5] `MTLFXtemporalScaler`：https://developer.apple.com/documentation/metalfx/mtlfxtemporalscaler
6. [S6] Apple GPTK — `using-metalfx-frame-interpolation/SKILL.md`：https://raw.githubusercontent.com/apple/game-porting-toolkit/main/game-porting-skills/skills/using-metalfx-frame-interpolation/SKILL.md
7. [S7] Apple GPTK — `present-thread.md`：https://raw.githubusercontent.com/apple/game-porting-toolkit/main/game-porting-skills/skills/using-metalfx-frame-interpolation/references/present-thread.md
8. [S8] Apple GPTK — `presenting-metal-drawables/SKILL.md`：https://raw.githubusercontent.com/apple/game-porting-toolkit/main/game-porting-skills/skills/presenting-metal-drawables/SKILL.md
9. [S9] Apple GPTK — `frame-pacing.md`：https://raw.githubusercontent.com/apple/game-porting-toolkit/main/game-porting-skills/skills/presenting-metal-drawables/references/frame-pacing.md
10. [S10] `CAMetalDisplayLink.preferredFrameLatency`：https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/preferredframelatency
11. [S11] `CAMetalDisplayLink.Update`：https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/update
12. [S12] Managing your game window for Metal in macOS：https://developer.apple.com/documentation/metal/managing-your-game-window-for-metal-in-macos
13. [S13] Apple WWDC 2025 Session 209：https://developer.apple.com/videos/play/wwdc2025/209/
14. [S14] Apple WWDC 2025 Session 211：https://developer.apple.com/videos/play/wwdc2025/211/
15. [S15] `VTLowLatencySuperResolutionScalerConfiguration`：https://developer.apple.com/documentation/videotoolbox/vtlowlatencysuperresolutionscalerconfiguration
16. [S15b] Apple GPTK — `setting-up-macos-window/SKILL.md`：https://raw.githubusercontent.com/apple/game-porting-toolkit/main/game-porting-skills/skills/setting-up-macos-window/SKILL.md

### 独立测量

17. [S16] Digital Foundry — DLSS 4 hands-on：https://www.digitalfoundry.net/articles/digitalfoundry-2025-hands-on-with-dlss-4-on-nvidias-new-geforce-rtx-5080
18. [S17] Digital Foundry — Lossless Scaling frame generation tested：https://www.digitalfoundry.net/articles/digitalfoundry-2024-frame-generation-from-a-third-party-app-lossless-scaling-tested

### 论文 / 厂商

19. [S18] GFFE — G-buffer Free Frame Extrapolation for Low-latency Real-time Rendering：https://arxiv.org/html/2406.18551v1
20. [S19] IFRVP — Real-time Video Prediction With Fast Video Interpolation Model and Prediction Training：https://arxiv.org/html/2503.23185v2
21. [S20] Meta — Asynchronous Spacewarp：https://developers.meta.com/vr/documentation/native/pc/asynchronous-spacewarp
22. [S21] Outatime — Speculation for Low-Latency Cloud Gaming：https://www.microsoft.com/en-us/research/wp-content/uploads/2016/02/p151-lee.pdf

### 本地实证

23. [S22] `Sources/PS5Stream/Renderer.swift:222,237,241-249,330,373,754,911`；`Sources/PS5Stream/FrameInterpolator.swift:197-222`；`Sources/PS5Stream/main.swift:35,173-174`；`Tools/make-app.sh:32,37`；本地 `CAMetalLayer().isOpaque` 与 VideoToolbox 能力探针。

24. [S23] `CAMetalLayer.framebufferOnly`：https://developer.apple.com/documentation/quartzcore/cametallayer/framebufferonly
25. [S24] Apple `managing-your-game-window-for-metal-in-macos`：https://developer.apple.com/documentation/metal/managing-your-game-window-for-metal-in-macos

---

## 附录 A：评审记录模板

建议评审 AI 按下面格式回复，方便对比：

```text
C1（插值增加延迟）：同意 / 反对 / 不确定
理由：
缺失证据：

C2（超分不直接降延迟）：同意 / 反对 / 不确定
理由：
缺失证据：

C3（无公开 late-latch）：同意 / 反对 / 不确定
理由：
缺失证据：

C4（preferredFrameLatency=1 还有约 1 帧）：同意 / 反对 / 不确定
理由：
缺失证据：

你认为被遗漏的 Apple API / 论文：
你认为最值得先做的实验：
```

## 附录 B：本轮没有做的事

- 没有修改任何产品代码；
- 没有提交 git；
- 没有跑完整的端到端延迟测量；
- 没有用 Metal HUD 验证 direct-to-display；
- 没有实现 `CAMetalDisplayLink` 迁移；
- 没有实现论文外推原型。

这些都属于下一步实验，不是本文结论。

---

## 12. 输出档位与超分选项（产品建议）

把超分做成显式选项是对的，但**不建议用“2× / 4×”作为用户界面单位**，因为倍数依赖源分辨率，而且容易和“1440p / 4K”混淆：

- 1080p ×2 = 3840×2160（4K），不是 1440p；
- 1080p → 1440p 是 1.33×，不是 2×；
- 1080p ×4 = 7680×4320（8K），不是 4K；4× 只有在 540p 源上才等于 4K，而 PS5 串流不会给 540p；
- 当前 `Neural HQ/Fast` 是固定 2× 网络（`Renderer.swift:156-158`），并没有 4× 网络；`targetSize` 又把输出绑到窗口 backing size（`Renderer.swift:642-646`）。

更稳的设计是拆成两个显式选项：

1. **输出目标**：`自动（窗口） / 1080p / 1440p / 2160p`，并 cap 到面板/窗口，绝不输出超过显示尺寸。
2. **超分器**：`Neural HQ / Neural Fast / MetalFX / Lanczos`，保持现在的显式选择。

这样“2×/4×”变成内部推导，而不是用户要心算的承诺：

- 1080p 源 → 4K 目标：2×，当前 FSRCNNX 的自然场景；
- 1080p 源 → 1440p 目标：1.33×，用 MetalFX/Lanczos 更便宜；FSRCNNX 仍先跑 2× 到 4K 再缩到 1440p，省不到网络算力；
- 720p 源 → 1440p 目标：2×，这是低延迟档最自然的组合，网络和输出都更轻；
- 720p 源 → 4K 目标：需要 3×，当前没有原生 3× 网络；4× 再缩回 4K 只会更贵。

如果要做“低延迟/画质”预设，建议：

- **画质**：4K + Neural HQ + Motion 60；
- **平衡**：1440p + MetalFX/Lanczos + Motion 60；
- **低延迟**：1080p 原生 + Motion Off（或 720p 源 + 2× 到 1440p）。

面板上应显示“源 1920×1080 → 输出 2560×1440（1.33×）· MetalFX · GPU x.x ms”，而不是只显示“2×/4×”。这样用户能直接看到真实成本和真实分辨率。
