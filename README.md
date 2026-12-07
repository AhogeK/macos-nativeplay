# PS5Stream

<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="PS5Stream: native PS5 Remote Play for Apple silicon with hardware HEVC decode, SDR and HDR10 output, FSR1 and EWA upscaling, and three presentation modes">
</p>

<p align="center">
  <a href="https://github.com/AhogeK/macos-nativeplay/actions/workflows/build.yml"><img src="https://github.com/AhogeK/macos-nativeplay/actions/workflows/build.yml/badge.svg?branch=v0.3.2" alt="Build"></a>
  <img src="https://img.shields.io/badge/macOS-27%2B-lightgrey" alt="macOS 27 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-M1%2B-black" alt="Apple silicon M1 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-blue" alt="AGPL-3.0 license"></a>
</p>

PS5Stream is a native macOS PS5 Remote Play client for Apple silicon. It decodes the console's 1080p60 HEVC stream in hardware, renders SDR or HDR10 through Metal, and lets you choose between stable VSync, direct low-latency presentation, and VideoToolbox 60→120 frame generation.

The source stream stays at 1080p60. SDR upscale uses AMD FSR 1 EASU+RCAS, HDR upscale uses FSR 1 with luma-only perceptual shoulder and output dither, and downscaled output uses bilinear sampling. All output is mapped to the drawable's exact backing pixels, clamped only by Metal's maximum texture dimension; there is no fixed 1440p or 4K intermediate tier.

> Not affiliated with or endorsed by Sony Interactive Entertainment. “PlayStation” and “PS5” are trademarks of Sony Interactive Entertainment Inc.

## What you get

- **Hardware decode.** VideoToolbox decodes the 1080p60 HEVC stream: 8-bit `420v` for SDR and 10-bit `x420` PQ for HDR10.
- **Metal output.** The final pass draws to the window's real backing-pixel size with `Fit`, `Zoom`, or `Stretch` mapping.
- **Three honest modes.** VSync 60, Low latency, and 60→120 frame generation are mutually exclusive and persist across launches.
- **macOS HDR.** HDR10 uses `extendedLinearITUR_2020` and EDR metadata; macOS owns tone mapping.
- **Live telemetry.** The in-app HUD reports stream, cadence, GPU/CPU/memory, frame time, latency, interpolation time when active, and the active upscale path.
- **DualSense support.** A connected controller forwards haptics, adaptive triggers, lightbar, and player LEDs.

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

### 2. Prepare the PS5

