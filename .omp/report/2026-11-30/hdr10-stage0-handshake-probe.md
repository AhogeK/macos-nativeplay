# HDR10 Stage 0：握手字段审计与解码探针

日期：2026-11-30  
范围：只做观测与请求开关，不改 10-bit 输出、不改着色器、不改 `CAMetalLayer`。Stage 1 才进入 x420 + PQ/Rec.2020 直通。

## 1. 字段审计

- `vendor/chiaki-ng/lib/include/chiaki/common.h:100`：`CHIAKI_CODEC_H265_HDR = 2`，`chiaki_codec_is_hdr()` 已存在。
- `vendor/chiaki-ng/lib/include/chiaki/session.h:48`：`ChiakiConnectVideoProfile` 字段为 `width / height / max_fps / bitrate / codec`；`ChiakiConnectInfo.video_profile` 就是请求 HDR 的入口，没有独立 `hdr` bool。
- `Sources/CPS5/include/ps5.h:53`：`PSConfig.hdr` 已存在。
- `Sources/CPS5/ps5.c:264`：`info.video_profile.codec = config->hdr ? CHIAKI_CODEC_H265_HDR : CHIAKI_CODEC_H265;`，说明底层绑定已经支持，只差上层传值。
- `vendor/chiaki-ng/lib/src/launchspec.c:81`：HDR codec 会发送 `"dynamicRange":"HDR"`。
- 修改前 `StreamClient.start` 从未设置 `cfg.hdr`，因此一直请求 H.265 SDR。

结论：**不需要新的 vendor 字段**，只需在 `StreamClient` 设置 `cfg.hdr`；PS5 是否下发 HDR 仍取决于主机系统 HDR 开关与游戏。

## 2. Stage 0 代码

- `Sources/PS5Stream/main.swift`：
  - `--hdr` / `--no-hdr`，以及 `PS5STREAM_HDR=1` 环境变量。
  - 重连与首次连接都传 `hdr`；状态行打印 `HDR10 requested`。
- `Sources/PS5Stream/StreamClient.swift`：
  - `start(..., hdr: Bool = false, ...)`；设置 `cfg.hdr = hdr`。
- `Sources/PS5Stream/HEVCDecoder.swift`：
  - 创建 session 后打印 `decoder: format primaries ... transfer ... matrix ...`。
  - 首个解码帧打印 `format '...' transfer ... primaries ... matrix ... mastering ... contentLight ...`。
  - 仍请求 8-bit `420v` 输出，保证当前渲染器在 Stage 0 仍有画面；`x420` 的 10-bit 输出留到 Stage 1。

## 3. 验收观察

连接开启 HDR 的 PS5 后，日志应出现：

```text
stream: connecting to … (1920x1080@60 requested, … kbps, HDR10 requested)
decoder: format primaries … transfer … matrix …
decoder: first frame … format '420v' … transfer … primaries … matrix … mastering … contentLight …
```

判定：

- `transfer` 为 `SMPTE_ST_2084_PQ` 且 `primaries` 为 `ITU_R_2020`：HDR10 流已到达；Stage 1 可以进入 x420/EDR 管线。
- 仍是 `ITU_R_709_2` / `SMPTE_170M`：PS5 未下发 HDR，先检查主机 HDR 与游戏，不要改渲染器。
- `format '420v'` 说明当前仍是 8-bit 输出；这是 Stage 0 的预期，不是失败。Stage 1 再切 `x420`。

## 4. Stage 1 预留

- `HEVCDecoder`：HDR 时请求 `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange`。
- `Renderer`：`x420` 绑定 `.r16Unorm` / `.rg16Unorm`，补 `65535/65472` 标定；fmain 输出 PQ 感知域。
- `CAMetalLayer`：`wantsExtendedDynamicRangeContent = true`、`CGColorSpace.itur_2100_PQ`、`CAEDRMetadata.hdr10(...)`。

## 5. 验证

- `swift test` 全量通过；`swift build` 通过。
- `Tools/make-app.sh` 构建 `build/PS5Stream.app` 成功；vendor 子模块保持干净。
- 未提交 commit。
