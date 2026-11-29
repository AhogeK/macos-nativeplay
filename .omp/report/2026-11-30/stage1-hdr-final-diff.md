# Stage 1 HDR 封板前 git diff 报告

日期：2026-11-30  
范围：当前工作树中的 HDR10 Stage 1 改动、验证结果、未提交状态；**不包含 MetalFX 实现**。

## 1. 总体状态

当前 `main` 工作树有 5 个代码文件修改、1 个索引文件修改，另有 6 个未跟踪的报告/计划文件（含本报告）。未创建 commit。

```text
 .omp/report/index.md                 |  3 ++
 Sources/PS5Stream/HEVCDecoder.swift  | 16 ++++++-
 Sources/PS5Stream/HUDView.swift      |  3 +-
 Sources/PS5Stream/Renderer.swift     | 86 ++++++++++++++++++++++++++++--------
 Sources/PS5Stream/StreamClient.swift |  4 +-
 Sources/PS5Stream/main.swift         | 48 +++++++++++++++++---
 6 files changed, 133 insertions(+), 27 deletions(-)
```

代码文件合计约 `+130 / -27`。`git diff --check` 干净。

未跟踪文件：

- `.omp/report/2026-11-30/hdr10-stage0-handshake-probe.md`
- `.omp/report/2026-11-30/hdr10-stage1-live-validation.md`
- `.omp/report/2026-11-30/hdr10-stage1-sdr-regression.md`
- `plans/2026-11-30-hdr10-stage0-probe.md`
- `plans/2026-11-30-hdr10-stage1-passthrough.md`
- `.omp/report/2026-11-30/stage1-hdr-final-diff.md`（本报告）

复现完整 diff：

```bash
git diff -- Sources/PS5Stream
```

## 2. 按文件说明

### `Sources/PS5Stream/HEVCDecoder.swift`（+14/-2）

- 新增 `hdrEnabled`；开启时请求 `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange`，关闭时仍是 8-bit `420v`。
- 解码 session 建立时打印 primaries/transfer/matrix。
- 首帧日志增加 matrix、mastering、contentLight，便于判断 PS5 是否携带静态 HDR 元数据。

### `Sources/PS5Stream/StreamClient.swift`（+3/-1）

- `start(..., hdr: Bool = false, ...)`。
- 启动前设置 `decoder.hdrEnabled = hdr`。
- 设置 `cfg.hdr`，让 chiaki 请求 `CHIAKI_CODEC_H265_HDR`。

### `Sources/PS5Stream/Renderer.swift`（+68/-18）

- `Uniforms` 增加 `scale`；10-bit P010 采样先乘 `65535/65472`，再应用 video-range 偏移。
- `describe` 接受 8-bit/10-bit、video/full 四种 bi-planar 格式。
- 10-bit 使用 `.r16Unorm` / `.rg16Unorm`；10-bit 跳过 `ArtifactCleaner`，SDR 仍可 clean。
- 按实际 transfer function 检测 PQ，动态设置/撤销：
  - `wantsExtendedDynamicRangeContent`
  - `colorspace`：`itur_2100_PQ` / `sRGB`
  - `edrMetadata`：`hdr10(maxLuminance: 1000, opticalOutputScale: 10000)` / `nil`
- 保留 PQ 域 Catmull-Rom；`pfrag` 的 `max(c.rgb, 0.0)` 未移除。
- `FrameInfo` 增加 `isTenBit` / `isHDR`；mode 与 HUD 使用真实 HDR 状态。
- 10-bit 路径不进入 8-bit cleaner，避免用 8-bit 阈值误伤 PQ 高光。

### `Sources/PS5Stream/HUDView.swift`（+2/-1）

- `HUDMetrics` 增加 `hdr`。
- `Stream 1920×1080 · HDR10/SDR` 不再硬编码 SDR。

### `Sources/PS5Stream/main.swift`（+43/-5）

- 新增 `--hdr` / `--no-hdr` / `PS5STREAM_HDR=1`。
- 新增测试钩子 `--hdr-switch-after` / `PS5STREAM_HDR_SWITCH_AFTER`：
  - 仅 CLI/环境变量触发，默认关闭；
  - 用于在同一 app/同一 `CAMetalLayer` 上重连切换 HDR↔SDR；
  - 不是产品交互路径。
- `AppDelegate.options` 改为 `var`，以便测试钩子切换请求值。
- busy retry 现在允许 HDR 重连场景重试，并保留 `hdr` 参数；`intentionalStop` 避免主动重连被 `onQuit("Stopped")` 当成退出。

## 3. 验证结果

### 构建与测试

- `swift test`：全部通过。
- `swift build`：通过。
- `Tools/make-app.sh`：生成 `build/PS5Stream.app`。
- `git diff --check`：干净。

### HDR 实机

```text
decoder: first frame 1920x1080 format 'x420'
  transfer SMPTE_ST_2084_PQ primaries ITU_R_2020 matrix ITU_R_2020
render: HDR EDR on (PQ/Rec.2020, content max 1000 nits)
native 1080p60 HDR10 · Catmull-Rom
```

- 60 fps，queue peak 1，GPU 约 1.2–1.5 ms，decode errors 0、lost 0。
- 用户确认画面不再发灰，HUD 显示 HDR10。

### SDR 回归 / HDR→SDR

```text
stream: console busy, retrying in 3 s (1/5)
...
stream: connected
decoder: format primaries ITU_R_709_2 transfer ITU_R_709_2 matrix ITU_R_709_2
render: HDR EDR off (SDR/sRGB)
native 1080p60 SDR clean · Catmull-Rom
```

- 切换后 SDR 60 fps，GPU 约 2.0–2.1 ms，latency p50 3–4 ms，queue peak 1。
- 无 HDR 色彩空间/EDR 元数据残留。
- 切换停顿约 2 分钟来自 PS5 旧 Remote Play 会话释放，经历 3 次 busy retry；不是渲染阻塞。测试钩子才需要这种重连，产品路径不在播放中切 HDR。

## 4. 明确未做：MetalFX 超分

本轮**没有**接入 `MTLFXSpatialScaler`，也**没有**改动：

- `Renderer.preRender` 的 Catmull-Rom Pass 2；
- `ReadyTexturePool` 槽位数量/同步；
- 16:9 有效区 `4112×2313` 与 drawable 黑边 viewport；
- 设置面板的 Catmull-Rom / MetalFX 切换；
- SDR/HDR 的 `colorProcessingMode` 选择与 A/B。

MetalFX 留到下一阶段；开始前先按专家要求清理/保留测试钩子并提交当前 Stage 1 基线。当前没有 commit，等待明确的提交授权。
