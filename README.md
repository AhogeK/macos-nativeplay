# PS5Stream

<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="PS5Stream: native PS5 Remote Play for Apple silicon with HDR10, selectable presentation modes, and exact physical-pixel scaling">
</p>

<p align="center">
  <a href="https://github.com/AhogeK/macos-nativeplay/actions/workflows/build.yml"><img src="https://github.com/AhogeK/macos-nativeplay/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/macOS-27%2B-lightgrey" alt="macOS 27 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-M1%2B-black" alt="Apple silicon M1 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-blue" alt="AGPL-3.0 license"></a>
</p>

PS5Stream is a native macOS PS5 Remote Play client for Apple silicon. It decodes the console's 1080p60 HEVC stream in hardware, renders SDR or HDR10 through Metal, and gives you three explicit presentation modes: stable VSync, low-latency direct presentation, or VideoToolbox 60→120 frame generation.

The stream stays at 1080p60. SDR upscaled output uses AMD FSR 1 EASU+RCAS directly to the window's exact backing pixels with Fit, Zoom, or Stretch; HDR upscaled output uses EWA Lanczos, and small windows use final bilinear present.

> Not affiliated with or endorsed by Sony Interactive Entertainment. “PlayStation” and “PS5” are trademarks of Sony Interactive Entertainment Inc.

## Choose a presentation mode

The three modes are mutually exclusive and persist across launches.

| Mode | Behavior | Use it when |
|---|---|---|
| **VSync 60** | Default. 60 FPS with VSync and fixed display cadence. | You want the normal, predictable path. |
| **Low latency** | Direct presentation; may tear; frame generation is disabled. | Input latency matters more than cadence. |
| **Frame generation 60→120** | VideoToolbox interpolation emits a generated midpoint before each real frame. Fixed cadence; roughly 33 ms of buffered latency to absorb VT completion jitter. Requires a ≥100 Hz display and interpolation support. | You prefer smoother motion and accept the added latency. |

Low latency and frame generation are intentionally not combinable. Frame generation needs a previous/source pair and must present the midpoint after the current frame arrives; direct low-latency presentation removes that queue.

## What it does

- **Hardware decode.** VideoToolbox decodes 1080p60 HEVC from chiaki-ng: 8-bit `420v` for SDR, 10-bit `x420` PQ for HDR10.
- **HDR through macOS.** PQ frames use `extendedLinearITUR_2020` and HDR10 EDR metadata. macOS owns tone mapping; the app does not apply a custom Rec.2020→sRGB rolloff.
- **Clean output mapping.** The Clear shader converts YCbCr to RGB at source resolution, then SDR upscale uses FSR 1 EASU+RCAS, HDR upscale uses EWA Lanczos, and downscale uses bilinear present with Fit/Zoom/Stretch. There is no fixed 1440p/4K intermediate tier.
- **Restoration.** `Off` or `Classic`; Classic applies a luma-only 3×3 bilateral plus a grainless wide-tap deband that preserves strong edges and adds no pre-scale grain. It is off for new profiles, migrates old `cleanup=true` to Classic, and is bypassed for 10-bit HDR. Neural is hidden until Phase B.
- **Real telemetry.** The HUD shows chip, source cadence, FPS, display Hz, GPU time, CPU, memory, frame time, Dec→Screen latency p50/p95, upscale label, HDR/SDR state, and frame-generation status. The window title and log add network rate, FEC, decode errors, callback timing, and queue fields.
- **Offline research probe.** A separate `EnhancementProbe` executable experiments with FSRCNNX and temporal super-resolution. It is not part of the runtime app.

## Pipeline

```mermaid
flowchart TD
    A[PS5 / local test clip] --> B[chiaki-ng transport<br/>FEC + input]
    B --> C[Bounded decode inbox<br/>keyframe-aware recovery]
    C --> D[VideoToolbox HEVC decode<br/>SDR 8-bit 420v<br/>HDR10 10-bit x420]
    D --> E[Clear shader<br/>YCbCr → RGB · SDR restoration]
    E --> F[Source-resolution Clear + optional Classic]
    F --> G[Final Metal pass<br/>Fit / Zoom / Stretch]
    G --> H[Presentation mode<br/>VSync 60 · Low latency<br/>Frame generation 60→120]
    H --> I[Metal drawable]
```

The decode inbox preserves the reference chain: a compressed H.265 access unit is not dropped mid-GOP. Overflow asks the console for an IDR. FEC loss and decode failure request a keyframe without resetting unrelated paths.

## Requirements

