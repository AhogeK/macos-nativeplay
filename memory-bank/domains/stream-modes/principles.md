# Stream Modes · Principles

1. The three modes are product contracts, not internal flags.
2. VSync is the default mode: no frame generation and no low-latency presentation claim.
3. Low Latency suppresses frame generation because interpolation requires a future frame.
4. Frame Generation accepts VT pairing and queue latency; it is not a minimum-latency path.
5. A settings label, renderer gate, frame plan, and HUD/status text must describe the same mode.
6. Do not claim “low latency + frame generation” as one satisfied promise.
7. Do not add a mode without updating user-facing docs and settings in the same change.
8. Verify behavior against the current source, not an archived roadmap.
