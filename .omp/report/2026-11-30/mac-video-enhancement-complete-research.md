# Mac 端 1080p60 SDR/HDR 超分与画质增强：完整研究报告（专家修订版）

日期：2026-11-30  
状态：研究整合 + 专家修正完成；Stage 0 实现准备中；未修改 `Renderer`。  
基线：`PS5Stream` 已封板 HDR10 + 低延迟路径（commit `0040146`、`ba9acbd`）。  
前序材料：`.omp/report/2026-11-30/mac-video-enhancement-research.md`、`mac-video-enhancement-probes.txt`。

## 0. Coverage

- 整合前序标准档调研的 **27 个实际打开来源**：Apple 官方文档/WWDC、本机 SDK 头文件、本机 runtime probe、GitHub 源码、论文、社区手册。
- 本轮补充本机 SDK 检查：`MTL4MachineLearningCommandEncoder.h`、`VTFrameProcessor_LowLatencyFrameInterpolation.h`。
- 覆盖对象：**SDR BT.709 与 HDR10 Rec.2020/PQ 两条输入路径**。
- 未覆盖：真实 PS5 素材的 400% 画质 A/B、ArtCNN/FSRCNNX/写实模型的 M2 Max 实测、XDR 实机色准。
- 结论只对 **M2 Max + macOS 27.2 + 1080p60** 负责；外接屏只影响最终视口，不影响超分档位。

## 1. Scope 与目标

把 PS5 的 1080p60 串流变得“真正更精细”，SDR 和 HDR 都要覆盖：

- SDR：BT.709，8-bit，当前走 8-bit `420v`。
- HDR：Rec.2020/PQ，10-bit `x420`，当前走 EDR。
- **超分按倍率/标准目标分辨率工作，不按显示器物理分辨率工作**：
  - 原生：`1920×1080`
  - 1440p：`2560×1440`（1.33×）
  - 2160p：`3840×2160`（2.0×）
- `presentReady` 只负责把定尺寸 ReadyTexture 适配到 drawable 视口（XDR 4112×2313、2K 2560×1440、带鱼屏 3440×1440）。
- 当前低延迟模式总延迟约 **3.7 ms**。
- 门禁分两档：低延迟主力新增 p95 **≤ 5–6 ms**；画质优先档 p95 **≤ 8–10 ms**。
- 不得破坏 HDR EDR 标定、60 fps、暂停/内存安全、关闭开关后的回退。

## 2. 专家修正后的结论

### 2.1 总体架构

**“同一套 `EnhancementPipeline` 底座 + 三档定位清晰的可选模式”**，而不是把所有希望押在一个算法上：

| 档位 | 算法 | 定位 |
|---|---|---|
| 基线 | Catmull-Rom | 永远保留，关闭增强时零回退 |
| 极速清晰 | `MTLFXSpatialScaler` | 0.8–1.2 ms，替代 Catmull 解决边缘发虚；**不补微纹理** |
| 轻量细节 | Metal Compute FP16 Shader-CNN，Luma-only | 2–4 ms，专治 HEVC 涂抹，紧实中高频；零色偏 |
| 写实复原 | Core ML（ANE+GPU）紧凑写实模型 | 4–8 ms，唯一有机会补草地/石材/织物微纹理；需强度/保护 |

### 2.2 四条关键修正

1. **不能单押 ArtCNN**：ArtCNN 是动漫/数字插画训练集，写实 3D 游戏容易“油画/塑料面”。保留它作为 48k 参数速度标杆，但 Stage 0 必须同时测 FSRCNNX（自然图像）和一个紧凑写实模型（SPAN-tiny / realesr-general-x2v3 / Compact-SRVGG 级别）。
2. **HDR Spatial 颜色契约**：`raw PQ` 不能喂 `.hdr`。修正为：
   - SDR / HDR 首选零额外开销：`raw PQ [0,1]` 或 SDR `[0,1]` → `.perceptual`。
   - 物理线性对照：`PQ → Linear (nits/100) → .hdr → Linear → PQ`。
