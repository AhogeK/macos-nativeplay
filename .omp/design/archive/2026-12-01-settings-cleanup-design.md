# Settings cleanup with fixed Clear upscaler and Native resolution — design

Date: 2026-12-01 · Status: proposed · Chosen approach: C

## Intent

The settings panel currently mixes an obsolete upscaling-mode selector, a target-resolution selector, and upscaling-specific sharpness controls. The user wants the product surface cleaned before further rendering work: all product settings restored to defaults, one fixed upscaler, a resolution selector that includes a true Native option, and a visible reset action.

## Goals

- Restore product settings to known defaults.
- Keep one fixed upscaling algorithm: Clear, the existing EWA Lanczos path with light luma RCAS.
- Replace `Upscale` and `Target` with one `Resolution` selector: `Native`, `1440p`, `4K`.
- Make `Native` mean no app-side spatial upscaling: render at 1920x1080 and let the compositor aspect-fit the layer.
- Hide all upscaling-specific controls when `Native` is selected.
- Add a `Reset to defaults` button to the panel.
- Remove dead mode code and obsolete persisted keys, rather than merely hiding controls.

## Non-goals

- No HDR, chroma, frame-generation, or color-accuracy repair in this change.
- No new scaler, ML model, or MetalFX backend.
- No change to receive/decode, FEC, keyframe recovery, or pacing.
- No redesign beyond the settings panel and the renderer settings model.

## Anti-goals

- Keeping `Crisp`, `Off (Catmull)`, `PS5STREAM_CLEAR_BACKEND`, or hidden mode switches compiled but unreachable.
- Treating the old `.off` Catmull-Rom output as Native.
- Hiding the sharpness slider while leaving the old mode model intact.
- Resetting connection preferences along with picture/product settings.

## Approaches considered

1. **UI-only prune** — add the Resolution popup and hide sharpness on Native, but keep the existing renderer paths. Small diff, but leaves dead code and does not match "别的不用留着". Rejected.
2. **Full prune** — replace mode/target with a resolution model, implement true Native, delete other user-selectable scalers, migrate old keys. Larger diff, but the code matches the product. Accepted as the base.
3. **Full prune plus reset button** — approach 2 plus a visible `Reset to defaults` action. Chosen by the user.

## Decisions

### Settings model

- Introduce a shared pure `OutputResolution` type with cases:
  - `.native`: `1920x1080`
  - `.p1440`: `2560x1440`
  - `.p2160`: `3840x2160`
- Replace `UpscalingMode` and `TargetResolution` with `OutputResolution`.
- Replace persisted keys `upscalingMode`, `targetResolution`, and `rcasSharpness` with `outputResolution` and `upscaleSharpness`.
- Keep `cleanup`, `lowLatency`, `frameGeneration`, `hudEnabled`, `hudOpacity`, `audioVolume`, and `vibration`.
- Preserve `host` and `quitAction`; they are connection/startup choices, not product settings.
- Defaults:
  - `cleanup = true`
  - `lowLatency = false`
  - `frameGeneration = false`
  - `outputResolution = .p2160`
  - `upscaleSharpness = 0.50`
  - `hudEnabled = true`
  - `hudOpacity = 0.35`
  - `audioVolume = 1.0`
  - `vibration = 0.2`

### Migration

On first launch with the new model:

- No `outputResolution`: derive from old state.
  - old `upscalingMode == "off"` → `.native`
  - old `upscalingMode == "crisp"` → `.p2160`
  - old `upscalingMode == "clear"` plus old `targetResolution == "p1440"` → `.p1440`
  - otherwise → `.p2160`
- No `upscaleSharpness`: use old `rcasSharpness` if finite and in `0...1`, otherwise `0.50`.
- Delete the three obsolete keys after migration.
- Invalid new values fall back to defaults.

### Rendering

- For `.native`:
  - output texture and drawable are `1920x1080`;
  - `CAMetalLayer.contentsGravity = .resizeAspect`;
  - no spatial upscaling pass and no final fit resample;
  - the final pass is an exact copy into the drawable;
  - `upscaleSharpness` is not applied.
- For `.p1440` and `.p2160`:
  - output texture is `2560x1440` or `3840x2160`;
  - drawable remains view bounds times backing scale;
  - `CAMetalLayer.contentsGravity = .resize`;
  - fixed Clear path only: Clear color conversion + EWA Lanczos;
  - `upscaleSharpness` controls the existing light luma RCAS at the final fit.
- Delete user-selectable Crisp/EASU+RCAS and Catmull-Rom off paths.
- Remove `PS5STREAM_CLEAR_BACKEND` and the MetalFX/spatial alternate backend if no remaining caller needs them.
- Remove now-unused shader functions, pipelines, and textures after the fixed path is wired. Keep any helper still used by the fixed Clear or exact-copy paths.

### Settings panel

Rows become:

```text
Stream        <stream readout>
Clean-up      [checkbox]
Latency       [checkbox + note]
Frame Gen     [checkbox + note]
Resolution    [Native / 1440p / 4K]
Sharpness     [slider + note]   // hidden when Resolution == Native
Monitor       [checkbox + opacity slider + note]
Audio         [volume slider + note + microphone checkbox]
Controller    [vibration slider + note]
Reset         [Reset to defaults]
```

- The `Upscale` and `Target` rows are removed.
- `Sharpness` row is hidden and ignored when Native is selected.
- `Reset to defaults` removes product-setting keys, applies defaults through the same setters/closures used by the controls, and refreshes the panel.
- Reset does not close the panel, quit the app, clear `host`, or clear `quitAction`.

### Tests

- Pure tests cover `OutputResolution` size/label mapping, migration from old keys, invalid new values, and defaults.
- Keep `ShaderCompileTests` compiling the reduced shader source.
- Remove or update any test that references deleted modes. Do not add tests that only assert source text or wiring echoes.
- Manual acceptance uses the real settings panel: show Native, confirm Sharpness disappears, switch back to 4K, confirm it returns, then press Reset and confirm all values return to defaults.

## Constraints

- Single focused change; do not mix in the pending HDR/chroma investigation.
- No new dependency.
- The app must rebuild and relaunch after the change.
- No git commit without explicit user authorization.

## Acceptance

- The panel contains the rows listed above and no `Upscale` or `Target` selector.
- Native selection produces a `1920x1080` drawable, `contentsGravity = .resizeAspect`, and no spatial upscaling pass or sharpness effect.
- 1440p and 4K use one fixed Clear path only.
- Reset restores all documented product defaults and leaves `host`/`quitAction` untouched.
- Old mode keys and deleted mode code have no remaining source references outside docs/history.
- Full test suite passes and `Tools/make-app.sh` builds successfully.

## Left to the builder

- Exact file-by-file edit order.
- Whether the pure settings model belongs in `Sources/FramePlanning` or a small existing shared module; choose the smallest option that keeps the mapping and migration testable.
- Which now-dead shader symbols can be deleted without touching live Clear/exact-copy paths.
