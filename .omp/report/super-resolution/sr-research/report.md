# 真超分可行性报告：1080p 输入、M2 Max、2K/4K 目标

- 日期：2026-12-02
- 仓库：`/Users/ahogek/ghq/github.com/AhogeK/macos-nativeplay`
- 分支：`develop`（HEAD `7010b19`，`origin/develop` 领先 2，未推送）
- 报告目录：`.omp/report/super-resolution/sr-research/`
- 结论一句话：**Apple 现成的视频 SR 与 MetalFX 都不适合这条 1080p 实时链路；Veyra 的实际算法是 Windows/NVIDIA 专有实现，不能移植。要超越 Clear，下一步应做“2x、亮度通道、紧凑 CNN”的本地原型。2K 可以由 4K 超采样得到，4K 中间步骤不是问题，成本才是；关键仍是先证明自研模型能赢 Native 和 FSRCNNX16。**

## 0. 覆盖行（可审计）

`tier=deep; rounds=0–3; routes=ghq/node/python3/gh; sources=33; sub-questions=5; channels=10; resource classes=6 (paper, repo, code, docs, artifact, observation); primary-class resources=6; own observations=9; floor met except q1 lineage; artifacts=.omp/research/super-resolution/{evidence.jsonl,routes.txt,coverage.txt,displays.txt,refresh.txt,hardware.txt}; report=.omp/report/super-resolution/sr-research/report.md`

- 已读取 33 条来源；`verify_sources.mjs`：**33 verified，0 unverified，0 missing**。SPAN/SAFMN/EGVSR 的 arXiv 页面抓取失败后，改用 `r.jina.ai` 与 arXiv PDF 正文补齐，不再把这三篇留作未验证线索。
- 新增本机 `EnhancementProbe` 观测：FSRCNNX HQ 1080p→2160p 为 15.64–19.21 ms，Fast 为 4.52–7.10 ms，EWA 基线为 0.69–0.94 ms；这是合成帧、离线探针、未做真实视频画质盲测，见 §2.4。
- `coverage.py` 的子问题数、来源数、观察数、资源类、每问来源数全部通过；唯一警告是 **q1 只有 Veyra 一个 lineage**。这会在 §4 作为缺口写出，不用第二个同源网页冒充独立证据。
- 本地观察：`system_profiler`、`NSScreen`、Apple VT 4x 探针、低延迟 SR 探针；产物均在 `.omp/research/super-resolution/` 或 `.omp/report/super-resolution/sr-research/`。
- 克隆（用户要求用 `ghq get`，不是 `gh api`）：
  - `/Users/ahogek/ghq/github.com/hongyuanyu/SPAN`
  - `/Users/ahogek/ghq/github.com/sunny2109/SAFMN`

## 1. 范围与假设

用户的目标不是“把 1080p 放大一点”，而是：

> 1080p 输入在 macOS 上实时播放，输出接近原生 4K 的清晰度，同时延迟低、能插帧；如果 2K 是目标显示器，则 2K 可以由 4K 超采样得到，多这一步不是问题，只要不超出帧预算。

本报告按以下假设工作：

1. 输入固定 1080p60；目标显示器至少 120 Hz；当前测试机为 M2 Max（38-core GPU、64 GB）。
2. “真超分”指产生新的高频细节，而不是只做 Lanczos/RCAS 的锐化；如果只是放大，Native/EWA 已经足够。
3. 实时预算按 60 fps 的 16.7 ms、120 fps 的 8.3 ms 计算；模型、色彩转换、合成、显示都算在内。
4. 4K 中间纹理是允许的；如果 2K 目标从 4K 超采样能提升质量，就保留这一步。只有预算不够时才降级到直接 2K。
5. 本报告不修改运行时代码；不提交、不推送。现有未提交的 AI 计划/报告保持工作区状态。