1. On the PS5, enable **Settings → System → Remote Play → Enable Remote Play**.
2. For wake-from-rest, enable **Stay Connected to the Internet** and **Enable Turning On PS5 from Network** under **Settings → System → Power Saving → Features Available in Rest Mode**.
3. Note the PS5 IPv4 address from **Settings → Network → Connection Status → View Connection Status**. A DHCP reservation is recommended.
4. Install [chiaki-ng](https://github.com/chiaki-ng/chiaki-ng) and register the console with it. Use the 8-digit PIN from **Settings → System → Remote Play → Link Device**.
5. PS5Stream reads chiaki-ng's pairing data; chiaki-ng does not need to stay open.

### 3. Launch

On first launch, enter the console IP and allow macOS Local Network access. To launch with a specific console or request HDR10:

```bash
open -a PS5Stream --args --host <ps5-ip>
open -a PS5Stream --args --hdr
```

Press **S** or **⌘,** to open settings. The default mode is VSync 60 with Fit scaling.

## Presentation modes

| Mode | Behavior | Use it when |
|---|---|---|
| **VSync 60** | Default. 60 FPS with VSync and fixed display cadence. | You want the normal, predictable path. |
| **Low latency** | Direct presentation; may tear; frame generation is disabled. | Input latency matters more than cadence. |
| **Frame generation 60→120** | VideoToolbox emits one generated midpoint before each real frame. Fixed cadence with roughly 33 ms of buffered latency. | You prefer smoother motion and accept the added latency. |

Frame generation requires a display at or above 100 Hz and VideoToolbox low-latency interpolation support on the Mac. Low latency and frame generation are intentionally not combinable: frame generation needs a previous/source pair and must present the midpoint after the current frame arrives, while direct presentation removes that queue.

## Scaling and image path

| Setting | Meaning |
|---|---|
| **Fit** | Keep the 16:9 source aspect ratio and letterbox the unused area. |
| **Zoom** | Keep the aspect ratio, crop the overflow, and fill the window. |
| **Stretch** | Fill the window independently in width and height. |

The Clear shader converts YCbCr to RGB at source resolution. SDR output uses FSR 1 EASU+RCAS. HDR output uses FSR 1 EASU+RCAS with luma-only perceptual shoulder and output dither; smaller-than-source output uses bilinear sampling. `Fit` clears the letterbox area to black and limits the draw pass to the content rectangle.

Restoration is `Off` or `Classic`. Classic is an SDR-only luma pass with a 3×3 bilateral step and a grainless wide-tap deband. It is off for new profiles, migrates old `cleanup=true` settings to Classic, and is bypassed for 10-bit HDR. Neural is not available in the runtime app.

The `CAS` popup stores Off, Low, Medium, or High for the Native Classic SDR path. The SDR upscale itself uses fixed RCAS sharpness `0`; the stored level is reported in telemetry.

## Controls

Press **S** or **⌘,** to open settings.

| Row | Control |
|---|---|
| **Stream** | Static `1080p60 · SDR` label; it does not follow HDR sessions |
| **Restoration** | `Off` or `Classic`; Neural is not available |
| **Mode** | `VSync 60`, `Low latency`, or `Frame generation 60→120` |
| **Scaling** | `Fit`, `Zoom`, or `Stretch` |
| **CAS** | `Off`, `Low`, `Medium`, or `High` |
| **Monitor** | Performance HUD checkbox and opacity slider |
| **Audio** | Stream volume and microphone checkbox |
| **Controller** | DualSense vibration strength |
| **Reset** | Restore defaults |

Defaults: VSync, Fit scaling, Restoration Off, CAS Off with Medium as the last non-zero level, HUD on at 0.35 opacity, volume 1.0, and vibration 0.2.

| Key | Action |
|---|---|
| `S` / `⌘,` | Show or hide settings |
| `D` | Toggle Restoration between `Off` and `Classic` |
| `C` | Toggle CAS between `Off` and the last non-zero level |
| `V` | Arm the next decoded-frame dump |
| `M` | Toggle microphone |
| `⌃⌘F` | Toggle full screen |
| `⌘Q` | Quit, unless a command-line option or saved choice skips the prompt |

Without a controller: arrows are the d-pad, `Return` is Cross, `Esc` is Circle, `P` is PS, `O` is Options, and `T` is touchpad click.

## Command-line options

Pass options with `open -a PS5Stream --args <options>`, or run the executable directly to see logs in Terminal.

| Option | Meaning |
|---|---|
| `--host <address>` | PS5 IP address |
| `--bitrate <kbps>` | Stream bitrate; default `100000` |
| `--file <clip.mov>` | Render a local file instead of connecting to a console |
| `--seconds <n>` | Test duration in seconds |
| `--windowed` | Start in a window instead of full screen |
| `--screen builtin` | Place the test window on the built-in display |
| `--hdr` / `--no-hdr` | Request or disable HDR10 |
| `--hdr-switch-after <seconds>` | Test-only HDR reconnect after N seconds |
| `--on-quit ask\|rest\|keep` | PS5 behavior on quit |
| `--hud` / `--no-hud` | Start with the HUD on or off |
| `--hud-opacity <0…1>` | Initial HUD opacity |
| `--dump-frame` | Arm the next decoded-frame dump |
| `--dump-sequence <n>` | Capture `n` decoded frames plus `packets.jsonl` |
| `--verbose` | Detailed chiaki and render logging |
| `--test-feedback` | Controller self-test |
| `--test-overlay <screen-index>` | Test overlay path on a screen index |
| `--no-dualsense` | Do not request DualSense features |

## How it works

```mermaid
flowchart TD
    A[PS5 / local test clip] --> B[chiaki-ng transport<br/>FEC + input]
    B --> C[Bounded decode inbox<br/>keyframe-aware recovery]
    C --> D[VideoToolbox HEVC decode<br/>SDR 8-bit 420v<br/>HDR10 10-bit x420]
    D --> E[Clear shader<br/>YCbCr → RGB · SDR restoration]
    E --> F[Final Metal pass<br/>FSR1 / EWA / bilinear<br/>Fit · Zoom · Stretch]
    F --> G[Presentation mode<br/>VSync 60 · Low latency<br/>Frame generation 60→120]
    G --> H[Metal drawable<br/>exact backing pixels]
```

The decode inbox preserves the reference chain: a compressed H.265 access unit is not dropped mid-GOP. Overflow asks the console for an IDR. FEC loss and decode failure request a keyframe without resetting unrelated paths.

## Troubleshooting

The log is at `~/Library/Logs/PS5Stream.log` when the app is launched from Finder. Run the executable in Terminal for live output.

| Problem | Fix |
|---|---|
| Cannot connect | Check Local Network permission and the PS5 IP address. |
| No paired console | Pair the PS5 in chiaki-ng first. |
| Remote Play already in use | Close the other session; the app retries while the console releases it. |
| Stutter or blocky picture | Use Ethernet or lower `--bitrate`; check `lost`, decode errors, and emit gap in the window title or log. |
| Dark gradients show steps | 8-bit SDR can band. Classic applies a grainless deband and the final pass applies dither. HDR bypasses Restoration. |
| HDR looks wrong | Confirm the Mac display supports HDR and launch with `--hdr`. HDR tone mapping is handled by macOS. |
| Frame generation unavailable | Use a display at or above 100 Hz and a Mac that supports VideoToolbox low-latency interpolation. It is disabled in Low latency mode. |
| Picture is letterboxed | Use Scaling = Zoom or Stretch to fill a non-16:9 window; Fit keeps the source aspect ratio with bars. |
| macOS says the app is damaged | Run the `xattr` command from Install. |

## Build from source

You need an Xcode 27 toolchain, Homebrew, Python 3, and Git with submodules. The app targets macOS 27.0.

```bash
git clone --recurse-submodules https://github.com/AhogeK/macos-nativeplay.git
cd macos-nativeplay
Tools/build-chiaki.sh --deps
Tools/make-app.sh
open build/PS5Stream.app
```

`Tools/build-chiaki.sh` always initializes the required submodules and creates `vendor/.venv` with `grpcio-tools` when missing. `--deps` additionally installs the Homebrew formulas. `Tools/make-app.sh` builds, signs, and bundles the app with an Apple Development certificate when available, otherwise ad hoc.

`Tools/make-app.sh` also runs `Tools/check-vendor.sh` before building. The check reports chiaki-ng or Homebrew dependency drift without changing or blocking the build; set `VENDOR_CHECK=0` to skip it. Vendored versions, checksums, and update steps are in `vendor/VERSIONS.md`. CI also rejects an app that dynamically links a Homebrew library.

Renderer-only testing:

```bash
mkdir -p samples
swift Tools/make-sample.swift samples/test-1080p.mov
open build/PS5Stream.app --args --file samples/test-1080p.mov --windowed
```

Unit tests:

```bash
swift test
```

## Known limits

- The settings `Stream` row always reads `1080p60 · SDR`, even during an HDR session.
- Restoration is SDR-only. HDR relies on the 10-bit source and macOS EDR tone mapping; Neural is not available.
- Frame generation is interpolation, not prediction. It adds buffered latency, needs a display at or above 100 Hz, and needs VideoToolbox low-latency interpolation support.
- Network and FEC counters are in the window title and log, not in the in-app HUD.
- `EnhancementProbe` is offline research tooling; the runtime path uses FSR1 EASU+RCAS for SDR upscale, EWA Lanczos for HDR upscale, and bilinear for downscale.
- SDR FSR1 runs at the exact backing-pixel size. On large HiDPI windows this exceeds the typical range for a 1080p source and is an accepted experimental route.

## Source layout

| Area | Role |
|---|---|
| `Sources/PS5Stream` | Session, decode, renderer, HUD, settings, audio, input, and controller feedback |
| `Sources/FramePlanning` | Stream modes, frame planning, color, viewport scaling, controller input policy, and presentation policies |
| `Sources/RenderShaders` | Clear shader, SDR restoration, EWA Lanczos, FSR1 EASU/RCAS, and HDR/SDR transfer |
| `Sources/CPS5` | chiaki-ng bridge |
| `Sources/EnhancementProbe` | Offline super-resolution research executable; not part of the app |
| `Tools` | Build, packaging, and validation scripts |
| `vendor` | Vendored static libraries, versions, checksums, and the chiaki-ng submodule |
| `Tests` | Frame-planning and policy tests |

## Releases

CI triggers on `v*` tags and manual dispatch; branch pushes and pull requests do not build. Pushed tags must match `vMAJOR.MINOR.PATCH` or the job fails. A valid tag publishes a zipped app and SHA-256 checksum through GitHub Release; manual dispatch uploads an artifact. The latest published milestone is `v0.3.2`.

## Contributing

Issues and pull requests are welcome. For bug reports, include:

- macOS version, Mac model, and display refresh rate
- PS5Stream version or commit
- selected mode, scaling mode, and HDR state
- whether the issue reproduces with `--file` and with a real PS5
- the relevant `~/Library/Logs/PS5Stream.log` excerpt

Keep reports reproducible. Do not post pairing data, personal IP addresses, or credentials.

## Project origin

PS5Stream began as a fork of [`rajatonit/macos-nativeplay`](https://github.com/rajatonit/macos-nativeplay) and is developed independently.

## License

AGPL-3.0 with the OpenSSL linking exception, matching chiaki-ng. See [LICENSE](LICENSE).
