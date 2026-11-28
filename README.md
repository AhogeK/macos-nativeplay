# PS5Stream

<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="PS5Stream: native PS5 Remote Play for Mac with optional 30-to-60 motion and Metal upscaling">
</p>

<p align="center">
  <a href="https://github.com/AhogeK/macos-nativeplay/actions/workflows/build.yml"><img src="https://github.com/AhogeK/macos-nativeplay/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-lightgrey" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-M1%2B-black" alt="Apple silicon M1 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-blue" alt="AGPL-3.0 license"></a>
</p>

**PS5Stream is a native macOS PS5 Remote Play client for Apple silicon.** It decodes the PS5's 1080p60 HEVC stream in hardware, can generate one in-between frame for a 30 fps game, scales to a native / 1440p / 2160p content target, and presents through Metal. SDR is the default; HDR10 is opt-in.

> **Project status:** the hard 30→60 freeze is fixed. Intermittent drops during active controller motion remain the blocking optimization under field validation. Dark-gradient separation is resolved by **Artifact Clean-up**; final-pass deband is a default-on optional filter.

> Not affiliated with or endorsed by Sony Interactive Entertainment. “PlayStation” and “PS5” are trademarks of Sony Interactive Entertainment Inc.

## Why PS5Stream

Remote Play hides three expensive boundaries: a 30 fps game, an 8-bit stream, and a compositor that can obscure frame-timing problems. PS5Stream makes those boundaries visible and tunable.

- **Motion you can choose.** Native stays native. 30→60 generates one phase-0.5 frame only after cadence detection latches a 30 fps game. Static scenes emit real frames only, menus pass through, and the generation planner is a tested pure state machine. There is no fake 90 or 120 fps mode.
- **Picture target, not a marketing multiplier.** Render at Native, 1440p or 2160p with MetalFX, Lanczos, Neural or bilinear scaling. The on-screen badge reports the *content target*, not the letterboxed drawable.
- **Colour work with evidence gates.** SDR uses sRGB presentation without an unverified transfer rewrite. Artifact Clean-up smooths decoded gradients; final-pass deband is a default-on optional dither for remaining 8-bit steps. HDR10 is opt-in.
- **Telemetry that names the stage.** GPU, decoder-to-GPU lower bound, emit gaps, real-frame age, generated/real drops, queue depth, network loss and Apple's Metal HUD are exposed in the window title and settings.

The staged engineering plan is in [`plans/2026-11-28-mac-veyra-roadmap.md`](plans/2026-11-28-mac-veyra-roadmap.md). Active work is eliminating intermittent 30→60 drops during controller movement; later slices cover display calibration, smaller internal boundaries, spatial quality, and optional native-game control.

## Requirements

