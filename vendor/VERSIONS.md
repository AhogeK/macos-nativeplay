# Vendored dependencies

Last verified: 2026-12-02

`Package.swift:45-48` links the static libraries below. `Tools/check-vendor.sh` reports drift
against the local build sources; it never changes files. `Tools/make-app.sh` runs that check
best-effort unless `VENDOR_CHECK=0`.

The static-library comparison uses the local Homebrew formula metadata. Run `brew update` before
packaging when you want the check to see newly published formula versions.

## Runtime static libraries

| Library | Version | Source | SHA-256 | License |
|---|---|---|---|---|
| OpenSSL `libssl.a` | 3.5.9 | [openssl-3.5.9](https://github.com/openssl/openssl/releases/tag/openssl-3.5.9) | `cb7be1d06d957294012bd825fe3fdade11b548087102c13b4bca861ad98461f1` | `vendor/openssl/LICENSE.txt` |
| OpenSSL `libcrypto.a` | 3.5.9 | [openssl-3.5.9](https://github.com/openssl/openssl/releases/tag/openssl-3.5.9) | `62fc952cb52bfd216f8fde552f2e264c8bfc3ce812236a26773de7ad6bd285fe` | `vendor/openssl/LICENSE.txt` |
| libevent `libevent.a` | 2.1.13-stable | [release-2.1.13-stable](https://github.com/libevent/libevent/releases/tag/release-2.1.13-stable) | `64d2528ddf2f30dfebb5553c5988e5f5f20c7ce1f996d7e851937c7ff121cdca` | `vendor/libevent/LICENSE` |
| libevent `libevent_pthreads.a` | 2.1.13-stable | [release-2.1.13-stable](https://github.com/libevent/libevent/releases/tag/release-2.1.13-stable) | `f47ec430ad9274eb3d1a1d49c2b33d07c75ced28c70dd36495d5dd78b9176944` | `vendor/libevent/LICENSE` |
| nghttp2 `libnghttp2.a` | 1.71.0 | [v1.71.0](https://github.com/nghttp2/nghttp2/releases/tag/v1.71.0) | `8882e586288b8398d5fc8216855416e7e5ec12688607742738f0e84b619d607f` | `vendor/libnghttp2/COPYING` |
| miniupnpc `libminiupnpc.a` | 2.3.5 | [miniupnp](https://github.com/miniupnp/miniupnp) | `013b002cdee64a6247f10369d3c4b94c9d7e3d6a34369a9f132742052bbc8ef3` | `vendor/miniupnpc/LICENSE` |

Build constraint: the static libraries target macOS 26.0. The app deployment target is 27.0; a
library `minos` lower than the app minimum is compatible. The libraries were rebuilt from the
matching Homebrew sources with `MACOSX_DEPLOYMENT_TARGET=26.0`; libevent also uses
`ac_cv_func_pipe2=no` because the macOS 26 SDK does not expose `pipe2`. Do not replace them with
Homebrew bottles without checking the minimum macOS version: a bottle built on a newer host raises
the library's `minos`.

## chiaki-ng submodule

| Item | Value |
|---|---|
| Submodule commit | `f30da0aaeb96fc0026cc03683153f682352e7d7c` |
| Release tag | `v1.10.1` |
| Nested curl | `8.11.1` |
| Nested nanopb | `0.4.9.2` |

The full chiaki-ng checkout is kept for build simplicity. `Tools/build-chiaki.sh:27-30` disables
GUI, CLI, tests, SetSu, Steam Deck native, Speex, rUDP, FFmpeg decoder, Pi decoder, and Steam
shortcuts. Only `lib/`, `third-party/curl`, `third-party/gf-complete`, `third-party/jerasure`, and
`third-party/nanopb` participate in `libchiaki`; Android, Switch, GUI, tests, and Steam tools do not.

## Update procedure

This is deliberately manual. The checker only reports; it does not pull, rebuild, or commit.

1. Run `Tools/check-vendor.sh` or let `Tools/make-app.sh` run it.
2. For chiaki-ng: fetch tags, check out the intended stable release, then rebuild:
   `git -C vendor/chiaki-ng fetch --tags origin`
   `git -C vendor/chiaki-ng checkout vX.Y.Z`
   `Tools/build-chiaki.sh`
3. For a static library: rebuild the matching source for macOS 26.0, replace the `.a` files, and
   update the version and SHA-256 in this file.
4. Run `swift test`, `Tools/make-app.sh`, and `otool -L build/PS5Stream.app/Contents/MacOS/PS5Stream`;
   reject any Homebrew runtime dependency.
5. Commit chiaki-ng and static-library updates separately. Do not auto-merge dependency files
   without a build and smoke test.