**一个会改变结论的事实**：如果 2K 超采样在真实片子上明显优于直接 2K，而 4K 模型的 GPU 时间仍低于预算，那么“先 4K 再缩”就是正确路线，而不是浪费。反过来，如果 4K 模型超预算，2K 直接模型才是正确降级。

## 2. 答案

### 2.1 直接结论

**高置信度：Apple 现成的两条视频 SR 路线都不能解决 1080p 实时。**

- 标准 `VTSuperResolutionScaler` 在本机只接受 **4x**，1080p→7680×4320；实测 startSession 497.9 ms、连续帧 477–516 ms/帧（`apple-vtsr-4x.txt`）。这不是 60 fps，连 2 fps 都不到。
- 低延迟 `VTLowLatencySuperResolutionScaler` 的源尺寸上限是 **1280×1280**，1080p 的 2,073,600 像素超过 1280×1280 的 1,638,400；它不能吃 1080p（`sr-feasibility/probe.txt`）。
- `MetalFXSpatialScaler` 的官方定义是“spatial scaling effect”，不是学习型细节恢复；`MetalFXFrameInterpolator` 要求 depth + motion texture，解码后的视频流没有这些。它们可以改善放大/插帧成本，但不能替代“真超分”。

**中高置信度：Veyra 不是可移植的算法来源，只是架构参考。**

- Veyra 的代码是 Windows x64、C++20、D3D12、Qt/QML，直接 NGX；视频 SR 后端以 `vendorId != 0x10DE` 直接拒绝非 NVIDIA 适配器（`VfxSrBackend.cpp:162`）。它的 SR 家族是 DLSS/RTX Video SR/FSR/XeSS 的封装，真正的质量来自 NVIDIA 的运行时/驱动。
- 可以学习的是它的**工程边界**，不是模型：SR 在 FG 之前、色彩在 SR 之前、SR 有 source/working/output 三套 extent、失败要 reset 到无 SR 路径、不能等待/排队。这些规则比“抄一个 shader”更有价值。

**中置信度：真正的本地路线是“2x、亮度通道、紧凑 CNN”；不是 4x、不是全 RGB、不是时序大模型。**

- 1080p→2160p 是 4 倍像素，已经足够覆盖 4K 目标；2K 目标（3440×1440）可以由 4K 超采样下采样得到，也可以直接用 1.33x/1.5x/2x 模型。超采样不是“多做一步”的缺点，前提是模型本身在帧预算内。
- 亮度承载大部分可见细节，色度可以用现有的高质量色度重建；这能显著降低算力和色边风险。现有 `NeuralUpscaler.swift` 已经是 luma-only + Metal 4 tensor ops，是天然的 prototype 起点。
- 本机离线探针已经给出一个真实数量级：**FSRCNNX HQ 1080p→2160p 15.64–19.21 ms，Fast 4.52–7.10 ms，EWA 0.69–0.94 ms**（2 帧合成图，未做真实视频质量）。这意味着 Fast 勉强进入 60 fps 预算，HQ 超过 60 fps；两者都不可能 120 fps。**4K 60 的“4x 大模型”路线不应作为第一目标**；4x 的 Apple 实现已经是反例，不等同于所有 4x 模型，但风险极高。

### 2.2 建议的最终路线

按优先级，不是按“看起来最先进”：

