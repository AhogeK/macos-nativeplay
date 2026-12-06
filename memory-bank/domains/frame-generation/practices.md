# Frame Generation · Practices

## Change protocol

1. Write the behavior contract in `.omp/plans/`.
2. Read plan, source, interpolator, and renderer together.
3. Add or update focused tests before implementation when behavior changes.
4. Implement, run focused tests, then build the app.
5. Update this domain and `activeContext.md`.

## Verification

- Unit: scene-cut threshold, pair enqueue, stale generation, proxy conversion.
- App: HDR, SDR, 60 Hz, static text, motion.
- Device: user-visible latency and artifacts with the exact build recorded.

## Step 2A queue invariant

- Frame generation caps `pending` at two atomic entries. A normal pair is one entry; a real-only
  bypass that fills two display beats is also one entry, with one trace per beat.
- Once a pair's first beat is taken, the entry is protected and its second beat must play. Eviction
  only considers unstarted entries.
- Eviction releases all held pixel buffers and marks every owned trace discarded. Tokenized
  fi-pair samples are removed so presented-frame latency percentiles stay clean.
- Low latency and VSync 60 keep the original three-frame queue contract.

## Evidence rule

A newer report does not automatically supersede a user observation. Treat user-reported artifacts and latency as ground
truth for the tested build.

## Rejected busy-VT / 720p experiment

- The Unit 1 busy-VT fallback and SDR 720p interpolation path were rejected after a real run:
  the 720p build still reported `in 90` and introduced green flicker.
- Reverting to HEAD `25d058c` restored the 1080p path; the log then reported
  `in 120 fps, shown 120 fps` with `no_pend 0`, and the user confirmed the restoration.
- Do not reintroduce a reduced-resolution VT path or a real-frame cooldown without a new
  measured contract and a real-display artifact check.
- Rejected patch: `.omp/report/ai-workflow/rollback/720p-unit1.patch`.
