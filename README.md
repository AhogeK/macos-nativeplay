# macos-nativeplay

PS5 Remote Play as a native Mac app (**PS5Stream.app**). The PS5's 1080p60 HEVC stream is decoded in hardware, cleaned of compression artifacts, and rendered at the stream's own 1080p or a fixed 1440p/2160p target, with a neural network, MetalFX or Lanczos for the larger targets, and shown in SDR by default (HDR is opt-in) on an XDR display. For a 30 fps source it can generate one in-between frame: 30→60, never 120.

The connection and pairing use the library from [chiaki-ng](https://github.com/chiaki-ng/chiaki-ng) (a git submodule in `vendor/chiaki-ng`). The video, audio, input, controller feedback and rendering code is in `Sources/PS5Stream`.

> Not affiliated with or endorsed by Sony Interactive Entertainment. "PlayStation" and "PS5" are trademarks of Sony Interactive Entertainment Inc.

- [Requirements](#requirements)
- [Install](#install)
- [Set up the PS5 and pair it](#set-up-the-ps5-and-pair-it)
- [First launch](#first-launch)
- [Using it](#using-it)
- [Troubleshooting](#troubleshooting)
- [Build from source](#build-from-source)
- [Releasing a new version](#releasing-a-new-version)
- [License](#license)

## Requirements

**Every Mac needs:**

- **An Apple Silicon Mac** (M1 or later). Intel Macs aren't supported.
- **macOS 26 (Tahoe) or later.**
- **A PS5 on the same local network**, with Remote Play turned on. Only a standard PS5 has been tested.
- **chiaki-ng**, used once to pair the console (see below).

**What each Mac can run**

The stream is always 1080p60; the PS5 refuses higher resolutions for Remote Play. What changes from Mac to Mac is how much GPU work you can afford to make it look better. At 60 fps there are 16.7 ms per frame, and below ~10 ms of GPU work the Mac stays cool and quiet.

Only the M5 Pro has been measured. The M5 family has neural accelerators in the GPU, which run the upscaling network faster than earlier chips. Figures for other Macs are estimates scaled by GPU size; the window title shows the real number for your Mac, so check it.

| Mac | Suggested settings | Notes |
|---|---|---|
| M5 Pro / M5 Max | Anything, including **Max** (30→60 frame generation + Neural HQ) | Measured on a 14" M5 Pro: Balanced ~5.5 ms, Cool ~3 ms of GPU work per frame. |
| M5, M4 Pro / Max, M3 Max, M2 Max, M1 Max | **Balanced** (Neural HQ, 60 fps). Max may work on Max-class chips. | 30→60 frame generation from a 30 fps source costs ~15 ms per in-between at full 1080p and adds one frame of latency. Native 60 fps streams are never generated. |
| M4, M3 Pro, M2 Pro, M1 Pro | **Cool** (Neural fast) or upscaler **MetalFX**; try Neural HQ and watch the GPU ms | Neural HQ is roughly 10–15 ms here, which leaves little headroom. |
| M1, M2, M3 (base) | **Cool** with upscaler **MetalFX** or **Neural fast** | Clean-up (~0.5 ms) and highlight boost are cheap and fine on every Mac. |

**Display**

- **HDR and highlight boost** need an HDR display: the XDR screen on a 14"/16" MacBook Pro (M1 Pro and later), a Pro Display XDR, or another HDR monitor. On other screens, macOS tone-maps the HDR stream to SDR. SDR is the default (pass `--hdr` to opt in): it looks sharper at the same bitrate, and the PS5's HDR tone map is often worse.
- **Frame generation** is only **30→60**: for a 30 fps game it drops the repeated PS5 pictures and generates one full-resolution frame at phase 0.5, so the picture updates every display frame with one frame of added latency. The generated and real frames use the same upscaler, so sharpness does not alternate. A native 60 fps game is shown untouched. There is no 90/120 generation; the on-screen rate never exceeds the real stream plus its optional in-between.
- **SDR colour** is presented as sRGB, the same treatment chiaki's OpenGL renderer uses. Tagging BT.709 OETF pixels with CoreGraphics' ITU-R BT.709 space made it apply BT.1886 display gamma and crush near-black detail; an explicit BT.709→sRGB decode over-lifted shadows. sRGB keeps the original contrast and shadow detail.

**Network**

- Connect the PS5 with **Ethernet** if you can. Put the Mac on **5 GHz or 6 GHz Wi-Fi** (Wi-Fi 6/6E/7) close to the router, or use Ethernet.
- The default bitrate is **100 Mbit/s**, the top of chiaki-ng's range, for the best image on a wired link. If the picture stutters or the title's `lost` count climbs, lower it: 30 Mbit/s is visually transparent for a 1080p H.265 stream and leaves headroom for scene-change bursts; 20 Mbit/s is a safer Wi-Fi fallback.

**Controller**

- **DualSense, connected by USB**, gets rumble, adaptive triggers, lightbar and player LEDs, touchpad and motion. Bluetooth works for buttons; feedback is only tested over USB. PS5 haptics are converted to the two motors at chiaki-ng's gain, so the controller's own intensity setting keeps its levels distinct instead of saturating at the top.
- Without a controller you can use the keyboard (see [Keys](#keys)).

## Install

1. Download the latest `macos-nativeplay-<version>.zip` from [Releases](https://github.com/rajatonit/macos-nativeplay/releases) and unzip it.
2. Move **PS5Stream.app** to **Applications**.
3. The app isn't notarised by Apple, so macOS blocks it the first time. Clear the download flag once in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/PS5Stream.app
   ```

   You can also open it, click **Done** on the warning, then go to **System Settings > Privacy & Security** and click **Open Anyway**.

Each release also has a `.sha256` file if you want to check the download (`shasum -a 256 -c macos-nativeplay-<version>.zip.sha256`).

## Set up the PS5 and pair it

You only do this once.

**On the PS5:**

1. **Settings > System > Remote Play** → turn on **Enable Remote Play**.
2. To let the Mac wake the PS5 from rest mode: **Settings > System > Power Saving > Features Available in Rest Mode** → turn on **Stay Connected to the Internet** and **Enable Turning On PS5 from Network**.
3. Note the PS5's IP address: **Settings > Network > Connection Status > View Connection Status** → **IPv4 Address**. It's best to give the PS5 a fixed address (DHCP reservation) in your router, so it doesn't change.

**Pair with chiaki-ng** (PS5Stream reads the pairing chiaki-ng saves):

1. Install chiaki-ng from its [releases page](https://github.com/chiaki-ng/chiaki-ng/releases).
2. Open chiaki-ng. Your PS5 should appear; if it doesn't, add it with its IP address.
   **Write down the IP address chiaki-ng shows under your PS5's name.** PS5Stream asks for it on first launch.
3. Choose to register the console. chiaki-ng asks for your PSN account ID (it can look it up for you when you sign in to PSN) and a PIN.
4. On the PS5, go to **Settings > System > Remote Play > Link Device** to get the 8-digit PIN, and enter it in chiaki-ng.
5. Optional: if your PS5 profile has a login passcode, save it in chiaki-ng's console settings, so PS5Stream can sign in without asking.

You can close chiaki-ng after pairing. It doesn't need to run alongside PS5Stream.

## First launch

1. Open **PS5Stream** and enter the PS5's IP address when asked: the one chiaki-ng shows for your console (or the one from the PS5's network settings). It's remembered for next time.
2. When macOS asks to **find devices on your local network**, click **Allow**. Without this the app can't reach the PS5.
3. If the PS5 is in rest mode, it wakes up. If your profile has a passcode and chiaki-ng doesn't have it saved, the app asks for it.
4. The game appears. Press **S** to open the settings panel.

On first launch the app picks a matching picture target: a Retina/4K display starts at **2160p + MetalFX**, a 1440p display at **1440p + MetalFX**, and a 1080p display at **Native stream**. Explicit CLI flags or a saved choice always win; change it under **Output**.

To connect to a different PS5 address later, run:

```bash
open -a PS5Stream --args --host 10.0.0.42
```

## Using it

### Settings panel

Press **S** (or **⌘,**, or choose **Show/Hide Settings** from the menu bar) to show or hide the panel over the video. Every option can be changed there with a click, and the panel shows what's actually running. A **Content** badge in the top-right reports the stream/output resolution (`1080p native`, `1080p → 1440p (2K)`, or `1080p → 2160p (4K)`), so it does not get confused with the letterboxed drawable. In full screen the pointer stays visible while the panel is open. After a click, keys go straight back to the game.

| Setting | What it does |
|---|---|
| **Power** | **Cool**: Neural fast at 60 fps, the least GPU work. **Balanced** (default): Neural HQ at 60 fps. **Max**: Neural HQ, with 60 fps interpolation for 30 fps games (120 is optional in Motion). The app steps down by itself when the Mac gets hot, and uses Cool on battery or in Low Power Mode; plugging the charger back in restores your choice. |
| **Upscaler** | How the 1080p stream is enlarged to the screen. **Neural HQ** and **Neural fast** run the FSRCNNX neural network on the GPU (the sharpest results). **MetalFX** is Apple's spatial upscaler. **Bilinear** is plain resizing, the cheapest. |
| **Output** | **Native stream** renders the 1080p stream itself (1920×1080), not the window size. **1440p (2K)** and **2160p (4K)** render fixed 16:9 targets (2560×1440 or 3840×2160 for a 1080p stream). 1440p uses one Lanczos pass and skips the neural network. 2160p uses the selected upscaler; when Neural HQ produces exactly 2×, the extra Lanczos is skipped. On the internal 4112×2312 panel the final present still scales 4K to the window. **4K + Neural HQ is ~12 ms on a clean process; use MetalFX (~4 ms) or Neural fast (~6–7 ms) for more headroom.** |
| **Sharpness** | Contrast-adaptive sharpening after scaling, 0–1 (default 0.5). Restores bite to edges and texture without halos; `K` toggles it. |
| **Chroma** | How the quarter-resolution colour (4:2:0) is reconstructed. **Soft** is bilinear (most faithful), **Balanced** (default) is Catmull-Rom (crisp edges), **Sharp** is Lanczos2 (more bite, slight ringing). All use a 4×4 tap footprint; only the filter changes. |
| **Frame generation** | Apple's VideoToolbox machine-learning interpolation, **Native or 30→60** (default Native). It only generates for a 30 fps source: the PS5 sends each picture twice in its 60 fps stream, so repeats are dropped and one full-resolution phase-0.5 frame is generated, giving true 60 fps with one frame of added latency. A small queue holds the generated/real pair plus the next arrival; when the display is late, a generated frame is dropped before a real one. Generation is rate-matched, so a game drifting between 30 and 40 fps does not produce 64–74 frames/s. Generated and real frames use the same upscaler. If the model is busy, that frame is shown without an in-between but still through the same serial queue, so it can never overtake an older frame (the earlier "rewind" bug). Once a game is identified as 30 fps, it stays 30→60 for the stream. A native 60 fps source is shown untouched; no 90/120 mode. |
| **Present** | How far ahead `CAMetalDisplayLink` may acquire a drawable: **1** or **2** (default) frames. `preferredFrameLatency` only accepts these two values; 3 is not a valid API option. Lower values can reduce queued frames, but compositing still dominates here. The trace line now reports `target-lead` (planned present minus callback) and `pres-lag` (actual present minus planned) so the remaining path is visible. |
| **Performance HUD** | Apple's Metal HUD in the top-right: FPS, GPU time, frame interval, memory and Game Mode. The checkbox and opacity slider take effect at the next launch. |
| **AI grade** | Off by default, with a strength slider (0–1.5×). A small neural network that shifts the picture's light and colour toward real camera footage: richer foliage and sky, warmer natural light, truer contrast. It adapts to each scene, but it only changes light and colour, so it can't smear or invent detail. About 1.5 ms per frame. Works with or without the enhanced look. |
| **Enhanced look** | Off by default. A grade on the upscaled picture: more local contrast (depth in clouds, buildings and faces), richer muted colours, a gentle contrast curve and a faint cinematic tint. It's a colour grade of the video, not re-rendering, so it can't add detail or lighting the game didn't draw. Under 0.5 ms per frame. Try it with split screen (`C`) to see the difference. |
| **Artifact clean-up** | Smooths the banding and blocky steps that compression leaves in sky, fog and dark areas, before upscaling. Edges and texture are left as decoded. About 0.2 ms per frame. |
| **Microphone** | Sends the Mac's microphone to the PS5 for party and game chat. Starts muted. |

All settings except the microphone are remembered between launches.

### Keys

| Key | Action |
|---|---|
| `S` / `⌘,` | Show or hide the settings panel |
| `E` | Cycle power mode (Cool → Balanced → Max) |
| `U` | Cycle upscaler |
| `I` | Cycle frame generation (Off → 60 → 120) |
| `K` | Toggle sharpening (0 ↔ 0.5) |
| `H` | Toggle HDR highlight boost (HDR streams only) |
| `D` | Toggle artifact clean-up |
| `L` | Toggle the enhanced look |
| `G` | Toggle the AI grade |
| `C` | Split screen: standard picture on the left, enhanced on the right |
| `R` | Start or stop recording the picture to `~/Movies` |
| `M` | Toggle microphone |
| `⌃⌘F` | Full screen |
| `⌘Q` | Quit (asks whether to put the PS5 in rest mode) |

Without a controller: arrow keys are the d-pad, `Return` is Cross, `Esc` is Circle, `P` is the PS button, `O` is Options and `T` is the touchpad click.

### Other features

- **Wake and rest.** The app wakes the PS5 from rest mode before connecting. On quit it offers **Rest Mode**, **Leave On** or **Cancel**, with a "Remember my choice" box. To be asked again: `defaults delete local.ps5stream.player quitAction`.
- **PS button.** The DualSense PS button opens the PS5's menu, not Launchpad or Apple Arcade.
- **PS5 keyboard.** When the PS5 asks for text, a Mac text box opens.
- **Busy console.** If the PS5 is still closing a previous session, the app retries automatically.
- **Mouse pointer.** It's hidden over the video in full screen.

### Window title

The title bar shows live stats: power mode, upscaler, HDR/SDR, `clean` when clean-up is on, resolution, frames received and shown per second, **GPU ms per frame**, **latency p50/p95**, queue peak, network bitrate, lost frames, decode time and the stream's peak brightness. Latency is measured from the decoder handing over a frame to its GPU work finishing: a lower bound that leaves out network, decode and the compositor. If p95 is high, try Off or a lighter upscaler; if the queue peak sits at its limit, the link is delivering bursts faster than the display can show them.

On a local wired PS5 (ping RTT 2.1 ms), a 30 fps game upscaled to 4112x2312 measured 46–66 ms p50 / 55–72 ms p95 from decoded frame to finished GPU frame, with 59–60 shown, 0–1 skips and decode 1.3–3.4 ms. That is the app-side lower bound. The rest of the chain is the controller report (about 1–4 ms), the PS5's input sampling and game render (0–33 ms for a 30 fps game, plus encode), one network hop each way and the display's scanout. End-to-end is roughly 85–150 ms, most likely around 110 ms: fine for a 30 fps game like GTA6, not competitive-shooter latency. The input path itself is event-driven (no polling, no artificial delay): `Input.publish` runs on every GameController `valueChanged` and chiaki's feedback thread sends on change.

### Command-line options

Pass options with `open -a PS5Stream --args <options>`, or run `/Applications/PS5Stream.app/Contents/MacOS/PS5Stream <options>` to see the log in Terminal.

| Option | Meaning |
|---|---|
| `--host <address>` | PS5 IP address (remembered) |
| `--hdr` | Ask for HDR instead of SDR. SDR is the default: the PS5's HDR tone map often looks worse, and HDR clips cost 1–5 MB/s of the link. |
| `--bitrate <kbps>` | Stream bitrate, default `100000` (100 Mbit/s) |
| `--no-dualsense` | Ask for plain rumble instead of DualSense haptics and adaptive triggers. DualSense features are on by default, even if the controller connects after launch. |
| `--windowed` | Start in a window instead of full screen. Live streams start full screen by default. |
| `--interpolate off\|60` | Start with Native stream or 30→60 frame generation (30 fps sources only). 60 runs in Balanced/Max. |
| `--chroma soft\|balanced\|sharp` | Chroma reconstruction filter, default `balanced`. |
| `--buffered` | Keep up to six frames while interpolating (the old queue) for unstable Wi-Fi; fewer drops, more latency. |
| `--resolution 1080\|1440\|2160` | Ask for a higher stream resolution. Standard PS5s refuse anything above 1080. |
| `--output-height 0\|1440\|2160` | Render target: `0` is the stream's own 1080p (default), or a fixed 1440p/2160p target. |
| `--upscaler hq\|fast\|metalfx\|bilinear` | Override the saved upscaler for this launch. |
| `--screen builtin` | Put the initial window on the built-in XDR display instead of the focused display (useful for repeatable tests). |
| `--frame-latency 1\|2` | Override `CAMetalDisplayLink.preferredFrameLatency` for this launch (default 2). |
| `--on-quit ask\|rest\|keep` | What happens to the PS5 when you quit |
| `--verbose` | Print chiaki's log and pipeline counters |
| `--file clip.mov` | Play a local video through the renderer, without a console |
| `--compare` | Start in split-screen compare mode |
| `--look`, `--no-look` | Start with the enhanced look on or off |
| `--grade`, `--no-grade`, `--grade-strength 1.2` | Start with the AI grade on or off, and its strength |
| `--hud`, `--no-hud`, `--hud-opacity 0.35` | Apple's Metal performance HUD (default on at 35% opacity). The setting applies at launch. |
| `--record` | Start recording as soon as the picture appears |

### Recording a demo clip

Recording saves what the app actually renders: full resolution, at the frame rate on screen (Native stream or 30→60 generated), with no Screen Recording permission needed. HDR is converted to SDR so the clip looks right everywhere. A `.stats.txt` file with the per-second fps and GPU numbers is saved next to the video.

1. Apple's Metal performance HUD is on by default; toggle it under **Settings → Monitor** and set its opacity there. It is a window overlay, so it does not appear in recordings.
2. Press **C** for the split screen (plain scaling on the left, the full pipeline on the right). It's most convincing with fine detail: foliage, fences, signs, distant buildings.
3. Press **R** to start recording, play for 20–30 seconds, then press **R** again.
4. Make a captioned 1080p clip from it:

   ```bash
   swift Tools/make-demo.swift ~/Movies/"PS5Stream 2026-11-22 at 21.30.00.mp4" --start 5 --duration 20
   ```

   It adds a title, labels for the two halves, and a link to this project at the end. If the fps counter wasn't on, it also captions each second with the measured mode, fps and GPU time (`--captions` forces these on). Change the text with `--title` and `--link`. The result is saved next to the recording as `… demo.mp4`.

Most video sites and players show 60 fps at most; the recorder never produces above 60 fps now that 120 generation is removed.

## Troubleshooting

The log is at `~/Library/Logs/PS5Stream.log` when the app is opened from Finder. It prints a stats line every second.

| Problem | Fix |
|---|---|
| "No route to host", or it never connects | Local Network permission is off. Turn on PS5Stream in **System Settings > Privacy & Security > Local Network**. Also check the IP address hasn't changed. |
| "No paired console found" | Pair the PS5 in chiaki-ng first (see above). |
| "Remote Play is already in use" | Another device is streaming, or the PS5 is still closing the last session. The app retries; otherwise close the other session. |
| It doesn't wake from rest mode | Turn on the two rest-mode network options on the PS5 (see setup). |
| Stutter or blocky picture | Use Ethernet for the PS5, move the Mac closer to the router, or lower `--bitrate`. The `lost` count in the title shows network loss. |
| Mac gets hot or loud | Pick **Cool** in the settings panel, or switch the upscaler to MetalFX. |
| macOS says the app is damaged or can't be opened | Run the `xattr` command from [Install](#install). |
| The PS button opens Launchpad | Check the controller is a DualSense. In **System Settings > Game Controllers**, turn off the Home button shortcut. |

## Build from source

You need Xcode 26 or later, [Homebrew](https://brew.sh) and Python 3.

```bash
git clone https://github.com/rajatonit/macos-nativeplay.git
cd macos-nativeplay
Tools/build-chiaki.sh --deps
Tools/make-app.sh
open build/PS5Stream.app
```

- `Tools/build-chiaki.sh --deps` installs the Homebrew packages, fetches the chiaki-ng submodule and builds `libchiaki`. Run it again only when the submodule changes; leave out `--deps` once the packages are installed.
- `Tools/make-app.sh` builds the app and wraps it in `build/PS5Stream.app`. Homebrew libraries are linked statically, so the app runs on Macs without Homebrew.
- If you have an Apple Development certificate, the script signs with it. The signature then stays the same across rebuilds, so macOS remembers the Local Network and microphone permissions. Otherwise it signs ad hoc.

To test the renderer without a console:

```bash
swift Tools/make-sample.swift samples/test-1080p.mov
open build/PS5Stream.app --args --file samples/test-1080p.mov
```

**Source layout:**

| File | Role |
|---|---|
| `StreamClient.swift` | Session, wake and rest, audio and video callbacks (libchiaki) |
| `HEVCDecoder.swift` | VideoToolbox hardware decode, HDR peak measurement |
| `Renderer.swift` | Metal rendering, colour conversion, highlight boost, power modes |
| `ArtifactCleaner.swift` | Deband and deblock pass before upscaling |
| `NeuralUpscaler.swift`, `FSRCNNX*.swift` | FSRCNNX 2x network; the HQ path uses Metal 4 tensor ops (generated by `Tools/gen-fsrcnnx.py`) |
| `FrameInterpolator.swift` | 30 → 60 fps with VideoToolbox frame interpolation; native 60 fps streams pass through |
| `FrameCadence.swift` | Detects the game's real frame rate (30 fps games arrive as repeated frames in the 60 fps stream) |
| `EnhancedLook.swift` | Enhanced look: local contrast, vibrance, grade (L) |
| `NeuralGrade.swift`, `NeuralGradeWeights.swift` | AI grade network (G); the weights are generated by `Tools/relight/train.py` |
| `SettingsPanel.swift` | On-screen settings panel |
| `Recorder.swift` | Recording to `~/Movies` (R) |
| `Input.swift`, `DualSenseFeedback.swift` | Controller input, PS button, haptics, triggers, lightbar |
| `PowerSource.swift` | Battery and charger detection |

### How the AI grade was trained

The network that ships (290 KB) was trained once, offline; users never need anything below. The scripts are in `Tools/relight` so it can be retrained or improved:

1. `swift Tools/relight/extract.swift Tools/relight/data/frames ~/Movies/PS5Stream*.mp4` pulls clean frames from recordings (skipping anything with the enhanced look or split screen baked in).
2. `Tools/relight/teacher.py --strength 0.5 --width 512` makes "photoreal" versions of each frame with [FLUX.1-schnell](https://huggingface.co/black-forest-labs/FLUX.1-schnell) (Apache 2.0; needs a Hugging Face account that has accepted the model's terms, about 32 GB of downloads and 48 GB of memory).
3. `Tools/relight/train.py --teacher s0.50_w512` trains the network (an HDRNet-style bilateral grid) to copy the light and colour part of those changes, and writes `Sources/PS5Stream/NeuralGradeWeights.swift`.

Set up the Python environment with `uv venv Tools/relight/.venv && VIRTUAL_ENV=Tools/relight/.venv uv pip install torch diffusers transformers accelerate sentencepiece protobuf safetensors "huggingface_hub[cli]" pillow numpy`. The current weights were trained on 187 frames of daytime GTA VI; more varied footage (night, interiors, other games) would make it more general.

## Releasing a new version

GitHub Actions (`.github/workflows/build.yml`) builds the app on a macOS 26 runner for every push to `main` and every pull request. The zipped app is attached to each run as an artifact.

To publish a release, tag a commit with a version and push the tag:

```bash
git tag v1.1.0
git push origin v1.1.0
```

The workflow builds the app with that version number, zips it as `macos-nativeplay-1.1.0.zip` with a SHA-256 checksum, and creates a GitHub Release with install notes and the changes since the last tag.

## License

AGPL-3.0 (with the OpenSSL linking exception), the same as chiaki-ng, whose library this app links. See [LICENSE](LICENSE). The FSRCNNX network weights are by igv and licensed LGPL-3.0.