- Apple silicon Mac, M1 or later
- macOS 27 or later
- PS5 on the same local network with Remote Play enabled
- [chiaki-ng](https://github.com/chiaki-ng/chiaki-ng) for initial console pairing
- A ≥100 Hz display for frame generation; a compatible HDR display for HDR10

The default bitrate is 100 Mbit/s. Ethernet on the PS5 and 5/6 GHz Wi-Fi or Ethernet on the Mac are recommended. If `lost` rises, lower the bitrate to 30 or 20 Mbit/s.

## Quick start

### 1. Install

Download `macos-nativeplay-<version>.zip` from [Releases](https://github.com/AhogeK/macos-nativeplay/releases), unzip it, and move **PS5Stream.app** to **Applications**.

The app is not notarised. Clear the download flag once:

```bash
xattr -dr com.apple.quarantine /Applications/PS5Stream.app
```

Verify the release checksum:

```bash
shasum -a 256 -c macos-nativeplay-<version>.zip.sha256
```

### 2. Pair the PS5

1. On the PS5, enable **Settings → System → Remote Play → Enable Remote Play**.
2. For wake-from-rest, enable **Stay Connected to the Internet** and **Enable Turning On PS5 from Network** under **Settings → System → Power Saving → Features Available in Rest Mode**.
3. Note the PS5 IPv4 address from **Settings → Network → Connection Status → View Connection Status**. A DHCP reservation is recommended.
4. Install chiaki-ng and register the console with it. Use the 8-digit PIN from **Settings → System → Remote Play → Link Device**.
5. PS5Stream reads chiaki-ng's pairing data; chiaki-ng does not need to stay open.

On first launch, enter the console IP and allow macOS Local Network access. To switch consoles:

```bash
open -a PS5Stream --args --host 10.0.0.42
```

To request HDR10:

```bash
open -a PS5Stream --args --hdr
```

### 3. Settings

Press **S** or **⌘,** to open settings.

| Row | Control |
|---|---|
| **Stream** | Read-only source cadence readout |
| **Restoration** | `Off` or `Classic`; Neural is hidden until Phase B |
| **CAS** | Clamped CAS level is stored only; FSR1 RCAS sharpens SDR upscale |
| **Mode** | `VSync 60`, `Low latency`, or `Frame generation 60→120` |
| **Scaling** | `Fit` letterbox, `Zoom` crop-to-fill, or `Stretch` fill |
| **Monitor** | Performance HUD checkbox and opacity slider |
| **Audio** | Stream volume and microphone checkbox |
| **Controller** | DualSense vibration strength |
| **Reset** | Restore defaults |

Defaults: VSync, Fit scaling, CAS Off, restoration off for new profiles, HUD on at 0.35 opacity, volume 1.0, vibration 0.2.

### Keyboard and controller

| Key | Action |
|---|---|
| `S` / `⌘,` | Show or hide settings |
| `D` | Toggle Restoration between `Off` and `Classic` |
| `C` | Toggle CAS between `Off` and the last non-zero level |
| `V` | Arm the next decoded frame dump |
| `M` | Toggle microphone |
| `⌃⌘F` | Toggle full screen |
| `⌘Q` | Quit, unless `--on-quit`, `--seconds`, or a saved choice skips the prompt |

Without a controller: arrows are the d-pad, `Return` is Cross, `Esc` is Circle, `P` is PS, `O` is Options, and `T` is touchpad click. A connected DualSense is forwarded with haptics, adaptive triggers, lightbar, and player LEDs.

## Command-line options

Pass options with `open -a PS5Stream --args <options>`, or run the executable directly to see logs in Terminal.

| Option | Meaning |
|---|---|
| `--host <address>` | PS5 IP address |
| `--bitrate <kbps>` | Stream bitrate; default `100000` |
| `--file <clip.mov>` | Render a local file instead of connecting to a console |
| `--windowed` | Start in a window instead of full screen |
| `--screen builtin` | Place the test window on the built-in display |
| `--hdr` / `--no-hdr` | Request or disable HDR10 |
| `--hdr-switch-after <seconds>` | Test-only HDR reconnect after N seconds |
| `--on-quit ask\|rest\|keep` | PS5 behavior on quit |
| `--hud` / `--no-hud` | Start with the HUD on or off |
| `--hud-opacity <0…1>` | Initial HUD opacity |
| `--dump-frame` | Dump the first decoded frame |
| `--dump-sequence <n>` | Capture `n` decoded frames plus `packets.jsonl` |
| `--verbose` | Detailed chiaki and render logging |
| `--test-feedback` | Controller self-test |
| `--test-overlay` | Test overlay path |
| `--no-dualsense` | Do not request DualSense features |

Environment defaults: `PS5STREAM_HDR`, `PS5STREAM_HDR_SWITCH_AFTER`, `PS5STREAM_SYNC_OFF`, `PS5STREAM_FRAME_GENERATION`, and `PS5STREAM_IGNORE_OCCLUSION`.

## Troubleshooting

The log is at `~/Library/Logs/PS5Stream.log`. It prints a stats line every second.

| Problem | Fix |
|---|---|
| Cannot connect | Check Local Network permission and the PS5 IP address. |
| No paired console | Pair the PS5 in chiaki-ng first. |
| Remote Play already in use | Close the other session; the app retries while the console releases it. |
| Stutter or blocky picture | Use Ethernet or lower `--bitrate`; check `lost`, decode errors, and emit gap in the title. |
| Dark gradients show steps | The 8-bit SDR source can band; Classic applies a grainless deband and the final pass applies dither. HDR bypasses restoration. |
| HDR looks wrong | Confirm the Mac display supports HDR and launch with `--hdr`. HDR tone mapping is handled by macOS. |
| Frame generation unavailable | Use a ≥100 Hz display and select `Frame generation 60→120`; it is disabled in Low latency mode. |
| Picture is letterboxed | Use Scaling = Zoom or Stretch to fill a non-16:9 window; Fit keeps the source aspect ratio with bars. |
| macOS says the app is damaged | Run the `xattr` command from Install. |
| PS button opens Launchpad | Disable the Home button shortcut in **System Settings → Game Controllers**. |

## Build from source

You need Xcode 27 or later, Homebrew, Python 3, and Git submodules.

```bash
git clone --recurse-submodules https://github.com/AhogeK/macos-nativeplay.git
cd macos-nativeplay
Tools/build-chiaki.sh --deps
Tools/make-app.sh
open build/PS5Stream.app
```

`Tools/build-chiaki.sh --deps` installs `cmake`, `protobuf`, `opus`, `json-c`, `miniupnpc`, `libevent`, `openssl@3`, `libnghttp2`, and `pkgconf`; it also initializes submodules and prepares the Python environment used by the chiaki build. `Tools/make-app.sh` builds, signs, and bundles the app with an Apple Development certificate when available, otherwise ad hoc.

`Tools/make-app.sh` also runs `Tools/check-vendor.sh` before building. The check prints available
chiaki-ng or Homebrew dependency drift without changing or blocking the build; set `VENDOR_CHECK=0`
to skip it. Versions, checksums, build constraints, and the manual update path are in
`vendor/VERSIONS.md`.

Renderer-only testing:

```bash
swift Tools/make-sample.swift samples/test-1080p.mov
open build/PS5Stream.app --args --file samples/test-1080p.mov --windowed
```

Unit tests:

```bash
swift test
```

## Source layout

| Area | Role |
|---|---|
| `Sources/PS5Stream` | Session, decode, renderer, HUD, settings, audio, input, and controller feedback |
| `Sources/FramePlanning` | Stream modes, frame planning, HDR color, viewport scaling, and presentation policies |
| `Sources/RenderShaders` | Clear shader, SDR restoration, EWA Lanczos, FSR1 EASU/RCAS, and HDR/SDR transfer |
| `Sources/CPS5` | chiaki-ng bridge |
| `Sources/EnhancementProbe` | Offline super-resolution research executable; not part of the app |
| `Tools` | Build, packaging, and offline experiment scripts |
| `vendor` | Vendored static libraries, their versions and checksums, and the chiaki-ng submodule |
| `Tests` | Frame-planning and policy tests |

## Known limits

- The settings `Stream` row still reads `1080p60 · SDR` even during an HDR session.
- Restoration is SDR-only. HDR relies on the 10-bit source and macOS EDR tone mapping; Neural is not available yet.
- Frame generation is interpolation, not prediction. It adds fixed-cadence latency and requires a ≥100 Hz display.
- Network and FEC counters are in the window title and log, not in the in-app HUD.
- The offline neural upscaler is research tooling; the runtime path uses FSR1 EASU+RCAS for SDR upscale, EWA Lanczos for HDR upscale, and bilinear for downscale.
- SDR FSR1 is applied directly at the exact backing-pixel size; on large HiDPI windows this exceeds FSR1's documented 4x area range and is an accepted experimental route.

## Releasing

CI runs only on milestone tags (`vMAJOR.MINOR.PATCH`) and manual dispatch. Branch pushes and pull requests do not trigger builds. A milestone tag publishes a zipped app and SHA-256 checksum through GitHub Release.

Version policy:

- `v0.2.0` — historical three-mode SDR/HDR10 baseline with the original 1440p/4K tiers. `v0.2.0-fg-baseline` remains a historical tag.
- `v0.3.0` — dynamic viewport scaling, SDR FSR1 EASU+RCAS upscaling, HDR EWA upscaling, and final-pass dither.
- `v0.4.0` — Phase 1 queue and latency work after real-console measurement.
- `v0.5.0` — Phase 2 GPU compute conversion work.
- `v1.0.0` — reserved for after real-console validation across modes and latency targets.
- Patch versions are for fixes that do not change user-visible behavior.

## Contributing

Issues and pull requests are welcome. For bug reports, include:

- macOS version, Mac model, and display refresh rate
- PS5Stream version or commit
- selected mode, scaling mode, and HDR state
- whether the issue reproduces with `--file` and with a real PS5
- the relevant `~/Library/Logs/PS5Stream.log` excerpt

Keep reports reproducible. Do not post pairing data, personal IP addresses, or credentials.

## Project origin

PS5Stream is a standalone project forked from [`rajatonit/macos-nativeplay`](https://github.com/rajatonit/macos-nativeplay). It has left the GitHub fork network; upstream license and attribution are preserved in [LICENSE](LICENSE).

## License

AGPL-3.0 with the OpenSSL linking exception, matching chiaki-ng. See [LICENSE](LICENSE).
