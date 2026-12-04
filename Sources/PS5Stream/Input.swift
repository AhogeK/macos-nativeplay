// Controller (and fallback keyboard) input -> PS5 controller state.

import CPS5
import GameController
import QuartzCore

final class Input {
    var onChange: ((PSController, CFTimeInterval) -> Void)?
    var onControllerConnected: ((GCController) -> Void)?
    private var keyButtons: UInt32 = 0
    private var hidPS = false
    private var hidTouchpad = false
    private var rawSticks: RawSticks?
    private var observers: [NSObjectProtocol] = []
    private var motionTimer: Timer?
    private let inputLock = NSLock()
    private var lastController = PSController()
    private var pendingController: (controller: PSController, eventAt: CFTimeInterval)?
    private var controllerDirty = false
    private var edgeQueue: [(controller: PSController, eventAt: CFTimeInterval)] = []
    private var edgeDrainScheduled = false
    private var lastQueuedButtons: UInt32 = 0
    /// Wall time of the last real user input; renderer frame-gap logs use it for attribution.
    static private let lastInputAtLock = NSLock()
    static private var lastInputAtValue = Date().timeIntervalSince1970
    static private var lastInputEventAtValue: CFTimeInterval = 0
    static var lastInputAt: Double {
        get { lastInputAtLock.lock(); defer { lastInputAtLock.unlock() }; return lastInputAtValue }
        set { lastInputAtLock.lock(); lastInputAtValue = newValue; lastInputAtLock.unlock() }
    }
    static var lastInputEventAt: CFTimeInterval {
        get { lastInputAtLock.lock(); defer { lastInputAtLock.unlock() }; return lastInputEventAtValue }
    }

    private static func markInputEvent() {
        lastInputAtLock.lock()
        lastInputEventAtValue = CACurrentMediaTime()
        lastInputAtLock.unlock()
    }

    /// True when a DualSense is connected (the PS5 then sends haptics and trigger effects).
    static var dualSensePresent: Bool { GCController.controllers().contains { $0.extendedGamepad is GCDualSenseGamepad } }

    // Keyboard fallback for menus: arrows = d-pad, Return = cross, Esc = circle,
    // P = PS button, O = options, T = touchpad click.
    private let keyMap: [UInt16: Int] = [
        123: PS_BTN_LEFT, 124: PS_BTN_RIGHT, 126: PS_BTN_UP, 125: PS_BTN_DOWN,
        36: PS_BTN_CROSS, 53: PS_BTN_CIRCLE, 35: PS_BTN_PS, 31: PS_BTN_OPTIONS, 17: PS_BTN_TOUCHPAD,
    ]

