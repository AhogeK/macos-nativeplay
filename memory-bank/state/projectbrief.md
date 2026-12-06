# Project Brief

## Purpose

PS5Stream is a macOS native PS5 Remote Play client. It focuses on low-latency streaming, native-quality upscaling, HDR10
handling, and optional frame generation.

## Non-negotiable constraints

- `master` is human-facing and clean of AI-only artifacts.
- `develop` is the only branch where AI context is written.
- Frame generation is not equivalent to low latency; the modes must stay conceptually honest.
- Current behavior is decided by current code and measurement, not by old reports.
- AI memory is a locator and reasoning aid, not a product specification.

## Current scope

- Stream modes: VSync 60, Low Latency, Frame Generation.
- Renderer: Metal, P010 HDR path, SDR clean-up/restoration, optional super-resolution.
- Frame planning: real-frame windows, interpolation pairs, presentation queues.
- Tooling: Swift Package build, shell app packaging, tag-driven release workflow.

## Out of scope

- No autopsy of every historical report.
- No source-level product change in this AI engineering round.
- No global skill catalog or machine-local tool inventory in the repository.