3. **砍掉 SDR `vtsr-sdr`**：1080p 不支持直通，4 块 × 2.0–3.5 ms = 8–14 ms，加切块/羽化直接超预算；仅 8-bit，HDR 无用；meyra 也证明分块 Apple SR 偏软。
4. **Metal 4 延后**：Stage 0 不写 Metal 4 命令队列。小 CNN 用 Metal Compute FP16；中型写实模型先用标准 Core ML（ANE+GPU）验证画质/吞吐；确认瓶颈是 Core ML 同步开销（1–2 ms）后再上 `MTL4MachineLearningCommandEncoder`。

### 2.3 其他裁决

- `MTLFXTemporalScaler` 伪深度/零 jitter：**延后到 Phase 3**，不进 Stage 0/1。
- HUD mask：**接入 Renderer 时再加**；Stage 0 只用测试素材暴露原始文字破损。
- 超分目标按 `1440p`/`2160p` 固定，不按 XDR 4112×2313 设计。

## 3. Apple API 能力矩阵（SDR / HDR 分开看）

| API | SDR | HDR | 本机耗时 | 结论 |
|---|---|---|---|---|
| `VTLowLatencySuperResolutionScaler` | 1080p 不支持，需分块 960×540/1280×720 | **不可用**（仅 8-bit） | 960×540→1080p 2.0–3.5 ms/块 | SDR 也不做主路径；4 块超预算 |
| `VTSuperResolutionScaler` | 4× only | 4× only，10-bit `x420` | 960×540→4K 约 134 ms | 实时 60 fps 不可行 |
| `MTLFXSpatialScaler` | `.perceptual` bgra8；也支持 rgba16f | `.hdr` + rgba16f；`.linear` | 1080p→4112×2313 0.73–1.23 ms；1440p 预计 <0.6 ms | SDR/HDR 都先用；只做空间边缘 |
| `MTLFXTemporalScaler` | 支持，但需 motion/depth/jitter | 支持，无 `colorProcessingMode` | 未测 | Phase 3 伪深度实验 |
| `VTOpticalFlowConfiguration` | 支持 `x420` | 支持 `x420`，10-bit | 未测 | 可生成 2D 光流；不等于 3D motion vector |
| `MTL4MachineLearningCommandEncoder` | 取决于模型 | 取决于模型 | 未测 | 画质过关后再压同步开销 |
| `VTLowLatencyFrameInterpolation` | 1080p 级 | 视配置 | 未测 | 60→120 帧生成，不是超分；后续 |

关键限制：

- `MTLFXSpatialScaler` `.hdr` 做可逆 tone mapping，不是 raw PQ 容器；`raw PQ` 应走 `.perceptual`，物理线性对照走 `.hdr`。
- Temporal 没有 `colorProcessingMode`，SDR/HDR 都要单独验证。
- OpticalFlow 输出 2D 光流，不是引擎 motion vector。

## 4. 按倍率工作的渲染管线

```text
解码 1080p (420v / x420)
  → Pass 1 (preRender): YCbCr → 1080p rgba16Float（SDR BT.709 / HDR PQ）
  → Pass 2 (preRender 超分阶段): 1920×1080 ──[1.33× / 2.0×]──▶ ReadyTexturePool
      1440p: 2560×1440
      2160p: 3840×2160
  → Pass 3 (presentReady 显示适配): ReadyTexture ──[linear/bicubic]──▶ CAMetalLayer drawable
```

要点：

- `ReadyTexturePool` 按 **1440p/2160p 固定尺寸**分配，窗口缩放/跨屏拖动不重建。
- 2160p 槽 `rgba16Float` 约 66.3 MB；1440p 约 29.5 MB；低于 4112×2580 的 85 MB。
- `copyfrag` 目前是 `filter::nearest`（因为之前 1:1）；改为 1440p/2160p 后必须改为 `linear`，下采样到 1440p/窗口时可用轻量 bicubic/Lanczos。
- 2160p 在 1440p 屏/窗口模式是 **SSAA 超采样**：先 2× 重建，再下采样，边缘比直接 1440p 更紧实。
- 1440p 档的 2× CNN 可复用 2160p 输出再下采样，避免维护两套大模型权重；Spatial 原生支持 1.33×，直接输出 2560×1440。

