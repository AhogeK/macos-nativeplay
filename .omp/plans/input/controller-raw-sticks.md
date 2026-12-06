# Raw DualSense Stick Center Plan

Date: 2026-12-02 · Status: implemented, pending controller verification · Branch: `develop`

## Objective

Match chiaki-ng and direct PS5 behavior when the controller deadzone is set to 0: pass the
physical stick center (including its small drift) instead of macOS GameController's deadzoned
axis values.

## Evidence

- Apple's public GameController contract says axis values are deadzoned and saturated before
  they are returned, and a value of 0 means the axis is inside the deadzone:
  `GameController.framework/Headers/GCAxisInput.h:33-40` and `GCAxis2DInput.h:34-41`.
- `Sources/PS5Stream/Input.swift:176-180` reads `pad.leftThumbstick` / `rightThumbstick` through
  that API, so the app cannot see the raw center.
- chiaki-ng passes the SDL axis value directly:
  `vendor/chiaki-ng/gui/src/controllermanager.cpp:599-608`.
- SDL's DualSense HID driver maps the 8-bit report byte as
  `(value * 257) - 32768`; axes are at report offsets 1–4 for USB report `0x01` and 2–5 for
  Bluetooth report `0x31`:
  `libsdl-org/SDL` release-2.30.0, `src/joystick/hidapi/SDL_hidapi_ps5.c:1138-1145`,
  `:1460-1477`.
- The app already opens the DualSense HID device for the PS button and touchpad:
  `Sources/PS5Stream/DualSenseFeedback.swift:101-123`.
- User observation: chiaki-ng and direct PS5 drift at deadzone 0; this app does not.

## Design

1. Add `RawSticks` values to `DualSenseFeedback`'s existing input-report callback.
2. Parse USB `0x01` / Bluetooth `0x31`, map bytes exactly as SDL does, and deliver them to
   `Input` without applying any deadzone or curve.
3. `Input.snapshot` uses raw sticks when available; non-DualSense controllers keep the existing
   GameController path.
4. Clear raw sticks on HID removal so a disconnected controller cannot leave stale axes.
5. Keep buttons, triggers, touchpad, and motion unchanged.

## Acceptance

- At deadzone 0, a resting controller can show the same small drift as chiaki/native; no hidden
  app-side center clamp.
- Moving the stick produces the same direction and full-scale endpoints as chiaki.
- Non-DualSense fallback remains functional.

## Implementation record

- `DualSenseFeedback` now parses USB `0x01` / Bluetooth `0x31` stick bytes at SDL offsets
  (1–4 / 2–5) and maps each byte as `byte * 257 - 32768`.
- `Input.sticks` stores raw values under the existing input lock; `snapshot` uses them for
  DualSense and falls back to GameController for other controllers.
- `main.swift` wires `client.feedback.onSticks` to `input.sticks`.
- `swift test` passed; `Tools/make-app.sh` built the app; `git diff --check` passed.
- No commit or push.
- `swift test`, `Tools/make-app.sh`, and `git diff --check` pass.
- User verifies deadzone 0 on the real controller; no commit without current-turn authorization.

## Risks

- Raw HID report layout can differ over USB/Bluetooth; both are handled and must be checked on
  the user's controller.
- Y sign must match chiaki/SDL; verify direction, not just center.
- A raw drift value should be allowed to pass through unchanged; do not add a compensating
  deadzone.
