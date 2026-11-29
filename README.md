# PS5Stream

<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="PS5Stream: native PS5 Remote Play for Mac at a fixed 1080p60 SDR">
</p>

<p align="center">
  <a href="https://github.com/AhogeK/macos-nativeplay/actions/workflows/build.yml"><img src="https://github.com/AhogeK/macos-nativeplay/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-lightgrey" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-M1%2B-black" alt="Apple silicon M1 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-blue" alt="AGPL-3.0 license"></a>
</p>

**PS5Stream is a native macOS PS5 Remote Play client for Apple silicon.** It decodes the PS5's 1080p60 HEVC stream in hardware, runs Artifact clean-up on the decoded planes, converts 4:2:0 to RGB, and scales that picture once with Catmull-Rom into the window's native pixel size. There is one picture path: 1080p60, 8-bit SDR, no interpolation, no upscaler, no HDR.

> **Project status:** native 1080p60 passthrough with a single Catmull-Rom output scale. The compositor no longer stretches a fixed 1920×1080 drawable, so a fullscreen 16:10 display gets one sharp upscale and black bars instead of a second blur. Deterministic playback holds `shown 60 fps, skipped 0` even with Wi-Fi-style pair delivery. Real-console validation under Wi-Fi/FEC loss remains open. Dark-gradient separation is mitigated by **Artifact clean-up**, on by default.

> Not affiliated with or endorsed by Sony Interactive Entertainment. “PlayStation” and “PS5” are trademarks of Sony Interactive Entertainment Inc.

## Why PS5Stream

Remote Play hides three expensive boundaries: an 8-bit stream, a compositor that can obscure frame-timing problems, and a console that grades for a display it does not have. PS5Stream keeps the native baseline and makes those boundaries visible:

- **One picture path.** Decoded 1080p60 planes → Artifact clean-up → colour conversion → one Catmull-Rom scale into the drawable's pixel size. No frame generation, no neural upscaler, no colour grade.
- **Colour with a fixed contract.** The decoder requests 8-bit `420v`; the shader applies the stream's own YCbCr matrix (BT.709 by default, BT.601/2020 when the stream says so) with the correct video-range offsets. SDR output decodes to linear with Gamma 2.2 and is tagged `extendedLinearSRGB`; `T` cycles Gamma 2.2 → BT.1886 → sRGB for A/B comparison.
- **Artifact clean-up, not sharpening.** A two-scale, edge-protected deband runs on the decoded planes before conversion; it is clamped to the source and on by default.
- **A HUD that works while streaming.** The in-app overlay shows chip, stream resolution, display Hz, FPS, GPU ms, process CPU, memory, frame time, a rolling frametime graph, and placeholders for the future frame-generation/super-resolution stages. Toggle and opacity apply immediately; nothing waits for a relaunch.
- **Telemetry that names the stage.** Network rate, FEC loss, decode errors, callback durations, queue depth, emit gaps, GPU time and presentation cadence are in the window title, the log and the HUD.

## Architecture

Transport, decode, frame planning, rendering and presentation stay separate boundaries:

```mermaid
flowchart LR
    A[PS5 or test clip] --> B[chiaki-ng transport<br/>FEC / input]
    B --> C[Decode inbox<br/>bounded, keyframe-aware]
    C --> D[VideoToolbox HEVC decode<br/>8-bit 420v]
    D --> E[Artifact clean-up<br/>decoded planes]
    E --> F[Metal 4:2:0 to RGB<br/>into 1080p RGBA16F]
    F --> G[Catmull-Rom scale<br/>into native-pixel drawable]
    G --> H[WindowServer presentation]
```

The runtime contract is deliberately small:

- **The decode inbox never silently drops a picture.** A compressed H.265 access unit cannot be dropped mid-GOP without breaking the reference chain, so overflow drops the newest unit and asks the console for an IDR. Keyframes always get through.
- **Native pacing is one picture per 60 Hz source interval.** `PresentationGate` decides from the display link's target timestamp, so a 120 Hz panel shows every other beat, and `NativeDrainPolicy` lets a stuck backlog spend one free beat. `nextDrawable`/encode jitter cannot steal the next beat.
- **Recovery is local.** FEC loss and decode failure request a keyframe; the receive, decode and present paths do not reset each other.

## Requirements

