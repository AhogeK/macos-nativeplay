# Report index

| Date | Topic | File |
|---|---|---|
| 2026-11-28 | PS5Stream 30→60 frame-generation intermittent drops | `.omp/report/2026-11-28/30fps-frame-generation-stutter-problem-report.md` |
| 2026-11-29 | Stage 0 first real-session validation: 09:35 single stutter | `.omp/report/2026-11-29/stage0-first-real-validation-problem-report.md` |
| 2026-11-29 | Stage 0 expert review: FEC burst and UDP receive buffer | `.omp/report/2026-11-29/stage0-expert-review-and-network-buffer-round2.md` |
| 2026-11-29 | Stage 0 4 MB UDP buffer validation: 09:55 FEC interrupt | `.omp/report/2026-11-29/stage0-buffer-validation-round3.md` |
| 2026-11-29 | Stage 0 4 MB buffer was not in the tested binary; gpu→pres review | `.omp/report/2026-11-29/stage0-runtime-buffer-build-gap-round4.md` |
| 2026-11-29 | Stage 0 4 MB follow-up: no FEC, one local 50 ms present gap | `.omp/report/2026-11-29/stage0-local-present-gap-round5.md` |
| 2026-11-29 | Stage 0 round 6: XDR reproduces 21 ms; commit is not the bottleneck | `.omp/report/2026-11-29/stage0-present-phase-round6.md` |
| 2026-11-29 | Expert sync: XDR 21 ms — marginal compositor miss vs fixed frame | `.omp/report/2026-11-29/stage0-present-phase-expert-sync.md` |
| 2026-11-29 | Stage 0 round 7: clear pass, true fullscreen, pixel formats (superseded by round 8 on 21 ms cause) | `.omp/report/2026-11-29/stage0-present-phase-round7.md` |
| 2026-11-29 | Round 8: Metal HUD Direct; 21 ms is vsync schedule; sync-off removes it | `.omp/report/2026-11-29/stage0-present-phase-round8.md` |
| 2026-11-29 | Stage 2: readyTexture pre-render + low-latency mode (local clip) | `.omp/report/2026-11-29/stage2-readytexture-low-latency.md` |
| 2026-11-30 | Stage 2 live: low-latency freeze fixed; VSync queue-depth hypothesis later disproved | `.omp/report/2026-11-30/stage2-live-freeze-fix-and-vsync-queue.md` |
| 2026-11-30 | Expert feedback: Stage 0 split and framebufferOnly-safe present | `.omp/report/2026-11-30/stage2-expert-feedback-timing-split-and-framebuffer.md` |
| 2026-11-30 | Freeze recurrence, ghost latency, watchdog and HUD correction | `.omp/report/2026-11-30/stage2-freeze-recurrence-and-timing-instrumentation.md` |
| 2026-11-30 | Freeze forensics: slot state, pacer state and append-only watchdog log | `.omp/report/2026-11-30/freeze-forensics-slot-state-and-watchdog-log.md` |
| 2026-11-30 | Low-latency freeze: VideoToolbox -12909 storm and session recovery | `.omp/report/2026-11-30/decoder-frame-error-12909-freeze.md` |
| 2026-11-30 | Stage 2 baseline: full uncommitted code diff for expert review | `.omp/report/2026-11-30/stage2-baseline-diff-for-expert-review.md` |
| 2026-11-30 | HDR10 Stage 0: handshake field audit and decoder probe | `.omp/report/2026-11-30/hdr10-stage0-handshake-probe.md` |
| 2026-11-30 | HDR10 Stage 1 live: x420 + PQ/Rec.2020 + EDR validated; calibration questions remain | `.omp/report/2026-11-30/hdr10-stage1-live-validation.md` |
| 2026-11-30 | HDR10 Stage 1 SDR regression: BT.709/SDR after HDR→SDR switch | `.omp/report/2026-11-30/hdr10-stage1-sdr-regression.md` |
| 2026-11-30 | Stage 1 HDR 封板前 git diff 报告；MetalFX 未接入 | `.omp/report/2026-11-30/stage1-hdr-final-diff.md` |
| 2026-11-30 | Mac 端画质增强技术地基：API 能力、运行时实测与 Stage 0 路线 | `.omp/report/2026-11-30/mac-video-enhancement-research.md` |
| 2026-11-30 | 05:00 重启事件取证：旧安装包 Recorder/NeuralUpscaler 与内存风险 | `.omp/report/2026-11-30/reboot-old-app-recorder-memory.md` |
| 2026-11-30 | HDR idle 200GB+swap 事故：代码审计、硬上限、MemoryGuard 与专家问题 | `.omp/report/2026-11-30/hdr-idle-memory-leak-audit-expert-sync.md` |
| 2026-11-30 | HDR idle 内存事故 Round 2：专家意见落地、完整 diff 与验证 | `.omp/report/2026-11-30/hdr-idle-memory-leak-expert-fixes-round2.md` |
| 2026-11-30 | HDR idle 内存事故 Round 3：预留式限流、硬退出、遮挡防抖与 watchdog | `.omp/report/2026-11-30/hdr-idle-memory-leak-expert-fixes-round3.md` |
| 2026-11-30 | HDR idle 压测前收尾 Round 4：遥测恢复、遮挡复查、compressor watchdog | `.omp/report/2026-11-30/hdr-idle-memory-leak-expert-fixes-round4.md` |
| 2026-11-30 | HDR 内存事故最终 Review：30 分钟后台 HDR、完整代码与提交前问题 | `.omp/report/2026-11-30/hdr-idle-memory-final-review-expert.md` |
| 2026-11-30 | HDR 内存修复：专家 Review 结论与两处收尾落地 | `.omp/report/2026-11-30/hdr-idle-memory-expert-review-applied.md` |
