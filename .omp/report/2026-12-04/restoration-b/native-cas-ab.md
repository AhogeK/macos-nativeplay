# Native Classic + Clamped CAS PS5 A/B note

## Status

Observed on 2026-12-04; log parsed from `~/Library/Logs/PS5Stream.log`.

## User observation

User said (m06646): “日志只能自己看，另外肉眼观感我感觉没有什么特别大的变化”.
The `open -n` launch still produces a file log: `Sources/PS5Stream/main.swift:541-549` redirects
detached stdout to this file. Earlier claim “log not shared” was incorrect.

## Interpretation

- Subjective result is consistent with offline Task 2A: CAS improved PSNR only from 29.6976 to
  29.9663 dB and top-1% gradient from 0.5561 to 0.6081.
- Parsed A/B window 08:10:38–08:13:41: Classic `n=54`, GPU median `0.990 ms`, p95 `1.120 ms`,
  low-FPS rows `8/54`; Classic+CAS `n=86`, GPU median `1.205 ms`, p95 `1.310 ms`, low-FPS rows
  `16/86`. No network/decode/log drops in either mode; no throttle lock.
- CAS GPU delta is about `+0.22 ms` median, under the `<1.5 ms` offline gate, but A/B windows
  were sequential rather than identical content; low-FPS differences are not a controlled penalty.
- Visual acceptance remains negative/weak; do not claim a material improvement.

## Open decision

1. Stop CAS runtime and discard the uncommitted code if the subtle effect is not worth keeping.
2. Keep CAS as an optional low-risk A/B feature given no drops and bounded GPU cost.
3. Continue the neural path with the corrected delta adapter and mixed-QP validation if the goal
   is a material visible improvement beyond Off and Classic+CAS.
