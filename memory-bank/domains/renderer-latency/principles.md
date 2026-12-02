# Renderer Latency · Principles

1. Latency means input event to screen photon, not FPS or GPU completion time.
2. Frame interpolation needs a future frame and therefore adds latency.
3. Frame extrapolation may reduce latency but predicts content; no public Apple equivalent of late-latch warp is
  assumed.
4. Every extra presentation queue slot adds roughly one frame interval at the active refresh rate.
5. VT interpolation pairs frames; queue changes must be considered with pairing, not alone.
6. Low-latency presentation and frame generation are separate mechanisms with conflicting goals.
7. Super-resolution reduces GPU cost only when GPU-bound; it does not reduce network time.
8. A latency claim without a measurement path is a hypothesis.
9. User-reported latency change is ground truth for the tested build.
