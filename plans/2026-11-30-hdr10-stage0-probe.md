# Plan: HDR10 Stage 0 handshake and decoder probe

Date: 2026-11-30 · Status: completed

## Findings

- chiaki-ng already exposes the HDR request: `ChiakiCodec.CHIAKI_CODEC_H265_HDR = 2`, `ChiakiConnectVideoProfile.codec`, and `chiaki_codec_is_hdr()`.
- `Sources/CPS5/ps5.c` already maps `PSConfig.hdr` to `CHIAKI_CODEC_H265_HDR`; `Sources/CPS5/include/ps5.h` already has `bool hdr`.
- `Sources/PS5Stream/StreamClient.swift` never sets `cfg.hdr`, so the app currently always requests H.265 SDR.
- `launchspec.c` sends `"dynamicRange":"HDR"` when the codec is `CHIAKI_CODEC_H265_HDR`; no new vendor field is needed.
- Current decode path is 8-bit only: `HEVCDecoder` requests `420v`, `Renderer.describe` accepts only `420v`; `FrameDump` already knows `x420`, but the render pipeline does not.

## Stage 0 scope

Only observation, no picture change:

1. Add `--hdr` (and `PS5STREAM_HDR=1`) to request `PSConfig.hdr = true`.
2. Log requested mode (`SDR`/`HDR10`) and the actual decoder format: dimensions, transfer function, primaries, matrix, mastering-display/content-light presence.
3. Keep 8-bit decode output for this stage so the current renderer continues to show a picture; x420 output and PQ/Rec.2020 shader path are Stage 1.

## Affected Files

- `Sources/PS5Stream/main.swift`: CLI flag, retry wiring, status line.
- `Sources/PS5Stream/StreamClient.swift`: `hdr` parameter and `cfg.hdr`.
- `Sources/PS5Stream/HEVCDecoder.swift`: richer first-frame/format metadata logging.
- `plans/2026-11-30-hdr10-stage0-probe.md`: this plan.

## Success Criteria

- `--hdr` reaches `PSConfig.hdr` and thus `CHIAKI_CODEC_H265_HDR`.
- Logs show the actual decoder transfer/primaries/matrix and whether mastering metadata exists.
- SDR path unchanged when `--hdr` is absent.
- Build and existing tests pass; no commit until user asks.
## Outcome

- Confirmed `PSConfig.hdr` already exists and maps to `CHIAKI_CODEC_H265_HDR`; no vendor field was missing.
- Added `--hdr`/`--no-hdr` and `PS5STREAM_HDR=1`; `StreamClient` now sets `cfg.hdr`.
- Decoder logs format-level and first-frame primaries/transfer/matrix plus mastering/content-light presence.
- Kept 8-bit `420v` output for Stage 0 so the SDR renderer still displays a picture; x420/EDR is Stage 1.
- `swift test`/`swift build` and `Tools/make-app.sh` pass; vendor clean; no commit.
