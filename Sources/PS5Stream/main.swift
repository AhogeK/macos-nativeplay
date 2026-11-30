// PS5Stream: native PS5 Remote Play for Apple silicon. The stream is a fixed 1080p60 SDR
// transport, rendered natively into a 1920×1080 drawable and aspect-fit to the window.
//
//   PS5Stream --host 192.168.1.20 [--bitrate 100000] [--no-dualsense] [--windowed] [--screen builtin] [--on-quit ask|rest|keep] [--hud|--no-hud] [--hud-opacity 0.35] [--verbose] [--capture-frames DIR] [--capture-count 120]
//   PS5Stream --file clip.mov          (offline test of the render pipeline)
//   --capture-frames writes that many decoded frames (raw bi-planar YCbCr + meta.json) before
//   any colour conversion, so SDR/HDR probes can use the native stream instead of screen capture.
//
// Keys: D toggles artifact clean-up, V dumps the next decoded frame, M toggles the microphone,
// R starts the armed 120-frame capture, S or Cmd-, shows settings, Cmd-Q quits, Cmd-Ctrl-F full screen.
// Without a controller: arrows = d-pad, Return = cross, Esc = circle, P = PS, O = options, T = touchpad.

import AVFoundation
import AppKit
import CoreGraphics
import QuartzCore
import GameController

private func builtInScreen() -> NSScreen? {
    NSScreen.screens.first { screen in
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return false }
        return CGDisplayIsBuiltin(number.uint32Value) != 0
    }
}

enum QuitAction: String {
    case ask, rest, keep
}

struct Options {
    var host: String?
    var file: String?
    var verbose = false
    var bitrate: UInt32 = 100000  // 100 Mbit/s: chiaki-ng's maximum, for a wired link; lower it if lost packets climb
    var seconds: Double?
    var onQuit: QuitAction?
    var testFeedback = false
    var hdr = ProcessInfo.processInfo.environment["PS5STREAM_HDR"] == "1"
    var hdrSwitchAfter: Double? = ProcessInfo.processInfo.environment["PS5STREAM_HDR_SWITCH_AFTER"].flatMap(Double.init)

    var dualsense = true  // ask for haptics/adaptive triggers even if the controller connects after launch
    var fullscreen = true

    var builtinScreen = false
    var testOverlayScreen: Int?
    var dumpFrame = false
    var captureFrames: String?
    var captureCount = 120
    var captureDelay: Double = 0
    var captureExit = false
    var hudEnabled = (UserDefaults.standard.object(forKey: "hudEnabled") as? NSNumber)?.boolValue ?? true
    var hudOpacity = (UserDefaults.standard.object(forKey: "hudOpacity") as? NSNumber)?.doubleValue ?? 0.35

    init(_ args: [String]) {
        var it = args.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--host": host = it.next()
            case "--file": file = it.next()
            case "--no-dualsense": dualsense = false
            case "--windowed": fullscreen = false
            case "--verbose": verbose = true
            case "--screen":
                if it.next() == "builtin" { builtinScreen = true }
            case "--test-overlay": testOverlayScreen = it.next().flatMap(Int.init)
            case "--bitrate": bitrate = it.next().flatMap { UInt32($0) } ?? bitrate
            case "--seconds": seconds = it.next().flatMap { Double($0) }
            case "--test-feedback": testFeedback = true
            case "--dump-frame": dumpFrame = true
            case "--capture-frames": captureFrames = it.next()
            case "--capture-count": captureCount = it.next().flatMap(Int.init) ?? captureCount
            case "--capture-delay": captureDelay = it.next().flatMap(Double.init) ?? captureDelay
            case "--capture-exit": captureExit = true
            case "--hdr": hdr = true
            case "--no-hdr": hdr = false
            case "--hdr-switch-after": hdrSwitchAfter = it.next().flatMap(Double.init)
            case "--hud": hudEnabled = true
            case "--no-hud": hudEnabled = false
            case "--hud-opacity":
                if let v = it.next().flatMap(Double.init), (0...1).contains(v) { hudOpacity = v }
            case "--on-quit": onQuit = it.next().flatMap { QuitAction(rawValue: $0) }
            default: print("unknown option \(a)")
            }
        }
    }
}

