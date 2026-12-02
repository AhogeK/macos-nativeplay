# Renderer Latency · Scenarios

## Measure latency

Define the event pair, capture method, display refresh, active mode, and build. Keep samples from one collection.

## High FPS but slow response

Check for frame generation, queue depth, VT pairing, and whether the display is presenting older real frames.

## Queue-limit change

State which frames occupy the queue: real, generated, or both. Verify with current source and measurement.

## 30→60 interpolation

Drop duplicate real frames before queueing if that is the current design. Do not assume queue depth equals saved
milliseconds.

## Low-latency request

Disable frame generation first. Then evaluate display sync, presentation gate, pacer, and queue state.

## External comparison

Do not transfer GPU-bound game results directly to a decoded network video stream without evidence.
