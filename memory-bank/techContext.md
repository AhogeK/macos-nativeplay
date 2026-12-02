# Tech Context

## Stack

- Swift + Metal on macOS.
- SwiftPM package with app and probe targets.
- Shell scripts under `Tools/` build and package the app.
- CI is tag-driven for milestone releases and manual dispatch.

## Development-only paths

- `AGENTS.md`, `memory-bank/**`, `.omp/**`.
- `Tools/relight/**`, `Tools/gen-fsrcnnx.py`, `Tools/hdr-idle-watchdog.sh`, `Tools/check-ai-boundary.sh`.

## Public paths

- `README.md`, `Sources/**`, `Tests/**`, `Package.swift`, `.github/**`, `assets/**`, `patches/**`, `vendor/**`, root
  build scripts.
- `Sources/EnhancementProbe` is public but is an offline research executable, not AI context.

## Commands

- `swift test`: focused Swift test suite.
- `Tools/make-app.sh`: build and package the app.
- `Tools/check-ai-boundary.sh`: AI structure and branch boundary gate.

## Verification snapshot

Updated 2026-12-02. Any command or path above must be rechecked against the repository before being used as proof.