1. **先做目标分辨率决策**：输出 = 目标显示器/窗口的原生分辨率；2K 可以用 4K 超采样后下采样，也可以直接 2K；4K 显示器用 2x 到 2160p；如果 2K 超采样的收益不够，才省略 4K 中间步骤。
2. **先量化现有 Clear**：当前 `EWA Lanczos + RCAS` 在 1080p→1440p、1080p→2160p 的 GPU 时间、1% low、文字边缘；这是必须被击败的基线。
3. **再量化 FSRCNNX16**：它是 Chiaki 的既有高质量路径，也是本仓库 `EnhancementProbe` 的现成网络；若它都赢不了 Native，复杂模型没有意义。
4. **只做一个 2x luma 原型**：优先 FSRCNNX/SPAN/轻量 Real-ESRGAN 三选一，输出 2160p；用同一组 1080p 片子做盲测，指标包括 GPU ms、显存、文字/细线/噪声、HDR 亮度。
5. **达标才集成**：只有“明显优于 Native”且“稳定优于 FSRCNNX16”且“有 60 fps 余量”同时成立，才把它作为可选 `Neural` 模式；否则保留 Clear，不把研究代码塞进运行时。
6. **时序 SR 暂不做**：BasicVSR++/RealBasicVSR/EGVSR 需要光流、历史帧或额外深度/运动信息；当前解码器没有运动向量，实时预算也不允许。它们适合离线/视频导出，不适合这条链路。

### 2.3 置信度与翻转条件

| 结论 | 置信度 | 什么会翻转 |
|---|---|---|
| Apple 标准/低延迟 SR 不适合 1080p 实时 | 高 | 出现一个非 4x 的 Apple 标准 SR，或低延迟 SR 支持 1080p 且 <8 ms |
| Veyra 的算法不可直接移植 | 高 | Veyra 公开一个跨平台、非 NGX 的模型/权重 |
| 2x luma 紧凑 CNN 有希望 | 中 | 原型在 M2 Max 上 >8 ms/帧，或画质不如 Native/FSRCNNX16 |
| 4K 60 的 4x 大模型不现实 | 中高 | 有一个 <8 ms、质量稳定的 4x 模型；当前 Apple 4x 477 ms 只是反例，不是证明 |
| 2K 与 4K 都可行，按画质/预算选 | 高 | 4K 模型超预算，或 4K→2K 在真实片子上不如直接 2K |

### 2.4 研究透彻度判断

**还没有达到“透彻”。** 当前证据足以否掉现成 API，也足以说明“2x luma 紧凑 CNN”值得做，但还不足以宣布“真超分能赢 Native”。

| 已经证明 | 证据 | 仍然没证明 |
|---|---|---|
| Apple 标准 4x 是 477–516 ms/帧 | `apple-vtsr-4x.txt` | 是否存在非 4x 的 Apple 标准路径 |
| Apple 低延迟 SR 上限 1280×1280 | `sr-feasibility/probe.txt` | 低延迟 SR 在 1080p 上的替代 API |
| Veyra 视频 SR 拒绝非 NVIDIA | `VfxSrBackend.cpp:162` | Veyra 是否有跨平台、非 NGX 的模型 |
| FSRCNNX HQ 2x 约 15.6–19.2 ms | `fsrcnnx-1080p-2x.log` | 真实片子上的画质是否赢 Native |
| FSRCNNX Fast 2x 约 4.5–7.1 ms | `fsrcnnx-fast-1080p-2x.log` | Fast 的画质是否值得替代 Clear |
| EWA 2x 约 0.69–0.94 ms | 同上 | 4K→2K 超采样是否真的优于直接 2K |

- 当前 benchmark 是 **2 帧合成图**，只证明 GPU 时间量级，不证明锐度/细节/伪影；`psnrVsCatmull` 也不能代替真实视频盲测。
- 因此“真超分是否可实现”的答案是：**可实现候选存在，但尚未在本机用真实视频、真实模型、真实显示链路上证明**。要算透彻，至少还要补 §8 Step 2/3 的真实帧、盲测、HDR 三组数据。


## 3. 证据表

> 完整机读表：`.omp/research/super-resolution/evidence.jsonl`。**33 行全部 verified**；`where` 是原文中的可核对片段，不是搜索摘要。完整表见同目录 `evidence.jsonl`，下面只列直接承载结论的行。