/// Plays a local file through the same renderer, for testing without the console.
final class FileSource {
    private let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private var timer: Timer?
    private var looper: NSObjectProtocol?
    private let burst = ProcessInfo.processInfo.environment["PS5STREAM_BURST"] == "1"
    private var held: CVPixelBuffer?

    init(url: URL, view: RenderView) {
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        let item = AVPlayerItem(url: url)
        item.add(output)
        player = AVPlayer(playerItem: item)
        looper = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            self?.player.seek(to: .zero)
            self?.player.play()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 240, repeats: true) { [weak self] _ in
            guard let self else { return }
            let t = self.output.itemTime(forHostTime: CACurrentMediaTime())
            if self.output.hasNewPixelBuffer(forItemTime: t),
               let pb = self.output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
                // PS5STREAM_BURST=1 holds every other frame and delivers them in pairs, like Wi-Fi does.
                if self.burst {
                    if let held = self.held { view.submit(held); view.submit(pb); self.held = nil } else { self.held = pb }
                } else {
                    view.submit(pb)
                }
            }
        }
        player.play()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var options: Options
    var window: NSWindow!
    let client = StreamClient()
    let input = Input()
    var fileSource: FileSource?
    private var streaming = false
    private var quitting = false
    private var retries = 0
    private var hdrSwitchScheduled = false
    private var intentionalStop = false
    private var reconnectingHDR = false
    private static let quitPrefKey = "quitAction"

    init(options: Options) { self.options = options }

    private var videoView: RenderView? { (window.contentView as? VideoContainer)?.video }
    private var settingsPanel: SettingsPanel? { (window.contentView as? VideoContainer)?.settings }

    /// A small menu bar: Settings (Cmd-,), full screen and quit, so they're findable without the keys.
    private func installMenu(settings: VideoContainer) {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let s = NSMenuItem(title: "Show/Hide Settings", action: #selector(VideoContainer.toggleSettings), keyEquivalent: ",")
        s.target = settings
        appMenu.addItem(s)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit PS5Stream", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let fs = NSMenuItem(title: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fs.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(fs)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let view = RenderView(frame: .zero)
        view.setHUDEnabled(options.hudEnabled)
        view.setHUDOpacity(options.hudOpacity)
        if options.dumpFrame { view.armFrameDump() }
        let exitAfterCapture = options.captureExit
        if let path = options.captureFrames {
            FrameCaptureRecorder.shared.start(directory: URL(fileURLWithPath: path),
                                              limit: options.captureCount,
                                              delay: options.captureDelay) {
                if exitAfterCapture {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { NSApp.terminate(nil) }
                }
            }
        }
        view.onCapture = {
            FrameCaptureRecorder.shared.trigger()
        }
        view.onMemoryPressure = { [weak self] in
            guard let self else { return }
            self.streaming = false
            self.client.stop()
            print("app: memory guard stopped the stream to protect the system")
            self.window?.title = "PS5Stream — stopped: memory pressure"
            // Releasing the stream is not enough when WindowServer owns the EDR surfaces;
            // terminate this process so every IOSurface and CAMetalLayer is torn down.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
        let container = VideoContainer(video: view)
        if let index = options.testOverlayScreen {
            if NSScreen.screens.indices.contains(index) {
                let screen = NSScreen.screens[index]
                window = NSWindow(contentRect: screen.frame, styleMask: [.borderless],
                                  backing: .buffered, defer: false)
                window.title = "PS5Stream test overlay"
                window.contentView = container
                window.level = .floating
                window.ignoresMouseEvents = true
                window.collectionBehavior = [.canJoinAllSpaces, .stationary]
                window.setFrame(screen.frame, display: false)
                window.orderFrontRegardless()
                print("window: test overlay \(index) on \(screen.localizedName)")
            } else {
                print("window: no screen \(index); using the normal window")
            }
        }
        if window == nil {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1512, height: 850),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered, defer: false)
            window.title = "PS5Stream"
            window.contentView = container
            installMenu(settings: container)
            window.collectionBehavior = [.fullScreenPrimary]
            if options.builtinScreen, let screen = builtInScreen() {
                let size = NSSize(width: 1512, height: 850)
                let frame = NSRect(x: screen.frame.midX - size.width / 2,
                                   y: screen.frame.midY - size.height / 2,
                                   width: size.width, height: size.height)
                window.setFrame(frame, display: false)
                print("window: testing on built-in display \(screen.localizedName)")
            } else {
                window.center()
            }
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            NSApp.activate(ignoringOtherApps: true)
            if options.fullscreen && !options.testFeedback {
                // Let AppKit finish ordering the window before asking for a fullscreen space. Asking in
                // the same run-loop turn can leave a normal 16:9 window at the visible-frame size.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    guard let self else { return }
                    NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
                    self.window.toggleFullScreen(nil)
                }
            }
        }

        if options.testFeedback {
            window.title = "PS5Stream — controller self-test (watch the lightbar, feel the motors, press L2/R2)"
            client.feedback.selfTest { NSApp.terminate(nil) }
            return
        }
        if let file = options.file {
            fileSource = FileSource(url: URL(fileURLWithPath: file), view: view)
        } else if let host = options.host ?? UserDefaults.standard.string(forKey: "host") ?? askHost() {
            UserDefaults.standard.set(host, forKey: "host")  // so the app can be opened from Finder next time
            startStream(host: host, view: view)
        } else {
            NSApp.terminate(nil)
        }

        if let s = options.seconds {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { NSApp.terminate(nil) }
        }
    }

    private func startStream(host: String, view: RenderView) {
        guard let pairing = Pairing.fromChiakiNG() else {
            fail("No paired console found. Pair the PS5 in chiaki-ng first.")
        }
        client.verbose = options.verbose
        client.decoder.onFrame = { [weak view] pb, decodedAt, receivedAt in
            view?.submit(pb, decodeAt: decodedAt, receivedAt: receivedAt)
        }
        client.onQuit = { [weak self] reason in
            guard let self else { return }
            if self.intentionalStop {
                self.intentionalStop = false
                print("test: ignoring intentional HDR reconnect stop")
                return
            }
            // The PS5 keeps the previous session busy for a few seconds after it ends.
            if reason.localizedCaseInsensitiveContains("already in use"),
               self.reconnectingHDR || self.client.videoCallbacks == 0,
               self.retries < 5 {
                self.retries += 1
                print("stream: console busy, retrying in 3 s (\(self.retries)/5)")
                self.client.stop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    _ = self.client.start(host: host, pairing: pairing,
                                          dualsense: self.options.dualsense, bitrateKbps: self.options.bitrate,
                                          hdr: self.options.hdr)
                }
                return
            }
            self.streaming = false
            print("quitting: \(reason)")
            NSApp.terminate(nil)
        }
        client.onKeyboard = { [weak self] text in self?.showKeyboard(text) }
        client.onLoginPin = { [weak self] wrong in self?.askLoginPin(wrong: wrong) }
        view.onKey = { [weak self] code, down in
            guard let self else { return }
            if code == 46 {  // M
                if down { self.client.toggleMic(); self.settingsPanel?.refresh() }
                return
            }
            self.input.key(code, down: down)
        }
        input.onChange = { [weak self] state in
            guard let self else { return }
            let started = CACurrentMediaTime()
            self.client.send(state)
            Stage0Trace.shared.inputSend((CACurrentMediaTime() - started) * 1000)
        }
        settingsPanel?.micLive = { [weak self] in self.map { !$0.client.micMuted } }
        settingsPanel?.toggleMic = { [weak self] in self?.client.toggleMic() }
        settingsPanel?.audioVolume = { [weak self] in self?.client.audioVolume }
        settingsPanel?.setAudioVolume = { [weak self] value in self?.client.audioVolume = value }
        client.feedback.onPSButton = { [weak self] down in
            if down { print("input: PS button") }
            self?.input.psButton(down)
        }
        client.feedback.onTouchpadButton = { [weak self] down in
            if down { print("input: touchpad click") }
            self?.input.touchpad(down)
        }
        input.onControllerConnected = { [weak self] c in self?.client.feedback.attach(c) }
        GCController.controllers().filter { $0.extendedGamepad != nil }.forEach { client.feedback.attach($0) }
        view.extraStats = { [weak self] elapsed in
            guard let c = self?.client else { return "" }
            let i = c.takeInterval()
            let seconds = max(elapsed, 0.001)
            var s = String(format: "RX %.1f Mbit/s (%.1f Mbit/%.2fs), biggest frame %d KB | lost %d, decode errors %d | decode %.1f ms",
                           i.mbits / seconds, i.mbits, seconds, i.largestKB, i.lost, i.errors, c.decoder.lastDecodeMs)
            s += String(format: " | cb in %d, cb p95/max %.3f/%.3f ms, inbox drop %d, dec out %d, fec lost/rec %d/%d, log drop %d",
                        i.callbacks, i.callbackP95Ms, i.callbackMaxMs, i.inboxDropped,
                        i.decodedOut, i.lost, i.recoveredOnly, i.logDropped)
            if !c.micMuted { s += " | mic live" }
            return s
        }
        if options.verbose {
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                guard let c = self?.client else { return }
                print("pipeline: chiaki callbacks \(c.videoCallbacks), decoded in \(c.decoder.samplesIn), out \(c.decoder.framesOut), lost \(c.framesLost), errors \(c.decodeFailures)")
            }
        }

        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, self.streaming else { return }
            print(self.client.feedback.summary)
        }

        let bitrate = options.bitrate
        let dualsense = options.dualsense
        window.title = "PS5Stream — connecting to \(host)…"
        DispatchQueue.global().async { [weak self] in
            let waiting = {
                DispatchQueue.main.async {
                    self?.window.title = "PS5Stream — allow Local Network access in the macOS prompt to continue"
                }
            }
            switch Console.ensureAwake(host: host, pairing: pairing, onWaitingForPermission: waiting) {
            case .awake: break
            case .timedOut:
                DispatchQueue.main.async {
                    self?.showFatal("The PS5 didn't wake up",
                                    "It didn't respond within 45 seconds. Check that it's on and connected to the network.")
                }
                return
            case .networkBlocked:
                DispatchQueue.main.async {
                    self?.showFatal("macOS is blocking PS5Stream from your network",
                                    "Turn on PS5Stream under System Settings → Privacy & Security → Local Network, then open the app again.",
                                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")
                }
                return
            }
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.client.start(host: host, pairing: pairing, dualsense: dualsense,
                                        bitrateKbps: bitrate, hdr: self.options.hdr) else {
                    self.fail("Could not start the session.")
                }
                self.streaming = true
                print("stream: DualSense features \(dualsense ? "on" : "off (--no-dualsense)")\(dualsense && !Input.dualSensePresent ? " (controller not seen yet)" : "")")
                print("stream: connecting to \(host) (1920x1080@60 requested, \(bitrate) kbps, \(self.options.hdr ? "HDR10 requested" : "SDR"))\(dualsense ? ", DualSense features" : "")")
                self.scheduleHDRSwitch(host: host, pairing: pairing)
            }
        }
    }
    private func scheduleHDRSwitch(host: String, pairing: Pairing) {
        guard let delay = options.hdrSwitchAfter, !hdrSwitchScheduled else { return }
        hdrSwitchScheduled = true
        print("test: HDR request switches after \(delay) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.options.hdr.toggle()
            print("test: reconnecting with \(self.options.hdr ? "HDR10" : "SDR")")
            self.intentionalStop = true
            self.reconnectingHDR = true
            self.retries = 0
            self.client.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.intentionalStop = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let ok = self.client.start(host: host, pairing: pairing,
                                           dualsense: self.options.dualsense,
                                           bitrateKbps: self.options.bitrate,
                                           hdr: self.options.hdr)
                print("test: HDR reconnect \(ok ? "started" : "failed")")
            }
        }
    }

    // MARK: On-screen keyboard

    private func showKeyboard(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "PS5 keyboard"
        alert.informativeText = "Type the text to send to the PS5."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = text
        alert.accessoryView = field
        alert.addButton(withTitle: "Send")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.client.submitKeyboard(response == .alertFirstButtonReturn ? field.stringValue : nil)
            self?.window.makeFirstResponder(self?.videoView)
        }
    }

    // MARK: Login passcode

    private func askLoginPin(wrong: Bool) {
        let alert = NSAlert()
        alert.messageText = wrong ? "Wrong passcode — try again" : "PS5 login passcode"
        alert.informativeText = "Your PS5 profile has a passcode. Enter it to start streaming."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.window.makeFirstResponder(self.videoView)
            if response == .alertFirstButtonReturn {
                self.client.sendLoginPin(field.stringValue)
            } else {
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: Quit / rest mode

    private func quitAction() -> QuitAction? {
        if let a = options.onQuit { return a }
        if options.seconds != nil { return .keep }
        if let saved = UserDefaults.standard.string(forKey: Self.quitPrefKey), let a = QuitAction(rawValue: saved), a != .ask {
            return a
        }
        let alert = NSAlert()
        alert.messageText = "Put the PS5 in rest mode?"
        alert.informativeText = "Rest mode keeps downloads and charging going, and the PS5 wakes up automatically next time you stream."
        alert.addButton(withTitle: "Rest Mode")
        alert.addButton(withTitle: "Leave On")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Remember my choice"
        let response = alert.runModal()
        let action: QuitAction?
        switch response {
        case .alertFirstButtonReturn: action = .rest
        case .alertSecondButtonReturn: action = .keep
        default: action = nil
        }
        if let action, alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(action.rawValue, forKey: Self.quitPrefKey)
        }
        return action
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard streaming, !quitting else { return .terminateNow }
        guard let action = quitAction() else { return .terminateCancel }
        quitting = true
        guard action == .rest else { return .terminateNow }
        client.goToRest()
        // Give the PS5 a moment to act on the request, then quit for real. (Not .terminateLater:
        // AppKit's wait loop for that does not run main-queue work, so the reply would never come.)
        window.title = "PS5Stream — putting the PS5 into rest mode…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSApp.terminate(nil) }
        return .terminateCancel
    }

    /// Shows a problem the user must fix, then quits (optionally opening a System Settings page).
    func showFatal(_ title: String, _ detail: String, settingsURL: String? = nil) {
        print("error: \(title). \(detail)")
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: settingsURL == nil ? "Quit" : "Open Settings")
        alert.runModal()
        if let settingsURL, let url = URL(string: settingsURL) { NSWorkspace.shared.open(url) }
        NSApp.terminate(nil)
    }

    func fail(_ message: String) -> Never {
        print(message)
        let alert = NSAlert()
        alert.messageText = "PS5Stream can't start"
        alert.informativeText = message
        alert.runModal()
        exit(1)
    }

    /// First launch without --host: ask for the console's address (remembered afterwards).
    private func askHost() -> String? {
        let alert = NSAlert()
        alert.messageText = "PS5 address"
        alert.informativeText = "Enter your PS5's IP address. On the PS5: Settings > Network > Connection Status > View Connection Status, then IPv4 Address."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = "192.168.1.20"
        alert.accessoryView = field
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Quit")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let host = field.stringValue.trimmingCharacters(in: .whitespaces)
        return host.isEmpty ? nil : host
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Shutting down waits for libchiaki's network threads; never let a sleeping or
        // unreachable console hold the app open for more than a couple of seconds.
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { [client] in
            client.stop()
            done.signal()
        }
        if done.wait(timeout: .now() + 3) == .timedOut { print("quit: stream shutdown timed out") }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// When opened from Finder, stdout goes nowhere; send it to ~/Library/Logs/PS5Stream.log instead.
func redirectOutputIfDetached() {
    var out = stat(), null = stat()
    guard fstat(STDOUT_FILENO, &out) == 0, stat("/dev/null", &null) == 0,
          out.st_dev == null.st_dev, out.st_ino == null.st_ino else { return }
    let path = NSHomeDirectory() + "/Library/Logs/PS5Stream.log"
    freopen(path, "w", stdout)
    freopen(path, "a", stderr)
}

TempArtifacts.cleanup()
redirectOutputIfDetached()
setvbuf(stdout, nil, _IOLBF, 0)
let options = Options(CommandLine.arguments)

let app = NSApplication.shared
let delegate = AppDelegate(options: options)
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