## 5. 模型与实现生态

| 方案 | 训练域 | SDR | HDR | 风险/成本 |
|---|---|---|---|---|
| **ArtCNN C4F32** | 动漫/数字插画 | 可用 | PQ Y 可用 | 写实 3D 易油画/塑料；只作速度标杆 |
| **FSRCNNX 8-0-4-1/16-0-4-1** | 自然图像 | 可用 | luma | 偏锐化；历史 fast 6.2 ms 需审计是否全 RGB |
| **紧凑写实 ML**（SPAN-tiny / realesr-general-x2v3 / Compact-SRVGG） | 自然/写实 | 可 | luma/PQ 或代理 | 有真正补纹理潜力；需 Core ML 转换/量化；闪烁需测 |
| **meyra** | macOS 案例 | 有 | 不完整 | 不做 NR；Apple SR 分块偏软约 +9 ms |
| **Veyra-NRVideo** | Windows/DX12 | 有 | 有 HDR 代理 | 无 macOS 权重/后端；不可直接移植 |
| **本仓库历史 `NeuralUpscaler`/FSRCNNX** | 自然图像 | 有 | 有 | 2160p HQ 11.5–13.1 ms、fast 6.2–6.6 ms；需审计/重写 |

结论：**ArtCNN 不能单独承担写实 3D 的“变精细”目标；必须用自然图像 CNN 与紧凑写实模型对照。**

## 6. SDR 与 HDR 的颜色处理

### 6.1 SDR

- `MTLFXSpatialScaler` 用 `.perceptual`（首选）或 `.linear`。
- Shader-CNN 用 gamma/BT.709 亮度，UV 保留。
- 写实 Core ML 模型用 SDR `[0,1]`，输出后混合强度。
- 不引入 VT low-latency SR 分块；记录为“算术上已淘汰”。

### 6.2 HDR

- `MTLFXSpatialScaler`：
  - Arm 1：`raw PQ → .perceptual`（零额外转换，PQ 本身是感知域）。
  - Arm 2：`PQ → Linear (nits/100) → .hdr → Linear → PQ`。
  - **不要把 raw PQ 喂 `.hdr`。**
- Shader-CNN：HDR 优先 **PQ Y（感知域）**，不用线性亮度（暗部梯度过扁）。
- 写实 ML：可先用 PQ Y 或 SDR 代理；产品化优先 luma/PQ delta，保护 Rec.2020/PQ。
- 门禁：18% 灰、100/1000 nit、Rec.2020 原色、人脸肤色、HUD 文字不漂移；无双重 tone mapping。

## 7. Stage 0 独立探针（修订版）

不动 `Renderer.swift`，新建 `Tools/EnhancementProbe`，实录 PS5 素材：

- SDR 120 帧；HDR10 可选，能录到就录。内容用你现成游戏场景，不要求草地/建筑/夜景；只要 HUD 可见、画面在动。

5 组 Arm：

| Arm | 实现 | 目标 |
|---|---|---|
| `catmull` | 现有 Catmull-Rom，SDR/HDR | 基线 |
| `spatial` | SDR `.perceptual`；HDR `raw PQ+.perceptual` vs `PQ→linear+.hdr→PQ` | 边缘/延迟 |
| `shader-cnn-luma` | Metal Compute FP16，Luma-only 2×；FSRCNNX vs ArtCNN | 细节/闪烁/耗时 |
| `realistic-ml-2x` | Core ML FP16，ANE+GPU，1 个紧凑写实模型 | 真·补纹理天花板 |
| 输出 | 单帧 GPU/ANE p50/p95；4 处 400% 裁切；120 帧高频抖动；HDR patch | 验收 |

探针基准规格：