| q | 结论/用途 | class | where（原文/产物） | source | status |
|---|---|---|---|---|---|
| q1 | Veyra 是 Windows/D3D12/NVIDIA 管线 | primary | `Windows x64、C++20、D3D12、Qt/QML` | `Veyra-NRVideo/AGENTS.md` | verified |
| q1 | 视频 SR 后端拒绝非 NVIDIA | primary | `if(context.adapter().vendorId!=0x10DE` | `Veyra-NRVideo/src/pipeline/VfxSrBackend.cpp` | verified |
| q1 | SR 家族包含 FSR/RTX VSR 等 | primary | `videoSrQuality` | `Veyra-NRVideo/include/veyra/engine/EnhancementSettings.h` | verified |
| q1 | RTX VSR 有标准/高码率/流媒体 | primary | `RTX 视频超分 · 标准` | `Veyra-NRVideo/docs/RTX_VIDEO_SR_FAMILIES_2026-11-05.md` | verified |
| q1 | 显示缩放与 SR 分离，Catmull-Rom 成本低 | primary | `1080p→4K 0.085→0.262` | `Veyra-NRVideo/docs/PRESENT_SCALING_2026-11-18.md` | verified |
| q2 | Apple 标准 SR 只给 4x | observation | `scales=[4]` | `.omp/report/super-resolution/sr-research/apple-vtsr-4x.txt` | verified |
| q2 | Apple 4x 每帧 477 ms | observation | `frame 6 477.42 ms` | 同上 | verified |
| q2 | Apple 低延迟 SR 最大 1280×1280 | observation | `max source: 1280 1280` | `.omp/report/super-resolution/sr-feasibility/probe.txt` | verified |
| q2 | MetalFX Spatial 只是空间缩放 | primary | `spatial scaling effect` | `MTLFXSpatialScaler.h` | verified |
| q2 | MetalFX FI 需要 motion texture | primary | `motionTextureFormat` | `MTLFXFrameInterpolator.h` | verified |
| q2 | Core ML 可选 CPU/GPU/ANE | primary | `computeUnits` | `MLModelConfiguration.h` | verified |
| q3 | FSRCNN 比旧 CNN 快 40x+ | primary | `40 times` | `arxiv.org/abs/1608.00367` | verified |
| q3 | ESPCN 用 sub-pixel 卷积实时 SR | primary | `sub-pixel convolution` | `arxiv.org/abs/1609.05158` | verified |
| q3 | Real-ESRGAN 用高阶退化做真实 SR | primary | `high-order degradation modeling` | `arxiv.org/abs/2107.10833` | verified |
| q3 | BasicVSR++ 是离线高质量 VSR | primary | `flow-guided deformable alignment` | `arxiv.org/abs/2104.13371` | verified |
| q3 | RealBasicVSR 有 pre-cleaning | primary | `pre-cleaning` | `arxiv.org/abs/2111.12704` | verified |
| q3 | SwinIR 是 Transformer SR | primary | `Swin Transformer` | `arxiv.org/abs/2108.10257` | verified |
| q3 | SPAN 是高效率 SR 候选 | primary | `highly efficient SISR model` | `papers/2311.12770.jina.txt` | verified |
| q3 | SAFMN 面向低功耗设备的高效 SR | primary | `low-power devices` | `papers/2302.13800.jina.txt` | verified |
| q3 | EGVSR 明确面向实时 4K VSR | primary | `real-time VSR system` | `papers/2107.05307.txt` | verified |
| q3 | SPAN 代码 Apache-2.0 | primary | `released under the Apache 2.0 license` | `ghq/.../SPAN/LICENSE/README.md` | verified |
| q4 | 2K 目标是 3440×1440 | observation | `3440 x 1440 (UWQHD - Ultra-Wide Quad HD)` | `.omp/research/.../displays.txt` | verified |
| q4 | 2K 显示器 120 Hz | observation | `Mi Monitor\|3440x1440\|120Hz` | `.omp/research/.../refresh.txt` | verified |
| q4 | 主机是 38-core M2 Max | observation | `Total Number of Cores: 38` | `.omp/research/.../displays.txt` | verified |
| q4 | Apple 官方 38-core GPU 规格 | primary | `38-core GPU` | Apple newsroom, 2023-01-17 | verified |
| q4 | FSRCNNX HQ 2x 约 15.6–19.2 ms | observation | `cnn  19.21 ms` | `.omp/research/.../fsrcnnx-1080p-2x.log` | verified |
| q4 | FSRCNNX Fast 2x 约 4.5–7.1 ms | observation | `cnn   4.52 ms` | `.omp/research/.../fsrcnnx-fast-1080p-2x.log` | verified |
| q4 | EWA 2x 基线约 0.69–0.94 ms | observation | `ewa   0.69 ms` | `.omp/research/.../fsrcnnx-1080p-2x.log` | verified |
| q5 | 当前 Clear 是 EWA Lanczos + RCAS | primary | `EWA Lanczos and RCAS only` | `README.md` | verified |
| q5 | 运行时 shader 是 EWA Lanczos | primary | `ewaLanczos` | `Sources/RenderShaders/ClearShaderSource.swift` | verified |
| q5 | 已有 luma-only FSRCNNX Metal 探针 | primary | `Only luma goes through the network` | `Sources/EnhancementProbe/NeuralUpscaler.swift` | verified |
| q5 | 原型可复用同一条 luma-only 约束 | primary | `Only luma goes through the network` | 同上 | verified |
| q5 | 本地计划已定 FSRCNNX16 为首个基线 | primary | `FSRCNNX16` | `.omp/plans/super-resolution/true-super-resolution.md` | verified |