    init() {
        GCController.shouldMonitorBackgroundEvents = true
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) {
            [weak self] note in
            if let c = note.object as? GCController { self?.attach(c) }
        })
        GCController.controllers().forEach(attach)
        // GameController events are bursty during active play. Snapshot them on its own queue,
        // coalesce to one 250 Hz send on the main queue, and never build state in the event handler.
        motionTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 250, repeats: true) { [weak self] _ in
            self?.flushController()
        }
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        print("input: \(controller.vendorName ?? "controller") connected")
        if let motion = controller.motion, motion.sensorsRequireManualActivation { motion.sensorsActive = true }
        // Keep macOS from acting on the PS button (opens Games/Apple Arcade) and the Create button
        // (screenshot/recording) while we're frontmost, so the presses reach the PS5 instead.
        for element in controller.physicalInputProfile.allElements {
            element.preferredSystemGestureState = .disabled
        }
        controller.handlerQueue = DispatchQueue(label: "PS5Stream.controller", qos: .userInteractive)
        pad.valueChangedHandler = { [weak self] pad, _ in self?.enqueue(pad) }
        onControllerConnected?(controller)
    }

    /// Publishes one immutable snapshot on the ordered edge queue. `makeSnapshot` runs with
    /// `inputLock` held; controller events detect significant analog change, fallbacks always mark.
    private func publish(_ makeSnapshot: () -> PSController, forceMarkInput: Bool) {
        inputLock.lock()
        let eventAt = CACurrentMediaTime()
        let s = makeSnapshot()
        let significant = forceMarkInput || Self.significantChange(s, lastController)
        var scheduleEdgeDrain = false
        if s.buttons != lastQueuedButtons {
            edgeQueue.append((s, eventAt))
            lastQueuedButtons = s.buttons
            if !edgeDrainScheduled {
                edgeDrainScheduled = true
                scheduleEdgeDrain = true
            }
        }
        pendingController = (s, eventAt)
        controllerDirty = true
        inputLock.unlock()
        if significant { Self.markInput() }
        if scheduleEdgeDrain {
            DispatchQueue.main.async { [weak self] in self?.flushEdges() }
        }
    }

    /// Keyboard and raw-HID fallbacks share the controller edge queue so a fallback state
    /// cannot overtake a pending controller press or lose a rapid press/release pair.
    private func publishFallback(_ mutate: () -> Void) {
        publish({
            mutate()
            let pad = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad
            if let pad { return self.snapshot(pad) }
            return self.combinedSnapshot()
        }, forceMarkInput: true)
    }

    func key(_ code: UInt16, down: Bool) {
        guard let bit = keyMap[code] else { return }
        publishFallback {
            if down { keyButtons |= UInt32(bit) } else { keyButtons &= ~UInt32(bit) }
        }
    }

    /// PS button as read from the DualSense's raw HID reports.
    func psButton(_ down: Bool) {
        publishFallback { hidPS = down }
    }

    /// Touchpad click as read from the DualSense's raw HID reports. macOS's
    /// touchpadButton registers surface touches as clicks, so it cannot be used.
    func touchpad(_ down: Bool) {
        publishFallback { hidTouchpad = down }
    }

    /// Raw DualSense axes from the HID report. GameController deadzones these values, so when
    /// the raw path is available it is the only way to preserve the physical center drift at
    /// deadzone 0, matching chiaki-ng and direct PS5 input.
    func sticks(_ sticks: RawSticks?) {
        let eventAt = CACurrentMediaTime()
        inputLock.lock()
        rawSticks = sticks
        let pad = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad
        if let pad {
            pendingController = (snapshot(pad), eventAt)
            controllerDirty = true
        }
        inputLock.unlock()
    }

    /// Called on the controller's handler queue. Button edges are queued in order and drained
    /// on the main queue immediately; analog and motion remain coalesced at 250 Hz.
    private func enqueue(_ pad: GCExtendedGamepad) {
        publish({ self.snapshot(pad) }, forceMarkInput: false)
    }

    private func flushController() {
        // Button edges are time-critical; drain them before the coalesced analog sample.
        flushEdges()
        inputLock.lock()
        guard controllerDirty, let pending = pendingController else { inputLock.unlock(); return }
        pendingController = nil
        controllerDirty = false
        lastController = pending.controller
        inputLock.unlock()
        onChange?(pending.controller, pending.eventAt)
    }

    private func flushEdges() {
        inputLock.lock()
        let edges = edgeQueue
        edgeQueue.removeAll()
        edgeDrainScheduled = false
        inputLock.unlock()
        for entry in edges { onChange?(entry.controller, entry.eventAt) }
    }

    /// Caller holds inputLock.
    private func combinedSnapshot() -> PSController {
        var s = lastController
        s.buttons = keyButtons | (hidPS ? UInt32(PS_BTN_PS) : 0) | (hidTouchpad ? UInt32(PS_BTN_TOUCHPAD) : 0)
        return s
    }

    /// Caller holds inputLock.
    private func snapshot(_ pad: GCExtendedGamepad) -> PSController {
        var s = combinedSnapshot()
        func set(_ pressed: Bool, _ bit: Int) { if pressed { s.buttons |= UInt32(bit) } }
        set(pad.buttonA.isPressed, PS_BTN_CROSS)
        set(pad.buttonB.isPressed, PS_BTN_CIRCLE)
        set(pad.buttonX.isPressed, PS_BTN_SQUARE)
        set(pad.buttonY.isPressed, PS_BTN_TRIANGLE)
        set(pad.dpad.left.isPressed, PS_BTN_LEFT)
        set(pad.dpad.right.isPressed, PS_BTN_RIGHT)
        set(pad.dpad.up.isPressed, PS_BTN_UP)
        set(pad.dpad.down.isPressed, PS_BTN_DOWN)
        set(pad.leftShoulder.isPressed, PS_BTN_L1)
        set(pad.rightShoulder.isPressed, PS_BTN_R1)
        set(pad.leftThumbstickButton?.isPressed ?? false, PS_BTN_L3)
        set(pad.rightThumbstickButton?.isPressed ?? false, PS_BTN_R3)
        set(pad.buttonMenu.isPressed, PS_BTN_OPTIONS)
        set(pad.buttonOptions?.isPressed ?? false, PS_BTN_SHARE)
        set(pad.buttonHome?.isPressed ?? false, PS_BTN_PS)
        s.l2 = UInt8(pad.leftTrigger.value * 255)
        s.r2 = UInt8(pad.rightTrigger.value * 255)
        if let rawSticks {
            s.left_x = rawSticks.leftX
            s.left_y = rawSticks.leftY
            s.right_x = rawSticks.rightX
            s.right_y = rawSticks.rightY
        } else {
            func axis(_ v: Float) -> Int16 { Int16(max(-1, min(1, v)) * 32767) }
            s.left_x = axis(pad.leftThumbstick.xAxis.value)
            s.left_y = axis(-pad.leftThumbstick.yAxis.value)  // PS5 expects down = positive
            s.right_x = axis(pad.rightThumbstick.xAxis.value)
            s.right_y = axis(-pad.rightThumbstick.yAxis.value)
        }

        if let ds = pad as? GCDualSenseGamepad {
            // GameController reports each finger as -1...1 with (0, 0) meaning no finger.
            func touch(_ p: GCControllerDirectionPad) -> (Bool, UInt16, UInt16) {
                let x = p.xAxis.value, y = p.yAxis.value
                let active = x != 0 || y != 0
                return (active, UInt16((x + 1) / 2 * 1919), UInt16((1 - y) / 2 * 1079))
            }
            let t0 = touch(ds.touchpadPrimary), t1 = touch(ds.touchpadSecondary)
            // Some PS5 titles open the touchpad UI for a bare surface contact over Remote
            // Play, while a directly connected controller only reacts to the click. Forward
            // touch points only while the physical touchpad button is down.
            let clicked = hidTouchpad
            s.touch_active = clicked ? (t0.0, t1.0) : (false, false)
            s.touch_x = clicked ? (t0.1, t1.1) : (0, 0)
            s.touch_y = clicked ? (t0.2, t1.2) : (0, 0)
        } else if let ds4 = pad as? GCDualShockGamepad {
            set(ds4.touchpadButton.isPressed, PS_BTN_TOUCHPAD)
        }

        if let motion = pad.controller?.motion, motion.hasRotationRate {
            s.has_motion = true
            let r = motion.rotationRate, a = motion.acceleration
            (s.gyro_x, s.gyro_y, s.gyro_z) = (Float(r.x), Float(r.y), Float(r.z))
            (s.accel_x, s.accel_y, s.accel_z) = (Float(a.x), Float(a.y), Float(a.z))
        }
        return s
    }

    /// Ignore sensor noise when attributing a frame gap to user input.
    private static func significantChange(_ a: PSController, _ b: PSController) -> Bool {
        if a.buttons != b.buttons || a.l2 != b.l2 || a.r2 != b.r2 { return true }
        if abs(Int(a.left_x) - Int(b.left_x)) > 256 || abs(Int(a.left_y) - Int(b.left_y)) > 256 { return true }
        if abs(Int(a.right_x) - Int(b.right_x)) > 256 || abs(Int(a.right_y) - Int(b.right_y)) > 256 { return true }
        if a.touch_active != b.touch_active || a.touch_x != b.touch_x || a.touch_y != b.touch_y { return true }
        if a.has_motion != b.has_motion { return true }
        if a.has_motion {
            if abs(a.gyro_x - b.gyro_x) > 0.05 || abs(a.gyro_y - b.gyro_y) > 0.05 || abs(a.gyro_z - b.gyro_z) > 0.05 { return true }
            if abs(a.accel_x - b.accel_x) > 0.05 || abs(a.accel_y - b.accel_y) > 0.05 || abs(a.accel_z - b.accel_z) > 0.05 { return true }
        }
        return false
    }

    private static func markInput() {
        markInputEvent()
        lastInputAtLock.lock()
        lastInputAtValue = Date().timeIntervalSince1970
        lastInputAtLock.unlock()
    }
 }