- Apple silicon Mac (M1 or later)
- macOS 26 or later
- PS5 on the same local network with Remote Play enabled (only a standard PS5 has been tested)
- [chiaki-ng](https://github.com/chiaki-ng/chiaki-ng) for initial console pairing

The PS5 sends 1080p60. GPU cost depends on the content target and scaler:

| Mac | Suggested starting point | Notes |
|---|---|---|
| M5 Pro / M5 Max | Any preset, including Max with 30→60 and Neural HQ | Measured on a 14-inch M5 Pro: Balanced ~5.5 ms GPU/frame, Cool ~3 ms. |
| M5, M4 Pro/Max, M3 Max, M2 Max, M1 Max | Balanced with Neural HQ, or MetalFX at 2160p | Generation adds one frame of latency and ~15 ms per in-between at full 1080p. |
| M4, M3 Pro, M2 Pro, M1 Pro | Cool with Neural fast or MetalFX | Neural HQ is roughly 10–15 ms on this class. |
| M1, M2, M3 base | Cool with MetalFX or Neural fast | Deband and chroma filtering are cheap. |

Ethernet on the PS5 and 5/6 GHz Wi-Fi or Ethernet on the Mac are strongly recommended. The default bitrate is 100 Mbit/s; lower it to 30 or 20 Mbit/s if `lost` rises.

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
2. For wake-from-rest, enable **Stay Connected to the Internet** and **Enable Turning On PS5 from Network** in **Settings → System → Power Saving → Features Available in Rest Mode**.
3. Note the PS5's IPv4 address from **Settings → Network → Connection Status → View Connection Status**. A DHCP reservation is recommended.
4. Install chiaki-ng and register the console with it. Use the 8-digit PIN from **Settings → System → Remote Play → Link Device**.
5. Write down the IP address chiaki-ng shows for the console. PS5Stream reads chiaki-ng's pairing data; chiaki-ng does not need to stay open.

On first launch, enter that IP address and allow macOS Local Network access. To switch consoles later:

```bash
open -a PS5Stream --args --host 10.0.0.42
```

### 3. Tune the picture

Press **S** or **⌘,** to show settings. The panel reports the effective power mode, scaler, output target, motion mode, stream type and monitoring state.

| Setting | What it does |
|---|---|
| **Power** | Cool, Balanced or Max. The app steps down on battery, in Low Power Mode or when hot. |
| **Upscaler** | Neural HQ, Neural fast, MetalFX or bilinear. 1440p uses Lanczos; 2160p uses the selected upscaler. |
| **Output** | Native, 1440p (2K) or 2160p (4K). The final pass letterboxes the content target into the drawable. |
| **Frame generation** | Native or 30→60. Cadence detection latches 30 fps games; static scenes output real frames only; changing menus pass through natively. Active-motion drops are still under optimization. |
| **Sharpness** | CAS after scaling, 0–1. Default 0.5. |
| **Chroma** | Soft, Balanced (Catmull-Rom) or Sharp (Lanczos2) reconstruction of 4:2:0 colour. |
| **Artifact clean-up** | Deband/deblock before upscaling. User-confirmed remedy for dark-gradient separation. |
| **Gradient deband** | Default-on final-pass dither for remaining 8-bit steps. It does not change transfer curves or colour tags; HDR10 behaviour is still unvalidated. |
| **Performance HUD** | Apple's Metal HUD: FPS, GPU time, frame interval and Game Mode. Toggle and opacity apply at next launch. |
| **AI grade / Enhanced look** | Optional colour grades, off by default. They do not add detail. |
| **Microphone** | Sends the Mac microphone to the PS5. Starts muted. |

The window title reports effective settings, stream/output resolution, frames received and shown, GPU ms, latency p50/p95, emit gap p50/p95, real age p50/p95, dropped generated/real frames, queue peak, bitrate, loss and decode time. Latency is a decoder-to-GPU lower bound; it excludes network, game render, encode and scanout.

An end-to-end estimate on a wired 30 fps game is roughly 85–150 ms. This is not competitive-shooter latency; PS5 input sampling and frame pacing dominate.

### Keyboard and controller

| Key | Action |
|---|---|
| `S` / `⌘,` | Show or hide settings |
| `E` | Cycle power mode |
| `U` | Cycle upscaler |
| `I` | Cycle Native ↔ 30→60 |
| `K` | Toggle sharpening |
| `H` | Toggle HDR highlight boost (HDR streams only) |
| `D` | Toggle artifact clean-up |
| `L` / `G` | Toggle enhanced look / AI grade |
| `C` | Split screen: standard left, enhanced right |
| `R` | Start or stop recording |
| `M` | Toggle microphone |
| `⌃⌘F` | Full screen |
| `⌘Q` | Quit, with a choice to put the PS5 in rest mode |

Without a controller: arrows are the d-pad, `Return` is Cross, `Esc` is Circle, `P` is PS, `O` is Options and `T` is touchpad click.

## Command-line options

Pass options with `open -a PS5Stream --args <options>`, or run `/Applications/PS5Stream.app/Contents/MacOS/PS5Stream <options>` to see the log in Terminal.

| Option | Meaning |
|---|---|
| `--host <address>` | PS5 IP address |
| `--hdr` / `--sdr` | Request HDR or SDR; SDR is the default |
| `--bitrate <kbps>` | Stream bitrate, default `100000` |
| `--resolution 1080\|1440\|2160` | Requested stream height; standard PS5 refuses above 1080 |
| `--output-height 0\|1440\|2160` | Content render target; `0` is native stream |
| `--upscaler hq\|fast\|metalfx\|bilinear` | Override the saved upscaler |
| `--interpolate off\|60` | Native or 30→60 frame generation |
| `--chroma soft\|balanced\|sharp` | Chroma reconstruction filter |
| `--deband` / `--no-deband` | Final-pass gradient deband |
| `--frame-latency 1\|2` | `CAMetalDisplayLink.preferredFrameLatency` |
| `--present-probe link\|direct`, `--display-sync on\|off` | Guarded Slice 0 diagnostics, not product defaults |
| `--hud`, `--no-hud`, `--hud-opacity 0.35` | Apple Metal HUD settings, applied at launch |
| `--buffered` | Old six-frame interpolation queue for unstable links |
| `--compare`, `--look`, `--no-look`, `--grade`, `--no-grade` | Start with optional picture settings |
| `--record`, `--file clip.mov` | Record output, or play a local file through the renderer |
| `--verbose`, `--trace-latency` | Detailed chiaki and latency logging |
| `--screen builtin`, `--windowed`, `--on-quit ask\|rest\|keep` | Display, window and quit behaviour |

## Troubleshooting

The Finder log is at `~/Library/Logs/PS5Stream.log`. It prints a stats line every second.

| Problem | Fix |
|---|---|
| Cannot connect | Check Local Network permission and the PS5 IP address. |
| No paired console | Pair the PS5 in chiaki-ng first. |
| Remote Play already in use | Close the other session; the app retries while the console releases it. |
| Stutter or blocky picture | Use Ethernet, lower `--bitrate`, or reduce the upscaler/output target. Check `lost` and emit gap p95. |
| Dark gradients show hard steps | Enable **Artifact Clean-up** first. Gradient deband is default-on; reducing Sharpness and comparing Native vs 2160p isolates the source. |
| Frame generation looks uneven | Known active issue. Check `drop g/r`, `emit gap`, queue depth and `lost`; network FEC recovery is reported separately from local scheduling. |
| Mac hot or loud | Pick Cool or MetalFX. |
| macOS says the app is damaged | Run the `xattr` command from Install. |
| PS button opens Launchpad | Disable the Home button shortcut in **System Settings → Game Controllers**. |

## Build from source

You need Xcode 26 or later, [Homebrew](https://brew.sh) and Python 3.

```bash
git clone https://github.com/AhogeK/macos-nativeplay.git
cd macos-nativeplay
Tools/build-chiaki.sh --deps
Tools/make-app.sh
open build/PS5Stream.app
```

`Tools/build-chiaki.sh --deps` installs Homebrew dependencies and builds `libchiaki`. `Tools/make-app.sh` builds and bundles `build/PS5Stream.app`. It signs with an Apple Development certificate when available, otherwise ad hoc.

Renderer-only testing:

```bash
swift Tools/make-sample.swift samples/test-1080p.mov
open build/PS5Stream.app --args --file samples/test-1080p.mov
```

Focused unit tests:

```bash
swift test --filter FramePlanningTests
```

### Source layout

| Area | Role |
|---|---|
| `StreamClient.swift` | Session, wake/rest, audio and video callbacks |
| `HEVCDecoder.swift` | VideoToolbox decode and HDR peak measurement |
| `Renderer.swift` | Metal pipeline, colour handling, present path and telemetry |
| `FramePlanning` / `FrameInterpolator.swift` | Pure 30→60 decisions and VideoToolbox interpolation |
| `FrameCadence.swift` | Detects repeated pictures from 30 fps games |
| `ArtifactCleaner.swift` | Deband/deblock before upscaling |
| `NeuralUpscaler.swift`, `FSRCNNX*.swift` | FSRCNNX 2× network and Metal 4 tensor path |
| `EnhancedLook.swift`, `NeuralGrade.swift` | Optional colour grades |
| `SettingsPanel.swift`, `Input.swift`, `Recorder.swift` | UI, controller input and recording |
| `plans/` | Roadmap, measurement and standalone-fork decisions |

## Project direction

PS5Stream is being aligned as a standalone project. The recommended GitHub self-service path, its irreversible metadata boundary, and the local-only alternative are documented in [`plans/2026-11-28-standalone-fork-plan.md`](plans/2026-11-28-standalone-fork-plan.md). No repository ownership change is performed by the build scripts.

Development uses a staged roadmap:

1. **Slice 0 — complete:** low-latency baseline, present-path probes, and measured attribution of GPU/present gaps.
2. **Active — Slice 0 follow-up:** eliminate intermittent 30→60 drops during controller movement.
3. **Slice 1:** SDR/HDR10 calibration with pixel-level A/B.
4. **Slice 2:** lightweight internal boundaries and UI收口.
5. **Slice 3:** spatial scaling quality, motion optimization, and optional native-game control.

See [`plans/2026-11-28-mac-veyra-roadmap.md`](plans/2026-11-28-mac-veyra-roadmap.md) for decisions, gates, evidence gaps and sources.

## Releasing

GitHub Actions builds the app on macOS 26 for every push to `main` and pull request. Tagging a version attaches a zipped app and checksum to a GitHub Release.

## Contributing

Issues and pull requests are welcome. For bug reports, include:

- macOS version, Mac model and display
- PS5Stream version or commit
- stream mode, output target, upscaler and frame-generation setting
- the relevant `~/Library/Logs/PS5Stream.log` excerpt
- whether the problem reproduces with `--file` and with a real PS5

Keep reports reproducible and avoid posting pairing data, personal IP addresses or credentials.

## License

AGPL-3.0 with the OpenSSL linking exception, matching chiaki-ng. See [LICENSE](LICENSE). FSRCNNX weights are by igv and licensed LGPL-3.0.