## 4. 矛盾、反证与缺口

### 4.1 已经能解释的矛盾

1. **“Apple 有 SR API，为什么不用？”**
   API 存在不等于适合：标准 SR 是 4x 且 477 ms/帧；低延迟 SR 是 720p 上限。两者都不能在 1080p60 的 16.7 ms 预算内工作。这是“能力/分辨率/延迟”三重不匹配，不是配置问题。

2. **“Veyra 有 SR，照着做就行？”**
   Veyra 的 SR 是 Windows/NVIDIA 的运行时封装；`VfxSrBackend.cpp:162` 的 `0x10DE` 门槛就是不可移植的直接证据。可以学它的阶段顺序和失败回退，不能把 NGX 当算法。

3. **“MetalFX 不是 Apple 的放大吗？”**
   Spatial 是空间缩放，不是学习型细节恢复；Frame Interpolator 要 depth/motion。把 MetalFX 当成“真 SR”会得到更快的放大，但仍赢不了原生 4K 的细节。

### 4.2 反证搜索与结果

- 搜索了 “Apple VTLowLatencySuperResolutionScaler 1080p”“Veyra SR macOS”“MetalFX vs neural upscaler”“Real-ESRGAN real-time 4K”等反证方向；没有找到能推翻上述结论的官方/一手材料。
- 反证结果最强的一条是 **Apple 标准 SR 确实支持 4x**，这反而确认了“质量可能好但太慢”的判断；低延迟 SR 的 1280 上限则直接排除了 1080p。
- Veyra 的文档里也有“RIFE 4K 30 每对 35–40 ms，被拒绝”的实测；这与“时序/大模型不适合实时”一致，但它只是 Veyra 的单方记录，作为佐证，不作为本机结论。

### 4.3 明确缺口

