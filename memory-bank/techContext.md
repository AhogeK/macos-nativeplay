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
- `swift test --filter ShaderCompileTests`: compiles the Clear shader and asserts `clearfrag` is an
  entry point.
- `swift build --product EnhancementProbe`: builds the offline research executable.
- `Tools/check-ai-boundary.sh`: AI structure and branch boundary gate.

## Verification snapshot

Updated 2026-12-02. Any command or path above must be rechecked against the repository before being used as proof.

## Dependency update task

Use this section as the task prompt when updating dependencies. It is a snapshot plus a procedure,
not a release note.

### Policy

- Prefer the newest stable/LTS release that stays backward compatible with the current app.
- Never select beta, RC, nightly, canary, or `main` for chiaki-ng; use the latest stable `vX.Y.Z` tag.
- A major upgrade or a source/API migration needs explicit user approval before work starts.
- The host macOS and Xcode may be newer than the app minimum. Do not assume the build host equals
  the deployment target.
- `swift-tools-version` stays 5.9, the app target stays macOS 27.0, and the target list and linker
  flags stay unchanged in a dependency task. Changing any of these is a separate decision.
- No dynamic Homebrew runtime dependency. `otool -L` must not show `/opt/homebrew`.
- Static libraries must have a `minos` no newer than the app target; the current libraries use
  `minos 26.0`, which is compatible with a macOS 27.0 app.
- chiaki-ng keeps the local Takion patch; rebuild `libchiaki` after switching tags.
- A dependency task does not change release tags or the app version. `README.md` Releasing describes
  releases; `vendor/VERSIONS.md` records the current binary snapshot.

### Current snapshot

- chiaki-ng `v1.10.1` (`f30da0a`), nested curl 8.11.1 and nanopb 0.4.9.2.
- OpenSSL 3.5.9, libevent 2.1.13-stable, nghttp2 1.71.0, miniupnpc 2.3.5.
- There are no SwiftPM remote package dependencies.
- App minimum: macOS 27.0. CI runner: `xcode-27`.

### Procedure

1. Read `AGENTS.md`, this file, `vendor/VERSIONS.md`, `Package.swift`, `Tools/build-chiaki.sh`, and
   `Tools/make-app.sh`.
2. Run `brew update`, then `Tools/check-vendor.sh`. Confirm the latest stable chiaki-ng release tag
   and the current Homebrew versions of openssl@3, libevent, libnghttp2, and miniupnpc.
3. For chiaki-ng, fetch tags, check out the chosen stable tag, and rebuild with
   `Tools/build-chiaki.sh`.
4. For static libraries, rebuild from the matching source for macOS 26.0 (lower than the app
   minimum), replace the `.a` files, and update versions and SHA-256 in `vendor/VERSIONS.md`.
   Reject bottles whose objects have a newer `minos`.
5. Verify with `Tools/check-vendor.sh --strict`, `swift test`, and `Tools/make-app.sh`. Confirm:
   `otool -L build/PS5Stream.app/Contents/MacOS/PS5Stream` has no Homebrew path.
6. Review `git diff` and `git status`. A dependency diff must not change `swift-tools-version`, the
   deployment target, the target list, linker flags, or release tags. Do not update `README.md`
   version numbers as part of a dependency change.
7. Run `git diff --check` and `Tools/check-ai-boundary.sh`.
8. Commit the dependency change as `chore(deps): ...` (subject <= 72 characters). Commit memory-bank
   updates separately; do not mix AI context with dependency code. Do not push without current-turn
   authorization.

### Stop and ask

- A dependency requires changing the deployment target, Swift tools version, target list, linker
  flags, release model, or architecture.
- Only a Homebrew bottle is available and its objects were built for a newer macOS.
- A chiaki-ng upgrade changes protocol or public API behavior that the current tests do not cover.
- `swift test`, packaging, the no-Homebrew runtime check, or the vendor check fails after the update.
