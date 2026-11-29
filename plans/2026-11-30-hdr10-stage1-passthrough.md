# Plan: HDR10 Stage 1 minimal PQ passthrough

Date: 2026-11-30 · Status: completed

## Objective

Turn the confirmed HDR10 stream (`ITU_R_2020` + `SMPTE_ST_2084_PQ`) into a correct EDR picture: request 10-bit `x420` output, bind `.r16Unorm`/`.rg16Unorm`, convert BT.2020 YCbCr to PQ-encoded RGB without linearizing, and let `CAMetalLayer` perform system EDR tone mapping.

## Affected Files

- `Sources/PS5Stream/HEVCDecoder.swift`: `hdrEnabled`; request `420YpCbCr10BiPlanarVideoRange` when true.
- `Sources/PS5Stream/StreamClient.swift`: set `decoder.hdrEnabled` from `hdr` before session start.
- `Sources/PS5Stream/Renderer.swift`: accept x420, 10-bit texture formats, 10-bit range calibration, skip cleaner for 10-bit, auto-configure EDR layer from the actual PQ transfer function.
- `plans/2026-11-30-hdr10-stage1-passthrough.md`: this plan.
- `.omp/report/2026-11-30/...`: new Stage 1 report after verification.

## Implementation Steps

1. Decoder: request x420 when `hdrEnabled`; keep 420v for SDR.
2. Renderer `describe`: accept x420 video/full, compute 10-bit offsets/scales and `65535/65472` sample scale; add `scale` to `Uniforms` and apply in `fmain`.
3. Texture binding: `.r16Unorm` / `.rg16Unorm` for x420; skip `ArtifactCleaner` on 10-bit.
4. EDR: when the frame's transfer function is PQ, set `wantsExtendedDynamicRangeContent`, `colorspace = itur_2100_PQ`, `edrMetadata = hdr10(...)` on main; revert for SDR.
5. Build/test/app; report results; no commit unless asked.

## Success Criteria

- HDR log shows `format 'x420'` and PQ/2020 metadata.
- Picture is not gray/washed out; highlights exceed SDR white on XDR.
- SDR path still uses 420v, sRGB, cleaner allowed, 60 fps.
- Tests/build pass; no commit.
## Outcome

- 实机 PS5 会话确认请求 `HDR10`，VideoToolbox 输出 `x420`，元数据为 `ITU_R_2020` + `SMPTE_ST_2084_PQ`。
- `render: HDR EDR on`；画面不再发灰，HUD 显示 `HDR10`。
- 1080p60 低延迟会话约 6 分钟：queue peak 1，decode errors 0，lost 0，per-second fallback 0。
- HDR→SDR 运行时切换已实测：BT.709、`HDR EDR off (SDR/sRGB)`、`SDR clean`、60 fps；切换停顿来自 PS5 旧会话释放（3 次 busy 重试），不是渲染卡死。HDR 校准（EDR 峰值、PQ 域重采样、10-bit 清洗）仍作为后续工作记录在 `.omp/report/2026-11-30/hdr10-stage1-live-validation.md`。