| 档位 | 输入 | ReadyTexture | 算法 | presentReady |
|---|---|---|---|---|
| 原生 | 1920×1080 | 1920×1080 | Catmull | 适配视口 |
| 1440p | 1920×1080 | 2560×1440 | Spatial 1.33× / 2× CNN 下采样 | XDR 1.606×；2K 1:1 |
| 2160p | 1920×1080 | 3840×2160 | Spatial 2× / CNN 2× / 写实 ML 2× | XDR 1.07×；2K SSAA 下采样 |

## 8. 性能与门禁

- 低延迟主力档：新增 p95 **≤ 5–6 ms**，保整机 Dec→Screen ≤ 10 ms。
- 画质优先档：新增 p95 **≤ 8–10 ms**，60 fps 稳跑。
- 400% 裁切：游戏实际内容中可辨的纹理/边缘明显优于 Catmull，且不是单纯锐化噪声；至少 HUD/文字/准星可判。
- 120 帧横移：HUD/文字/准星无鬼影、无高频闪烁。
- SDR/HDR 独立验收；关闭开关完全回退 Catmull。
- 内存：2 槽 ReadyTexturePool 不每帧分配；CNN 权重/中间纹理启动时分配；暂停时释放 ready、flush cache。

## 9. 实现阶段

### Phase 0：独立探针

- 建 `Tools/EnhancementProbe` Swift Package。
- 先实现 `catmull` + `spatial`；再 `shader-cnn-luma`、`realistic-ml-2x`。
- 不写 Metal 4；先 Core ML。
- 产出 p50/p95、400% 裁切、120 帧抖动、HDR patch。

### Phase 1：Spatial 轻量档

- 接 `MTLFXSpatialScaler` 1440p/2160p，`copyfrag` 改 linear。
- 默认关闭；只作为 <1.2 ms 清晰档。

### Phase 2：神经细节层

- Shader-CNN Luma（FSRCNNX/ArtCNN 对照）先上；
- 写实 Core ML 模型通过后，加强度滑杆、HUD mask、关闭开关；
- 通过 5–6/8–10 ms 门禁后才进默认。

### Phase 3：Temporal / 帧生成

- 伪深度/零 jitter 仅实验；通过 HUD/横移鬼影再评估；
- 之后再看 `VTLowLatencyFrameInterpolation` 60→120。

## 10. 需要专家确认

1. Stage 0 五臂并行是否足够，还是要把写实模型拆成 SPAN-tiny 与 realesr 两个对照？
2. HDR Spatial 的 `raw PQ+.perceptual` 是否确实比 `PQ→linear+.hdr` 更稳？
3. 1440p 档的 2× CNN 下采样，是否应改用专用 1.5× 权重？
4. 写实 Core ML 模型选型优先级：SPAN-tiny、realesr-general-x2v3、Compact-SRVGG，哪个先？
5. 5–6 ms / 8–10 ms 双档门禁是否合适？
6. `copyfrag` 在 2160p→1440p 下采样用 linear 还是 bicubic/Lanczos？
7. Stage 0 的 HDR 素材是否必须原生 10-bit PQ，还是可以用 SDR 代理先筛模型？
8. 历史 `NeuralUpscaler` 是复用还是按 FSRCNNX/写实模型重写？

## 11. 来源索引

Apple / SDK（primary）：

- <https://developer.apple.com/documentation/videotoolbox/vtlowlatencysuperresolutionscalerconfiguration>
- <https://developer.apple.com/documentation/videotoolbox/vtsuperresolutionscalerconfiguration>
- <https://developer.apple.com/documentation/metalfx/mtlfxspatialscalercolorprocessingmode/hdr>
- <https://developer.apple.com/documentation/metalfx/mtlfxtemporalscaler>
- <https://developer.apple.com/videos/play/wwdc2025/300/>
- <https://developer.apple.com/videos/play/wwdc2022/10103/>
- 本机 SDK：`VTFrameProcessor_LowLatencySuperResolutionScaler.h`、`VTFrameProcessor_SuperResolutionScaler.h`、`VTFrameProcessor_OpticalFlow.h`、`VTFrameProcessor_LowLatencyFrameInterpolation.h`、`MTLFXSpatialScaler.h`、`MTLFXTemporalScaler.h`、`MTL4MachineLearningCommandEncoder.h`