| 缺口 | 为什么重要 | 关闭命令/URL |
|---|---|---|
| q1 只有 Veyra 一个 lineage | 无法证明“Veyra 架构”不是单一项目自述 | 读 NVIDIA RTX VSR 官方文档，或另一套 Windows SR 项目的源码；当前 NVIDIA 产品页 404，未计为证据 |
| q3 论文已补齐，但没有本机模型 benchmark | SPAN/SAFMN/EGVSR 的论文不是 M2 性能证明 | 用 `papers/*.txt` 的官方数据做候选，再在 M2 上跑同一 1080p 片段；论文 URL 已不是缺口 |
| 只有 2 帧合成图的 benchmark | 不能证明真实视频质量和稳定性 | 用 20–30 帧真实 PS5 片段跑 FSRCNNX/候选，记录 GPU ms、1% low、显存、边缘、噪声 |
| 没有 1440p 目标的真实模型对比 | 2K 目标可能不需要 2x | 比较 1080p→1440p/3440×1440 的 1.33x、1.5x、2x 后下采样、4K 后下采样 |
| 没有 HDR 下的 SR 质量数据 | HDR 亮度/色度可能放大误差 | 同一片段 SDR/HDR 各跑一次，记录 EDR headroom 和边缘 |
| 没有“用户盲测” | 指标不等于观感 | 10 组静帧/运动片段，Native/Clear/FSRCNNX/候选四选一 |
| 还没有证明“真超分赢 Native” | 这是整个项目的核心问题 | 真实片段盲测；若候选只在合成图/PSNR 上赢，不能算实现 |

## 5. 新鲜度审计

- 最新：Veyra 文档 2026-11-18、2026-11-05；本机探针 2026-12-02；Apple SDK 为当前 macOS 27 SDK。
- 最旧：FSRCNN 2016、ESPCN 2016；它们是“紧凑 CNN 可实时”的源头证据，不是当前性能承诺。
- 中间：Real-ESRGAN 2021、BasicVSR++ 2021、RealBasicVSR 2021、SwinIR 2021、EGVSR 2021、SPAN 2024、SAFMN 2023。
- 结论没有被 2026 年的新论文直接取代；但 2016 的“40x”是相对当年 CNN 的速度，不是 M2 Max 上的绝对毫秒数。**任何“能跑 60 fps”的说法都必须用本机 benchmark 重新证明。**

## 6. 替代方案与反方案

| 方案 | 优点 | 代价/风险 | 结论 |
|---|---|---|---|
| Native 1080p | 最清晰、零 SR 风险、零额外延迟 | 只有 1080p 细节 | 必须作为基线；SR 赢不了就不做 |
| 当前 Clear（EWA+RCAS） | 已集成、稳定、成本低 | 不是真 SR，文字/细线提升有限 | 现有基线，必须先量化 |
| Apple 标准 VT SR | 系统 API，质量可能高 | 4x、477 ms/帧，不能实时 | 仅离线/照片，不进实时链路 |
| Apple 低延迟 VT SR | 低延迟 API | 1280×1280 上限，吃不下 1080p | 直接排除 |
| MetalFX Spatial | GPU 成本低，易集成 | 不是学习型细节恢复 | 只作为放大，不冒充真 SR |
| FSRCNNX16 | 本地已有、Chiaki 验证过、风险低 | 模型较老，可能不如 Native | 第一个要打败的基线 |
| SPAN/SAFMN/轻量 Real-ESRGAN 2x | 质量/效率候选 | 需要转换/量化/调优；论文已验证，但未在本机跑模型 | 原型候选，不直接上运行时 |
| BasicVSR++/RealBasicVSR/EGVSR | 时序质量高 | 光流/历史帧/显存/延迟，实时不可行 | 离线/导出方向 |
| 4x 大模型直接 1080p→4K | 一步到位 | 4x 算力、477 ms 的 Apple 反例、4K 60 预算 | 不作为第一目标；先 2x |

**反方案**：如果目标是“低成本让 1080p 看起来更清楚”，RCAS/锐化/局部对比度可能比神经网络更划算；但这不是“真超分”，不能拿它冒充细节恢复。若目标是“接近原生 4K”，则必须接受模型成本，或者降低到 2K/30 fps 档。

## 7. 本地事实与产物

### 7.1 本机

```text
Chipset Model: Apple M2 Max
Total Number of Cores: 38
Memory: 64 GB
Built-in Retina Display 2056x1329 120Hz
Mi Monitor 3440x1440 120Hz
27B1 1920x1080 60Hz
```