- Apple silicon Mac (M1 or later)
- macOS 26 or later
- PS5 on the same local network with Remote Play enabled (only a standard PS5 has been tested)
- [chiaki-ng](https://github.com/chiaki-ng/chiaki-ng) for initial console pairing

The PS5 sends 1080p60. GPU cost is one 1080p colour conversion plus the clean-up pass; measured around 1–3 ms per frame on an M5 Pro, so every Apple silicon Mac runs the same path.

| Mac | Notes |
|---|---|
| M1 and later | The same fixed 1080p60 SDR path; no preset to choose. |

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

### 3. Settings

Press **S** or **⌘,** to show settings. The panel has exactly five rows:

| Row | Control |
|---|---|
| **Stream** | static `1080p60 · SDR` readout |
| **Clean-up** | Artifact clean-up checkbox; applies on the next frame |
| **Monitor** | in-app performance HUD checkbox and opacity slider; both apply live |
| **Audio** | stream volume (0–100% of the app's mixer) and the microphone checkbox |
| **Controller** | DualSense vibration strength, 0–100% |

The stream volume changes only PS5Stream's own mixer; macOS system volume is untouched. The microphone starts muted and enables only during a live session.

The window title reports effective mode, stream/output size, frames received and shown, GPU ms, latency p50/p95, present gap, queue depth, bitrate, loss and decode time. Latency is a decoder-to-GPU lower bound; it excludes network, game render, encode and scanout.

An end-to-end estimate on a wired 30 fps game is roughly 85–150 ms. This is not competitive-shooter latency; PS5 input sampling and frame pacing dominate.

### Keyboard and controller

| Key | Action |
|---|---|
| `S` / `⌘,` | Show or hide settings |
| `D` | Toggle Artifact clean-up |
| `V` | Dump the next decoded frame's planes (diagnostic) |
| `M` | Toggle microphone |
| `⌃⌘F` | Full screen |
| `⌘Q` | Quit, with a choice to put the PS5 in rest mode |

Without a controller: arrows are the d-pad, `Return` is Cross, `Esc` is Circle, `P` is PS, `O` is Options and `T` is touchpad click. A connected DualSense is forwarded with haptics, adaptive triggers, lightbar and player LEDs.

## Command-line options

Pass options with `open -a PS5Stream --args <options>`, or run `/Applications/PS5Stream.app/Contents/MacOS/PS5Stream <options>` to see the log in Terminal.

| Option | Meaning |
|---|---|
| `--host <address>` | PS5 IP address |
| `--bitrate <kbps>` | Stream bitrate, default `100000` |
| `--file clip.mov` | Play a local file through the renderer instead of the console |
| `--windowed` | Start in a normal window instead of full screen |
| `--screen builtin` | Place the test window on the built-in display |
| `--no-dualsense` | Do not request DualSense features |
| `--seconds <s>` | Quit after this many seconds |
| `--on-quit ask\|rest\|keep` | What to do with the PS5 on quit |
| `--hud`, `--no-hud` | Start with the in-app HUD on or off |
| `--hud-opacity <0…1>` | Start opacity of the in-app HUD |
| `--dump-frame` | Dump the first decoded frame's planes to `/tmp` |
| `--verbose` | Detailed chiaki and render logging |
| `--test-feedback` | Controller self-test: lightbar, motors, L2/R2 |

## Troubleshooting

The Finder log is at `~/Library/Logs/PS5Stream.log`. It prints a stats line every second.

| Problem | Fix |
|---|---|
| Cannot connect | Check Local Network permission and the PS5 IP address. |
| No paired console | Pair the PS5 in chiaki-ng first. |
| Remote Play already in use | Close the other session; the app retries while the console releases it. |
| Stutter or blocky picture | Use Ethernet or lower `--bitrate`; check `lost`, `decode errors` and emit gap in the title. |
| Dark gradients show hard steps | Confirm **Artifact clean-up** is on and compare with `D`; the 8-bit source is the limit. |
| Picture is letterboxed | The shader keeps 16:9 and letterboxes into the drawable; a non-16:9 window shows bars instead of stretching. |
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
open build/PS5Stream.app --args --file samples/test-1080p.mov --windowed
```

Focused unit tests (`PresentationGate` is exercised through playback; the decode-inbox and drain policies have direct tests):

```bash
swift test --filter FramePlanningTests
```

### Source layout

| Area | Role |
|---|---|
| `StreamClient.swift` | Session, wake/rest, audio and video callbacks |
| `HEVCDecoder.swift` | VideoToolbox 8-bit HEVC decode |
| `Renderer.swift` | Metal pipeline, colour handling, native pacing and telemetry |
| `FramePlanning` | `PresentationGate`, `DecodeInboxPolicy`, `NativeDrainPolicy` |
| `ArtifactCleaner.swift` | Deband/deblock on the decoded planes |
| `HUDView.swift`, `SettingsPanel.swift` | Live performance overlay and the five-row settings panel |
| `AudioPlayer.swift`, `Microphone.swift`, `Input.swift`, `DualSenseFeedback.swift` | Audio, input and controller feedback |
| `docs/`, `plans/` | Design notes and measurement history |

## Project direction

PS5Stream is a standalone project forked from [`rajatonit/macos-nativeplay`](https://github.com/rajatonit/macos-nativeplay). It has left the GitHub fork network; the upstream license and attribution are preserved in [LICENSE](LICENSE) and below.

The product is one native path. Frame generation, upscalers, colour grades, split-screen compare, recording and HDR were removed rather than hidden; future work is validation under real Wi-Fi/FEC loss and SDR colour calibration, both of which need a console and a reference display.

## Releasing

GitHub Actions builds the app on macOS 26 for every push to `main` and pull request. Tagging a version attaches a zipped app and checksum to a GitHub Release.

## Contributing

Issues and pull requests are welcome. For bug reports, include:

- macOS version, Mac model and display
- PS5Stream version or commit
- whether the problem reproduces with `--file` and with a real PS5
- the relevant `~/Library/Logs/PS5Stream.log` excerpt

Keep reports reproducible and avoid posting pairing data, personal IP addresses or credentials.

## License

AGPL-3.0 with the OpenSSL linking exception, matching chiaki-ng. See [LICENSE](LICENSE).
