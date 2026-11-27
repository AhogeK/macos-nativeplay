# PS5Stream

A native macOS PS5 Remote Play client focused on picture quality, a 30→60 motion pipeline under active stability work, and low latency. The PS5's 1080p60 HEVC stream is hardware-decoded, optionally interpolated from 30 to 60 fps, scaled to a native/1440p/2160p target, and presented through Metal. SDR is the default; HDR10 is opt-in.

Connection and pairing use the [chiaki-ng](https://github.com/chiaki-ng/chiaki-ng) library in `vendor/chiaki-ng`. The player, renderer, input, controller feedback and settings code live in `Sources/PS5Stream`.

> Not affiliated with or endorsed by Sony Interactive Entertainment. “PlayStation” and “PS5” are trademarks of Sony Interactive Entertainment Inc.

> **Current status:** the hard 30→60 freeze is fixed, but intermittent frame drops during active motion are still being optimized. Dark-gradient separation is removed by **Artifact Clean-up**; final-pass deband remains a fallback.

## Why this exists

Remote Play is usually limited by a 30 fps game, an 8-bit stream, and a compositor that hides frame-timing problems. PS5Stream targets those three boundaries directly:

- **30→60 motion**: VideoToolbox generates one in-between frame for a 30 fps game. Native 60 fps streams are never generated. There is no fake 90 or 120 fps mode. Hard freezes are fixed; intermittent drops remain the active blocking issue.
- **Picture target**: render at 1080p, 1440p or 2160p, with Neural, MetalFX, Lanczos or bilinear scaling. The on-screen badge reports the content target, not the letterboxed drawable.
- **Display behaviour**: SDR sRGB presentation without an unverified transfer rewrite, optional HDR10 highlight expansion, Artifact Clean-up for smooth gradients, and fallback gradient deband, chroma reconstruction and CAS sharpening.
- **Measurement**: GPU, decoder-to-present latency, emit gaps, dropped generated/real frames, queue depth, network loss and the Apple Metal HUD are exposed in the window title and settings panel.

Current engineering priorities are tracked in [`plans/2026-11-28-mac-veyra-roadmap.md`](plans/2026-11-28-mac-veyra-roadmap.md). The active work is eliminating intermittent 30→60 drops during controller movement; dark-gradient separation has been resolved by Artifact Clean-up.

## Requirements

- Apple Silicon Mac (M1 or later).
- macOS 26 or later.
- A PS5 on the same local network with Remote Play enabled. Only a standard PS5 has been tested.
- [chiaki-ng](https://github.com/chiaki-ng/chiaki-ng) for initial console pairing.

The PS5 always sends 1080p60. What changes between Macs is how much GPU work you can afford:

| Mac | Suggested settings | Notes |
|---|---|---|
| M5 Pro / M5 Max | Any preset, including Max with 30→60 and Neural HQ | Measured on a 14" M5 Pro: Balanced ~5.5 ms GPU/frame, Cool ~3 ms. |
| M5, M4 Pro/Max, M3 Max, M2 Max, M1 Max | Balanced with Neural HQ, or MetalFX at 2160p | Generation costs ~15 ms per in-between at full 1080p and adds one frame of latency. |
| M4, M3 Pro, M2 Pro, M1 Pro | Cool with Neural fast or MetalFX | Neural HQ is roughly 10–15 ms here. |
| M1, M2, M3 base | Cool with MetalFX or Neural fast | Deband and chroma filtering are cheap. |

Ethernet on the PS5 and 5/6 GHz Wi-Fi or Ethernet on the Mac are strongly recommended. The default bitrate is 100 Mbit/s; lower it to 30 Mbit/s or 20 Mbit/s if the `lost` counter rises.

## Install

1. Download `macos-nativeplay-<version>.zip` from [Releases](https://github.com/AhogeK/macos-nativeplay/releases) and unzip it.
2. Move **PS5Stream.app** to **Applications**.
3. The app is not notarised, so clear the download flag once:

   ```bash
   xattr -dr com.apple.quarantine /Applications/PS5Stream.app
   ```

   Alternatively, open it, dismiss the warning, then use **System Settings → Privacy & Security → Open Anyway**.

Each release includes a `.sha256` file:

```bash
shasum -a 256 -c macos-nativeplay-<version>.zip.sha256
```

## Set up the PS5 and pair it

1. On the PS5, enable **Settings → System → Remote Play → Enable Remote Play**.
2. For wake-from-rest, enable **Stay Connected to the Internet** and **Enable Turning On PS5 from Network** under **Settings → System → Power Saving → Features Available in Rest Mode**.
3. Note the PS5's IPv4 address from **Settings → Network → Connection Status → View Connection Status**. A DHCP reservation is recommended.
4. Install chiaki-ng and register the console with it. Use the 8-digit PIN from **Settings → System → Remote Play → Link Device**.
5. Write down the IP address chiaki-ng shows for the console. PS5Stream reads chiaki-ng's pairing data; chiaki-ng does not need to stay open.

On first launch PS5Stream asks for that IP address and macOS asks for Local Network access. Allow it. Use `open -a PS5Stream --args --host 10.0.0.42` later to switch consoles.

## Using it

Press **S** or **⌘,** to show the settings panel. It shows the effective power mode, scaler, output target, motion mode, stream type and monitoring state.

| Setting | What it does |
|---|---|
| **Power** | Cool, Balanced or Max. The app steps down on battery, in Low Power Mode or when hot. |
| **Upscaler** | Neural HQ, Neural fast, MetalFX or bilinear. 1440p uses Lanczos; 2160p uses the selected upscaler. |
| **Output** | Native stream, 1440p (2K) or 2160p (4K). The final present pass letterboxes the content target into the drawable. |
| **Frame generation** | Native or 30→60. Only sources measured at 20–42 fps generate one phase-0.5 frame; menus/loading screens that jump to 60 fps pass through natively. The model has a 100 ms timeout and a pure planning state machine keeps duplicate frames from corrupting interpolation endpoints. Intermittent active-motion drops are still under optimization. |
| **Sharpness** | CAS after scaling, 0–1. Default 0.5. |
| **Chroma** | Soft, Balanced (Catmull-Rom) or Sharp (Lanczos2) reconstruction of 4:2:0 colour. |
| **Gradient deband** | Fallback final-pass dither that breaks up hard 8-bit steps without changing transfer curves or colour tags. Use Artifact Clean-up first when dark gradients separate. |
| **Artifact clean-up** | Deband/deblock before upscaling. User-confirmed remedy for dark-gradient separation; edges and texture are left as decoded. |
| **Performance HUD** | Apple's Metal HUD: FPS, GPU time, frame interval and Game Mode. Toggle and opacity apply at the next launch. |
| **AI grade / Enhanced look** | Optional colour grades, off by default. They do not add detail. |
| **Microphone** | Sends the Mac microphone to the PS5. Starts muted. |

The window title reports effective settings, stream/output resolution, frames received and shown, GPU ms, latency p50/p95, emit gap p50/p95, real age p50/p95, dropped generated/real frames, queue peak, bitrate, loss and decode time. Latency is the decoder-to-GPU lower bound; it excludes network, game render, encode and scanout.

An end-to-end estimate on a wired 30 fps game is roughly 85–150 ms. This is not competitive-shooter latency; the PS5's own input sampling and frame pacing dominate.

### Keys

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

### Command-line options

Pass options with `open -a PS5Stream --args <options>`, or run `/Applications/PS5Stream.app/Contents/MacOS/PS5Stream <options>` to see the log in Terminal.

| Option | Meaning |
|---|---|
| `--host <address>` | PS5 IP address |
| `--hdr` / `--sdr` | Request HDR or SDR. SDR is the default. |
| `--bitrate <kbps>` | Stream bitrate, default `100000` |
| `--resolution 1080\|1440\|2160` | Requested stream height; standard PS5s refuse above 1080 |
| `--output-height 0\|1440\|2160` | Content render target; `0` is native stream |
| `--upscaler hq\|fast\|metalfx\|bilinear` | Override the saved upscaler |
| `--interpolate off\|60` | Native or 30→60 frame generation |
| `--chroma soft\|balanced\|sharp` | Chroma reconstruction filter |
| `--deband` / `--no-deband` | Final-pass gradient deband |
| `--frame-latency 1\|2` | `CAMetalDisplayLink.preferredFrameLatency` |
| `--present-probe link\|direct`, `--display-sync on\|off` | Guarded Slice 0 diagnostics, not product defaults |
| `--hud`, `--no-hud`, `--hud-opacity 0.35` | Apple Metal HUD settings, applied at launch |
| `--buffered` | Use the old six-frame interpolation queue for unstable links |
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
| Dark gradients show hard steps | Enable **Artifact Clean-up** first. Final-pass deband is a fallback; reducing Sharpness and comparing Native vs 2160p can help isolate the source. |
| Frame generation looks uneven | This is a known active issue. Check `drop g/r`, `emit gap`, `stillScene`, `sourceFPS`, queue depth and `lost`; network FEC recovery is reported separately from local scheduling. |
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
| `Renderer.swift` | Metal pipeline, colour handling, present path, telemetry |
| `FramePlanning` / `FrameInterpolator.swift` | Pure 30→60 decisions and VideoToolbox interpolation |
| `FrameCadence.swift` | Detects repeated pictures from 30 fps games |
| `ArtifactCleaner.swift` | Deband/deblock before upscaling |
| `NeuralUpscaler.swift`, `FSRCNNX*.swift` | FSRCNNX 2× network and Metal 4 tensor path |
| `EnhancedLook.swift`, `NeuralGrade.swift` | Optional colour grades |
| `SettingsPanel.swift`, `Input.swift`, `Recorder.swift` | UI, controller input and recording |
| `plans/` | Roadmap, measurement and standalone-fork decisions |

## Project direction

The project is being shaped into a standalone repository. The current plan and decision record are in `plans/`; the fork detachment options are documented in [`plans/2026-11-28-standalone-fork-plan.md`](plans/2026-11-28-standalone-fork-plan.md). No repository ownership change is performed by the build scripts.

Development uses a staged roadmap: Slice 0 established the low-latency baseline and measurement harness; active work is eliminating intermittent 30→60 drops during controller movement. Dark-gradient separation is resolved by Artifact Clean-up. Later slices cover display calibration, smaller internal boundaries, quality/motion work and optional native-game control. See [`plans/2026-11-28-mac-veyra-roadmap.md`](plans/2026-11-28-mac-veyra-roadmap.md).

## Releasing

GitHub Actions builds the app on macOS 26 for every push to `main` and pull request. Tagging a version attaches a zipped app and checksum to a GitHub Release.

## License

AGPL-3.0 with the OpenSSL linking exception, matching chiaki-ng. See [LICENSE](LICENSE). FSRCNNX weights are by igv and licensed LGPL-3.0.
