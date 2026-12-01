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
| 2026-11-30 | Mac 1080p60 SDR/HDR 超分与画质增强：完整研究整合与实现建议 | `.omp/report/2026-11-30/mac-video-enhancement-complete-research.md` |
| 2026-11-30 | Stage 0 EnhancementProbe：SDR 实测 Catmull 0.53/1.15 ms，Spatial 0.93/2.13 ms；HDR Spatial 暂不可用 | `.omp/report/2026-11-30/enhancement-probe-stage0.md` |
| 2026-11-30 | Stage 0 CNN：FSRCNNX luma 6.1/7.6 ms、HDR -15%，未进 Renderer；HDR 100-nit 标尺修正 | `.omp/report/2026-11-30/enhancement-probe-cnn-first.md` |
| 2026-11-30 | Stage 0 修正：源 1080p HDR 峰值 312 nits；Fast/HQ preset 此前未切换；RCAS 0.47 ms | `.omp/report/2026-11-30/enhancement-probe-source-peak-rcas.md` |
| 2026-11-30 | EASU+RCAS 探针：1440p 0.88 ms / 4K 1.90 ms，HDR 306.3 vs 312 nits；动态未测，未接 Renderer | `.omp/report/2026-11-30/enhancement-probe-easu-rcas.md` |
| 2026-11-30 | EASU+RCAS 动态门禁 mean 1.19；接入 Renderer，默认 Crisp 4K，本地 60 fps GPU 2.1–2.7 ms | `.omp/report/2026-11-30/easu-rcas-renderer-integration.md` |
| 2026-11-30 | EASU+RCAS 发糊修复：4K 输出 4112×2313 做 1:1、RCAS strength 0.7、HDR 阈值 0.65 | `.omp/report/2026-11-30/easu-rcas-blur-fix.md` |
| 2026-11-30 | Motion-adaptive luma fit、3×3 双频段锐化、历史纹理、协议 auto-downgrade 关闭与采集清理 | `.omp/report/2026-11-30/temporal-luma-fit-and-capture-cleanup.md` |
| 2026-11-30 | CuNNy-4x16 Core ML ANE 探针：1080p→4K 中位 16.45 ms，GPU 14.70 ms，4 ms 门禁失败；保持 d25cda2 | `.omp/report/2026-11-30/ane-probe/report.md` |
| 2026-11-30 | VTLowLatencyFrameInterpolation Phase 0：1080p 支持，但 async 13.75 ms / Metal 13.82 ms，4 ms 门禁失败 | `.omp/report/2026-11-30/vt-fi-probe/report.md` |
| 2026-11-30 | 60→120 fps VT 插帧集成：实机 119–121 fps、GPU 1.77–2.37ms、FI 14.7–17.0ms；关闭后 60fps/P50 2ms | `.omp/report/2026-11-30/frame-generation/report.md` |
| 2026-12-01 | HDR 绿边修复完整代码报告：PQ 域单转换、色度局部钳位、Apple HDR10 metadata、x420 raw 诊断与全部 diff | `.omp/report/2026-12-01/hdr-green-edge-pq-domain-full-diff.md` |
| 2026-12-01 | HDR 只读证据：回退 pqNorm、fitfrag/10-bit/exactCopy 完整源码、SDR/HDR A/B 日志与本机环境 | `.omp/report/2026-12-01/hdr-readonly-evidence.md` |
| 2026-12-01 | HDR drawable 1× 回归修复：强制 Retina geometry、固定 HDR10 metadata 1000、R★ 区域采样与同几何 A/B | `.omp/report/2026-12-01/hdr-drawable-scale-fix-evidence.md` |
| 2026-12-01 | HDR 帧生成首次实机失败：完整实现总结与全部未提交 diff | `.omp/report/2026-12-01/hdr-frame-generation-failure-summary.md` |
| 2026-12-01 | HDR 帧生成色度平面修复：Plane 1 交错 CbCr 全行宽、scratch 容量、回归测试与完整 diff | `.omp/report/2026-12-01/hdr-frame-generation-chroma-plane-fix.md` |
| 2026-12-01 | HDR 帧生成静帧旁路修复：SAD 下限 0.002、10-bit 原生双拍、staticBypass 日志与完整 diff | `.omp/report/2026-12-01/hdr-frame-generation-static-bypass-fix.md` |
| 2026-12-01 | HDR 帧生成 SIMD 转换与旁路状态修复：去掉 128KB LUT/scratch、bypass 分支同步历史帧与完整 diff | `.omp/report/2026-12-01/hdr-frame-generation-simd-bypass-fix.md` |
| 2026-12-01 | HDR 帧生成感知代理 LUT：10-bit PQ ↔ 8-bit Gamma proxy 全链路、测试/打包结果与完整代码 diff | `.omp/report/2026-12-01/hdr-frame-generation-perceptual-proxy-full-diff.md` |
| 2026-12-01 | HDR 帧生成感知代理修正：有理 PQ 肩部、纸白对齐与 VT-only SIMD 微反差恢复，含完整源码 | `.omp/report/2026-12-01/hdr-frame-generation-rational-proxy-microcontrast.md` |
| 2026-12-01 | HDR 帧生成平滑代理：移除 8-bit 微反差、k=1.1 有理肩部、纸白零误差与完整源码 | `.omp/report/2026-12-01/hdr-frame-generation-k11-smooth-proxy.md` |
| 2026-12-01 | HDR 帧生成原生 10-bit 静态锁定与运动反量化：VT-only raw 恢复、三文件完整源码与 diff、测试/打包结果 | `.omp/report/2026-12-01/hdr-frame-generation-native-raw-fidelity-fix.md` |
| 2026-12-01 | HDR 帧生成白字脏斑收敛：4–20 平滑混合、色度保边去量化、合成帧锐度 30%、完整源码与 diff | `.omp/report/2026-12-01/hdr-frame-generation-cleanliness-convergence.md` |