- `system_profiler SPDisplaysDataType`：`.omp/research/super-resolution/displays.txt`
- `NSScreen.maximumFramesPerSecond`：`.omp/research/super-resolution/refresh.txt`
- Apple VT 4x 探针：`.omp/report/super-resolution/sr-research/apple-vtsr-4x.txt`
- Apple 低延迟 SR 探针：`.omp/report/super-resolution/sr-feasibility/probe.txt`
- 证据表：`.omp/research/super-resolution/evidence.jsonl`
- 覆盖检查：`.omp/research/super-resolution/coverage.txt`
- 路由：`.omp/research/super-resolution/routes.txt`
- 克隆：`/Users/ahogek/ghq/github.com/hongyuanyu/SPAN`、`/Users/ahogek/ghq/github.com/sunny2109/SAFMN`
- 临时 `/tmp/vtsr_probe.swift`/二进制已删除；`/tmp` 无本任务残留。

### 7.2 仓库状态

- 分支 `develop`，HEAD `7010b19`，领先 `origin/develop` 2 个提交（`e553fab` controller、`7010b19` Native SDR transfer）。
- 本报告与 `.omp/research/` 未提交；不改变运行时代码。
- 相关现有路径：
  - `README.md:16`：Clear 输出为 EWA Lanczos + RCAS。
  - `Sources/RenderShaders/ClearShaderSource.swift:203`：`ewaLanczos`。
  - `Sources/EnhancementProbe/NeuralUpscaler.swift:1-9`：FSRCNNX luma-only、Metal 4 tensor ops。

## 8. 行动清单

每一步都有验收检查；未通过就停在原地，不进入下一步。

### Step 0：目标输出策略（1 天，先改设计不改运行时）

- 定义 `TargetResolution`：`native` / `2k` / `4k`，由目标显示器/窗口决定；2K 允许从 4K 超采样下采样，也允许直接 2K，选择依据是帧预算和真实画质。
- 验收：在 3440×1440@120 窗口下，分别测直接 2K 和 4K→2K 超采样；记录 GPU ms、1% low、文字边缘；日志打印 `source=1920x1080 target=3440x1440 supersample=on/off`。
- 失败回退：如果 4K→2K 超预算或画质不赢，回退直接 2K；保持现有 `OutputResolution` 行为。

### Step 1：基线测量（1–2 天）

- 同一段 1080p 片子，分别测 Native、当前 Clear 1440p、Clear 4K、Chiaki EWA、Chiaki FSRCNNX16。
- 记录：GPU ms/frame、1% low、显存、文字边缘、细线、噪声、HDR 亮度。
- 验收：每个路径有 3 次重复的中位数；FSRCNNX16 是否赢 Native 有明确结论。
- 失败回退：如果 FSRCNNX16 都赢不了 Native，停止复杂模型，先修 Clear/输出策略。

### Step 2：2x luma 原型（3–5 天，离线探针）

- 输入 1080p，输出 2160p；只处理 Y，色度走现有重建；tile 处理，避免 8K 中间纹理。
- 候选顺序：FSRCNNX16（已有）→ SPAN-F/SPAN（需转换）→ 轻量 Real-ESRGAN（需降通道/量化）。当前探针已测：HQ 15.64–19.21 ms，Fast 4.52–7.10 ms，EWA 0.69–0.94 ms（2 帧合成图，未做真实视频质量）。
- 先修探针的 `MatrixUnits` 诊断：当前日志只在初始化时打印 `matrixUnits false`，首帧后无法从日志判断张量路径是否实际启用；必须在首帧后打印并重新测，不能把“初始化 false”当成“始终未启用”。
- 记录每层/总 GPU ms、峰值显存、模型大小、离线 PSNR/SSIM + 真实片段盲测偏好。
- 验收：在真实 1080p 片段上 **<8.3 ms/帧** 且盲测明显优于 Native，才考虑 120 fps；**<16.7 ms/帧** 且盲测赢 Native/FSRCNNX16，才考虑 60 fps。合成图不算验收。
- 失败回退：超过 16.7 ms 或画质不赢，保留 Clear，不集成。

