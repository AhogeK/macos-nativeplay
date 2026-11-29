# 2026-11-30 05:00 重启事件：旧安装包、Recorder 与内存爆炸

Date: 2026-11-30 · Status: forensic note, not a root-cause proof
Trigger: user reported the Mac appeared to reboot after a memory blow-up of “200+ GB”; user was physically present and forced the machine off.

## 1. What the machine shows

- Current boot: `kern.boottime = Mon Nov 30 04:58:41 2026`.
- `ResetCounter-2026-11-30-045914.diag`:
  - `Boot failure count: 1`
  - `Boot faults: btn_rst,finger_reset force_off`
  - This is consistent with a forced power-off/reset, not a captured kernel panic.
- No `PS5Stream` process is running now (`pgrep` empty).
- Current build at `build/PS5Stream.app` is `0.0.0 (40)`, built Nov 30 04:39:36; it contains neither `Recorder` nor `NeuralUpscaler`.
- The installed app at `/Applications/PS5Stream.app` is **old**: `1.2.0 (19)`, built Nov 23 00:20:52; its binary contains `NeuralUpscaler`, `FSRCNNXConv`, and `Recorder`.

## 2. The only app-related memory sample before the reboot

`/Library/Logs/DiagnosticReports/PS5Stream_2026-11-30-044952_Jonahs-MacBook-Pro.cpu_resource.diag`

- Process: `/Applications/PS5Stream.app/Contents/MacOS/PS5Stream`
- Version: `1.2.0 (19)`
- PID: 12125
- Sample window: 04:47:08–04:49:51 (164 s)
- CPU: 90 s CPU over 164 s, 55% average; trigger was the 50%/180 s CPU limit.
- Footprint: `818.25 MB -> 921.89 MB (+103.64 MB)`.
- Heaviest stack:
  - `NeuralUpscaler.encode(_:luma:)`
  - `Recorder.begin(width:height:)`
  - `Recorder.capture(_:frame:hdr:)`
  - `CVMetalTextureCacheCreateTextureFromImage` / `CVMetalTextureCache::flushTextures`
  - `closure #1 in Recorder.capture(_:frame:hdr:)`

This proves the **old installed app** was running the neural path and the recorder path before the reboot. It does **not** by itself prove a 200 GB allocation; the 164 s sample only recorded +104 MB.

## 3. Why the old Recorder is the leading suspect

The old `Recorder.swift` (deleted in `f1413e5`, recoverable from `114b031`) records at the drawable size:

- Drawable at sample time: `4112×2580`.
- Format: `kCVPixelFormatType_32BGRA`.
- One frame: `4112 × 2580 × 4 = 42,435,840 bytes ≈ 40.5 MiB`.
- At 60 fps, the raw allocation rate is `≈ 2.43 GiB/s`.
- 200 GB would be reached in roughly **82 seconds** if buffers were retained instead of recycled.

`Recorder.capture` creates a pooled `CVPixelBuffer`, wraps it in a `CVMetalTexture`, encodes a GPU copy, and captures the `CVPixelBuffer`/`CVMetalTexture` in the command-buffer completion closure. If the writer’s `isReadyForMoreMediaData` is false, or GPU/command-buffer completion is delayed, the pool/backlog can grow much faster than a normal recording. The old code has no frame-count cap, no pool-size cap, and no memory-pressure abort. That is a plausible unbounded path; it is **not yet measured at 200 GB**.

The old app’s recorder is toggled by the `R` key (`toggleRecording` in the old renderer). The sample stack shows `Recorder.begin`/`capture`, so recording was active in that window. Whether it was still active at 04:58, or a later pool/writer stall caused the blow-up, cannot be recovered from the current logs.

## 4. What is ruled out

- **The current repo build is not the old app.** `build/PS5Stream.app` (0.0.0, 40) has no `Recorder`/`NeuralUpscaler` symbols.
- **The post-reboot run was not the old app.** `~/Library/Logs/PS5Stream.log` at 04:59:33–04:59:59 is the current build, SDR `Catmull-Rom`, 1920×1080→4112×2580, no recorder; it ended with `stream: ended (Stopped)`.
- **The research probes were not persistent.** They ran around 04:45–04:48, allocated and exited; `pgrep` finds no probe processes. The 4× VideoToolbox probe did allocate 8K output buffers, but it was a short-lived process, not a live 200 GB service.
- **No kernel panic report was found** for this event; `ResetCounter` indicates `btn_rst,finger_reset force_off`.

## 5. What is still missing

- No 200 GB sample: the old app’s `footprint` sample only reaches 922 MB. The unified log after reboot does not retain a per-process 200 GB record in what we can read.
- No old app log: `~/Library/Logs/PS5Stream.log` was overwritten by the current build at 04:59; the old app’s run log is gone. No `PS5Stream*.log` backup exists.
- No recording file: `~/Movies` has no `PS5Stream*.mp4`; the recorder either never started writing, failed, or its file was removed/never finalized.
- The exact event that pushed memory from ~1 GB to 200 GB is not captured. The old `Recorder` path is the only app-local unbounded allocation vector we can identify statically.

## 6. Immediate containment

1. **Do not launch `/Applications/PS5Stream.app` again.** It is the old 1.2.0 build with `Recorder` + `NeuralUpscaler`.
2. Use only `build/PS5Stream.app` for current tests; it has no recorder/neural path. It still has Stage 0 stall-trace dumps, which are small but should be gated/limited.
3. Do not run the old app under a debugger to reproduce the 200 GB event on this machine. If it must be investigated, do it in a disposable VM or with a hard `RLIMIT_AS`/`ulimit -v` cap and a watchdog.
4. Keep the old bundle quarantined (not deleted without user confirmation) so it cannot be launched accidentally. The user’s approval is required before moving/removing `/Applications/PS5Stream.app`.

## 7. Next forensic steps (safe order)

1. Diff old `Recorder.swift` against the current tree and add hard bounds: max in-flight frames (2–3), max pixel-buffer pool size, `isReadyForMoreMediaData` gate before allocating, and a memory-pressure abort.
2. Add a current-build memory guard: sample `task_vm_info.phys_footprint` every second; if > 2 GB, stop recorder/neural path and log a compact stack of owners. Do not rely on Activity Monitor.
3. If the old build must be reproduced, run it with `ulimit -v 4000000` (4 GB) and `footprint -p <pid>` sampling; any 200 GB event becomes a controlled failure instead of a system reset.
4. Inspect old `NeuralUpscaler.prepare` for resolution-change reallocation and old `Recorder` for pool retention; both are candidates, but `Recorder` has the larger per-frame allocation.
5. Only after the guard exists, re-run a short current-build session (SDR, no recorder) and confirm footprint stays bounded.

## 8. Open questions

- Was recording toggled on at 04:47, and did it remain on until 04:58?
- Did `AVAssetWriterInput.isReadyForMoreMediaData` ever go false? The old code drops frames but does not cap the pool.
- Did a `CVMetalTextureCache` flush/retain path keep 4K `CVPixelBuffer`s alive after GPU completion?
- Was the 200 GB figure Activity Monitor “Memory” for PS5Stream, kernel compressed memory, or system-wide? The old sample only shows 0.92 GB footprint.
