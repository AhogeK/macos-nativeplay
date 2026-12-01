# HDR Frame Generation Design — 2026-12-01

Status: approved by user in-session.

## Intent

Add 60→120 fps frame generation to HDR10 streams without changing the SDR Clear shader, the SDR dark-floor tests, or the existing frame-generation scheduler.

## Constraints

- `VTLowLatencyFrameInterpolationConfiguration` on this Mac accepts only 1920×1080 8-bit `420v`; HDR decode produces 10-bit `x420`.
- The user requires rounded (not truncating) 10→8 mapping, vectorized conversion through Metal or vImage, explicit validation of PQ/Rec.2020 attachments on the VT output buffer, and correct 8-bit/10-bit limited-range normalization in the renderer.
- No commit until visual real-device verification.

## Approach

Reuse the existing VideoToolbox low-latency interpolator. Before submission, convert each 10-bit `x420` source frame to 8-bit `420v` using a rounded, limited-range LUT executed by vImage. Copy HDR color attachments (matrix, transfer, primaries, chroma siting, mastering and content-light metadata) onto the proxy source and the VT destination buffer. The generated frame is an 8-bit PQ proxy; the real frame keeps its original 10-bit buffer. `Renderer.describe()` already selects 8-bit or 10-bit range constants from the pixel format and chooses the PQ shader path from the transfer attachment, so no shader change is needed.

Alternatives rejected: a new Metal HDR temporal interpolator would touch more of the render pipeline and has no measured benefit over the existing VT path; truncating 10→8 was rejected because it biases dark gradients.

## Files

- `Sources/FramePlanning/FrameGenerationSource.swift`: format support and table LUT.
- `Sources/PS5Stream/FrameInterpolator.swift`: accept `x420`, vImage downshift, attachment validation.
- `Sources/PS5Stream/Renderer.swift`: HUD shows frame generation in HDR.
- `Sources/PS5Stream/SettingsPanel.swift`: note reflects SDR/HDR support.
- `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`: policy and rounding tests.

## Verification

- `swift test --filter FrameGenerationSourceTests` RED→GREEN for rounding/HUD policy.
- Full `swift test`; `Tools/make-app.sh`.
- Real PS5 HDR session: 60→120 fps, no brightness flicker, no banding on slow camera motions, dark gradients stable, FI timing logged.
