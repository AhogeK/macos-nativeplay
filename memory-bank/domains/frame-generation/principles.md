# Frame Generation · Principles

1. Interpolation emits a midpoint after the current real frame arrives; it cannot reduce input-to-photon latency.
2. Real-frame pairs must be handled through a single pair-enqueue path.
3. An odd pending half must not survive into a later generation generation.
4. Do not blend raw decoded frames as if they were motion-compensated; it produces tearing.
5. Near-static HDR frames should bypass VT alternation and emit native frames with hysteresis.
6. The proxy path may use inverse-transfer luma and same-component chroma only where the pipeline explicitly requires
  it.
7. Do not expose motion vectors as if VT provided them.
8. Adapter work must not hold the frame lock while doing per-pixel conversion.
9. Phase scope is a product promise: Phase 1 is queue/latency work, Phase 2 is GPU compute, Phase 3 must not reuse
  VideoToolbox.
10. Validate HDR, SDR, 60 Hz, and static text separately.