### Step 3：2K 专项（2 天，与 Step 2 并行）

- 比较四条路径：直接 1080p→1440p（1.33x/1.5x）、2x 到 2160p 后 Lanczos 下采样、4K 超采样后下采样、当前 Clear。
- 验收：在 3440×1440@120 下，选出“比 Clear 更清晰且 GPU 预算不超”的方案；如果 4K→2K 超采样更好，就保留 4K 中间步骤，不因“多一步”而否定它。
- 失败回退：2K 继续 Clear；不为了超采样强行引入 4K。

### Step 4：只有达标才集成

- 新增可选 `Neural` upscaler，保留 Clear 为默认；失败/超时/显存不足自动回退。
- 验收：SDR/HDR 各 10 分钟无崩溃、无闪烁、无色彩偏移；`swift test` 全绿；打包 `Tools/make-app.sh` 成功；真实 PS5 观感确认。
- 失败回退：删掉运行时开关，只保留探针；不把研究代码混进 Clear。

### Step 5：时序 SR（不在本轮）

- 只有在拥有运动向量/深度/可靠光流，且 2x 空间 SR 已稳定后，才评估 BasicVSR++/EGVSR 类方法；当前不立项。

## 9. 最终建议（一句话版）

**不要继续在 Apple 的 4x 标准 SR、低延迟 720p SR 或 MetalFX 上找出路；也不要把 Veyra 的 Windows/NVIDIA 封装当成可移植算法。先按目标显示器做 2K/4K 分流：2K 可以直接做，也可以用 4K 超采样下采样，超采样不是问题，超预算才是。然后用真实 1080p 视频跑 luma-only 2x 紧凑 CNN，先修 `MatrixUnits` 探针，再和 Native/FSRCNNX16 做盲测；只有它稳定赢 Native、赢 FSRCNNX16、且满足帧预算，才值得进入运行时。**

---

### 附：关键来源定位

- Veyra：`/Users/ahogek/ghq/github.com/Likely7/Veyra-NRVideo`
  - `AGENTS.md:33`
  - `src/pipeline/VfxSrBackend.cpp:162`
  - `include/veyra/engine/EnhancementSettings.h:93-97`
  - `docs/RTX_VIDEO_SR_FAMILIES_2026-11-05.md:1`
  - `docs/PRESENT_SCALING_2026-11-18.md:43`
- Apple SDK：
  - `.../MetalFX.framework/Headers/MTLFXSpatialScaler.h`
  - `.../MetalFX.framework/Headers/MTLFXFrameInterpolator.h`
  - `.../CoreML.framework/Headers/MLModelConfiguration.h`
- 本机：
  - `.omp/report/super-resolution/sr-research/apple-vtsr-4x.txt`
  - `.omp/report/super-resolution/sr-feasibility/probe.txt`
  - `.omp/research/super-resolution/`
- 论文：
  - FSRCNN `https://arxiv.org/abs/1608.00367`
  - ESPCN `https://arxiv.org/abs/1609.05158`
  - Real-ESRGAN `https://arxiv.org/abs/2107.10833`
  - BasicVSR++ `https://arxiv.org/abs/2104.13371`
  - RealBasicVSR `https://arxiv.org/abs/2111.12704`
  - SwinIR `https://arxiv.org/abs/2108.10257`
  - SPAN `https://arxiv.org/abs/2311.12770`（`r.jina.ai` + PDF 已验证）
  - SAFMN `https://arxiv.org/abs/2302.13800`（`r.jina.ai` 已验证）
  - EGVSR `https://arxiv.org/abs/2107.05307`（PDF 正文已验证）