代码 / 案例：

- <https://github.com/k33bs/meyra>
- <https://github.com/Likely7/Veyra-NRVideo>
- <https://github.com/Likely7/Veyra-NRVideo/wiki/Guide-02-Features-and-Settings>
- <https://github.com/Artoriuz/ArtCNN>
- <https://github.com/hongyuanyu/SPAN>

论文：

- <https://arxiv.org/abs/2311.12770>（SPAN）
- <https://arxiv.org/abs/2107.10833>（Real-ESRGAN）

本机：

- `.omp/report/2026-11-30/mac-video-enhancement-research.md`（27 条证据表）
- `.omp/report/2026-11-30/mac-video-enhancement-probes.txt`
- `.omp/report/2026-11-30/probes/ps5stream-api-probe.swift`
- `.omp/report/2026-11-30/probes/ps5stream-spatial-bench.swift`
- `.omp/report/2026-11-30/probes/ps5stream-vtsr-bench.swift`
- `.omp/report/2026-11-30/probes/ps5stream-vtsr4-bench.swift`

## 12. 下一步（Stage 0 执行清单）

1. 录 SDR 120 帧；如果游戏/HDR 可用，再录 HDR10 120 帧；另录一段慢转 + 一段快转，HUD 可见即可。
2. 建 `Tools/EnhancementProbe`，先跑 `catmull` + `spatial` 两臂，确认 1440p/2160p 输出、p50/p95、400% 裁切。
3. 加 `shader-cnn-luma`（FSRCNNX vs ArtCNN）和 `realistic-ml-2x`。
4. 填 Gate 表；通过的 arm 才接 `Renderer`。

## 13. 素材采集（给人看的说明）

**不要用 ffmpeg 录屏。** `ffmpeg -f avfoundation` 抓的是 WindowServer 合成后的 SDR 画面，HDR 会被 tone-map，PQ/Rec.2020 和高光信息都会丢。ffmpeg 只在后面把 raw 帧转成预览视频。

已经编译好 `build/PS5Stream.app`（build 43），并加了三个可双击的采集脚本：

```text
Tools/capture-sdr.command     # SDR
Tools/capture-hdr.command     # HDR10
Tools/capture-motion.command  # 横移 + HUD
```

**操作只有三步：**

1. 先在 PS5 里进入要录的游戏场景，保证画面在动、HUD 可见。
2. 双击对应的 `.command` 文件；App 会连上 PS5，显示游戏画面。你可以先用控制器把场景准备好，不着急。
3. 准备好的那一刻按一次 **R**；HUD 显示 `Capture: recording...`，录 120 帧（约 2 秒）后 **App 自己关闭**。不需要看日志，窗口关闭就是完成。

**场景要求：不要求特定场景。**

- 有什么游戏/场景就用什么，只要 HUD 可见、画面在动。
- SDR/HDR：视角**慢慢转**，让画面有持续运动。
- 横移：视角**快快转**，HUD/准星保持可见；专门看鬼影。
- 如果游戏没有 HDR，跳过 `capture-hdr.command`，先做 SDR；HDR 路径以后补。

输出：

```text
~/Movies/PS5Enhancement/sdr/
~/Movies/PS5Enhancement/hdr10/
~/Movies/PS5Enhancement/motion/
  frame-000.yuv ... frame-119.yuv
  meta.json
```

HDR 的 `meta.json` 应包含 `bitsPerComponent: 10`、`transfer: SMPTE_ST_2084_PQ`、`matrix/primaries: ITU_R_2020`。如果没有，说明 PS5 没发 HDR，先告诉我，不要继续。

采集是 120 帧一次性写入，SDR 约 360 MB、HDR 约 720 MB；录完再启动 `Tools/EnhancementProbe`，不要先把 raw 转成 8-bit 视频。
