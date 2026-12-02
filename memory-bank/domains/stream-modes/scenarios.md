# Stream Modes · Scenarios

## Add or rename a mode

Update enum, settings, renderer gating, frame planning, README, and tests together. Write a plan first.

## Settings UI change

Check that every row is still reachable and that the selected mode is reflected in renderer behavior.

## Renderer gating change

Verify the low-latency guard and generation-active state together. A mode that is selected but not honored is a defect.

## User reports low FPS but high latency

First identify the active mode. Frame generation can raise displayed frame rate while increasing input-to-photon
latency.

## Frame generation on 60 Hz

Do not assume doubling is free. Check VT pairing, queue behavior, and whether the real source cadence supports the
promise.

## User asks for both low latency and interpolation

Explain the conflict: interpolation waits for a future frame. Offer separate modes, not a combined claim.
