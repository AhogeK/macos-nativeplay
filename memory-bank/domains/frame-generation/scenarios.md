# Frame Generation · Scenarios

## HDR motion tearing

Check whether raw frames are being blended instead of a valid proxy or motion-compensated path. Re-read the current
`FrameGenerationSource.swift` before deciding.

## Static font flicker

Check whether near-static frames alternate between 8-bit PQ proxy output and native 10-bit output. The fix class is
static bypass with hysteresis.

## SDR latency still high after threshold change

Threshold changes are not a proven latency fix. Inspect VT pairing, real/generated queue occupancy, and low-latency
gating.

## 60 Hz display

Verify that duplicate real frames are not enqueued as pseudo-motion and that the mode still matches its user-facing
promise.

## Lock/read cleanup

Check adaptation ownership, generation counters, and whether stale buffers can overwrite fresh adapted sources.

## Phase planning

Do not let Phase 2 GPU work silently become a VideoToolbox wrapper. Keep the phase boundary explicit.
