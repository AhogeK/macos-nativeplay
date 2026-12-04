// Connects to the PS5 with libchiaki, using the pairing that chiaki-ng already saved.

import CPS5
import FramePlanning
import Foundation
import Dispatch
import QuartzCore


struct Pairing {
    let registKey: Data
    let morning: Data
    /// The PS5 profile's login passcode, if it was saved in chiaki-ng.
    let loginPin: String?

    /// Reads the first console registered in chiaki-ng's preferences.
    static func fromChiakiNG() -> Pairing? {
        let app = "com.chiaki.Chiaki" as CFString
        func data(_ key: String) -> Data? {
            CFPreferencesCopyAppValue("registered_hosts.1.\(key)" as CFString, app) as? Data
        }
        guard let regist = data("rp_regist_key"), let morning = data("rp_key"),
              regist.count == 16, morning.count == 16
        else { return nil }
        let pin = CFPreferencesCopyAppValue("registered_hosts.1.console_pin" as CFString, app) as? String
        return Pairing(registKey: regist, morning: morning,
                       loginPin: pin.flatMap { $0.count == 4 && $0.allSatisfy(\.isNumber) ? $0 : nil })
    }
}

enum Console {
    enum WakeResult { case awake, timedOut, networkBlocked }

    /// Wakes the PS5 from rest mode if needed. Blocks up to `timeout` seconds.
    static func ensureAwake(host: String, pairing: Pairing, timeout: Double = 45,
                            onWaitingForPermission: (() -> Void)? = nil) -> WakeResult {
        // A new app's first packet makes macOS ask for Local Network access; give the user
        // up to a minute to answer that prompt before giving up.
        var state = ps_probe(host, 1500)
        if state == PS_HOST_BLOCKED {
            print("console: waiting for Local Network permission…")
            onWaitingForPermission?()
            let deadline = Date().addingTimeInterval(60)
            while state == PS_HOST_BLOCKED, Date() < deadline {
                Thread.sleep(forTimeInterval: 1)
                state = ps_probe(host, 1500)
            }
        }
        switch state {
        case PS_HOST_READY: return .awake
        case PS_HOST_BLOCKED: return .networkBlocked
        case PS_HOST_STANDBY: print("console: in rest mode, waking it up…")
        default: print("console: no reply, sending wake-up anyway…")
        }
        _ = pairing.registKey.withUnsafeBytes { ps_wakeup(host, $0.bindMemory(to: UInt8.self).baseAddress) }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch ps_probe(host, 1000) {
            case PS_HOST_READY:
                print("console: awake")
                Thread.sleep(forTimeInterval: 2)  // Remote Play needs a moment after wake-up
                return .awake
            case PS_HOST_BLOCKED:
                return .networkBlocked
            default:
                Thread.sleep(forTimeInterval: 1)
            }
        }
        return .timedOut
    }
}

private let callbackTimingCapacity = 512

private func monotonicSeconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
}

private struct DecodeJob {
    let data: Data
    let framesLost: Int32
    let recovered: Bool
    let receivedAt: CFTimeInterval
    var enqueuedAt: CFTimeInterval = 0
}

/// Serial decode inbox. The chiaki callback only copies bytes into this bounded queue; the
/// worker owns VideoToolbox and the downstream frame submission.
private final class DecodeInbox {
    private let condition = NSCondition()
    private var jobs: [DecodeJob] = []
    private var stopped = false
    private let capacity: Int
    private(set) var dropped = 0
    /// Set when a unit was discarded, so the caller can ask the console for a fresh IDR.
    var onNeedsKeyframe: (() -> Void)?
    var onJob: ((DecodeJob) -> Void)?

    func takeDropped() -> Int {
        condition.lock()
        defer { condition.unlock() }
        let value = dropped
        dropped = 0
        return value
    }

    init(capacity: Int) { self.capacity = capacity }

    func start(on queue: DispatchQueue) {
        queue.async { [weak self] in self?.run() }
    }

    func enqueue(_ job: DecodeJob) {
        condition.lock()
        guard !stopped else { condition.unlock(); return }
        var job = job
        job.enqueuedAt = CACurrentMediaTime()
        // A compressed H.265 access unit cannot be dropped in the middle of a GOP: the reference
        // chain breaks and every later frame fails until a new IDR arrives. So the unit that just
        // arrived is the one that goes, and the console is asked for a keyframe.
        let overflow = DecodeInboxPolicy.overflow(queued: jobs.count, capacity: capacity)
        if overflow.dropped > 0 {
            // Never discard an arriving keyframe: it is the only unit that can repair the
            // reference chain, so the stale backlog goes instead.
            if DecodeInboxPolicy.isKeyframe(job.data) {
                dropped += jobs.count
                jobs.removeAll(keepingCapacity: true)
                jobs.append(job)
                condition.broadcast()
                condition.unlock()
                return
            }
            dropped += overflow.dropped
            condition.broadcast()
            condition.unlock()
            onNeedsKeyframe?()
            return
        }
        jobs.append(job)
        condition.broadcast()
        condition.unlock()
    }

    func stop() {
        condition.lock()
        stopped = true
        jobs.removeAll()
        condition.broadcast()
        condition.unlock()
    }

    private func run() {
        while true {
            condition.lock()
            while jobs.isEmpty && !stopped { condition.wait() }
            if stopped {
                condition.unlock()
                return
            }
            let job = jobs.removeFirst()
            condition.unlock()
            onJob?(job)
        }
    }
}

/// Bounded background writer. Repeated "Missing unit" messages collapse into one line per
/// second; all other chiaki logs are printed off the receive thread.
private final class BackgroundLogWriter {
    private let condition = NSCondition()
    private var pending: [String] = []
    private var missingCount = 0
    private var windowStart = 0.0
    private var stopped = false
    private let capacity: Int
    private var droppedCount = 0

    init(capacity: Int) { self.capacity = capacity }

    var dropped: Int {
        condition.lock()
        defer { condition.unlock() }
        return droppedCount
    }

    func takeDropped() -> Int {
        condition.lock()
        defer { condition.unlock() }
        let value = droppedCount
        droppedCount = 0
        return value
    }

    func start(on queue: DispatchQueue) {
        queue.async { [weak self] in self?.run() }
    }

    func write(_ message: String) {
        let line = message.hasPrefix("chiaki:") ? message : "chiaki: \(message)"
        condition.lock()
        defer { condition.unlock() }
        guard !stopped else { return }
        if line.localizedCaseInsensitiveContains("Missing unit") {
            let now = monotonicSeconds()
            if missingCount > 0, now - windowStart >= 1.0 { flushMissingLocked() }
            if missingCount == 0 { windowStart = now }
            missingCount += 1
        } else {
            appendLocked(line)
        }
        condition.broadcast()
    }

    func stop() {
        condition.lock()
        stopped = true
        if missingCount > 0 { flushMissingLocked() }
        condition.broadcast()
        condition.unlock()
    }

    private func appendLocked(_ line: String) {
        if pending.count >= capacity {
            pending.removeFirst()
            droppedCount += 1
        }
        pending.append(line)
    }

    private func flushMissingLocked() {
        guard missingCount > 0 else { return }
        appendLocked("chiaki: Missing unit x\(missingCount) (coalesced)")
        missingCount = 0
    }

    private func run() {
        while true {
            condition.lock()
            while pending.isEmpty && missingCount == 0 && !stopped { condition.wait() }
            if stopped {
                if missingCount > 0 { flushMissingLocked() }
                let batch = pending
                pending.removeAll()
                condition.unlock()
                for line in batch { print(line) }
                return
            }
            if missingCount > 0 {
                let remaining = 1.0 - (monotonicSeconds() - windowStart)
                if remaining > 0, pending.isEmpty {
                    condition.wait(until: Date(timeIntervalSinceNow: remaining))
                    condition.unlock()
                    continue
                }
                if remaining <= 0 { flushMissingLocked() }
            }
            let batch = pending
            pending.removeAll()
            condition.unlock()
            for line in batch { print(line) }
        }
    }
}

final class StreamClient {
    let decoder = HEVCDecoder()
    let audio = AudioPlayer()

    var audioVolume: Float {
        get { audio.volume }
        set {
            audio.volume = newValue
            UserDefaults.standard.set(Double(audio.volume), forKey: "audioVolume")
        }
    }
    let feedback = DualSenseFeedback()
    let mic = Microphone()
    var onQuit: ((String) -> Void)?
    /// The PS5 opened its on-screen keyboard; argument is the current text.
    var onKeyboard: ((String) -> Void)?
    /// The PS5 wants the profile passcode; argument is true if the last one was wrong.
    var onLoginPin: ((Bool) -> Void)?
    private var savedPin: String?
    var verbose = false

    private var session: OpaquePointer?
    /// Guards the session pointer and counts calls that are still inside libchiaki. The session is
    /// only freed after every in-flight call has returned, so a keyframe/mic/controller path can
    /// never touch a released pointer.
    private let sessionLock = NSCondition()
    private var sessionStopping = false
    private var activeCalls = 0
    private let metricsLock = NSLock()
    private var _framesLost = 0
    private var _decodeFailures = 0
    private var _videoCallbacks = 0
    private var _bytesReceived = 0
    private var _largestFrame = 0
    private var _recoveredOnly = 0
    private var callbackDurations = [Double](repeating: 0, count: callbackTimingCapacity)
    private var callbackDurationCount = 0
    private var callbackDurationIndex = 0
    private let decodeInbox = DecodeInbox(capacity: 24)
    private let logWriter = BackgroundLogWriter(capacity: 256)
    private let decodeQueue = DispatchQueue(label: "PS5Stream.decode", qos: .userInitiated)
    private let logQueue = DispatchQueue(label: "PS5Stream.log", qos: .utility)
    /// Keyframe requests leave the decode path: the console call takes the Takion send mutex.
    private let keyframeQueue = DispatchQueue(label: "PS5Stream.keyframe", qos: .userInitiated)

    private(set) var micMuted = true
    private var keyboardShown = false


    init() {
        decoder.onNeedsKeyframe = { [weak self] in self?.requestKeyframe(force: true) }
        decodeInbox.onJob = { [weak self] job in self?.process(job) }
        decodeInbox.onNeedsKeyframe = { [weak self] in self?.requestKeyframe() }
        decodeInbox.start(on: decodeQueue)
        logWriter.start(on: logQueue)
    }

    /// Runs `body` with a live session and keeps the pointer alive until `body` returns. The lock
    /// is released before the C call, so a blocking chiaki call can never stall teardown or a
    /// second caller.
    @discardableResult
    private func withSession<T>(_ body: (OpaquePointer) -> T) -> T? {
        sessionLock.lock()
        guard !sessionStopping, let session else { sessionLock.unlock(); return nil }
        activeCalls += 1
        sessionLock.unlock()
        defer {
            sessionLock.lock()
            activeCalls -= 1
            if activeCalls == 0 { sessionLock.broadcast() }
            sessionLock.unlock()
        }
        return body(session)
    }

    /// Asks the console for a fresh IDR. A dropped compressed unit or a failed decode breaks the
    /// H.265 reference chain, so the stream repairs itself instead of losing the rest of the GOP.
    /// Requests are throttled: a burst of corrupt frames must not make the console re-encode
    /// keyframes back to back and spike the bitrate.
    private func requestKeyframe(force: Bool = false) {
        keyframeQueue.async { [weak self] in
            guard let self else { return }
            let now = CACurrentMediaTime()
            if !force, now - self.lastKeyframeRequestAt < 0.3 { return }
            self.lastKeyframeRequestAt = now
            self.withSession { ps_session_request_keyframe($0) }
        }
    }

    /// Last keyframe request, kept on the keyframe queue only.
    private var lastKeyframeRequestAt: CFTimeInterval = 0

    deinit {
        decodeInbox.stop()
        logWriter.stop()
    }

    var framesLost: Int {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return _framesLost
    }

    var decodeFailures: Int {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return _decodeFailures
    }

    var videoCallbacks: Int {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return _videoCallbacks
    }

    var bytesReceived: Int {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return _bytesReceived
    }

    var largestFrame: Int {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return _largestFrame
    }

    /// Maximum chiaki video-callback duration over the recent callback window.
    var videoCallbackMaxMs: Double {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return callbackTimingSnapshotLocked().max
    }

    /// 95th-percentile chiaki video-callback duration over the recent callback window.
    var videoCallbackP95Ms: Double {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return callbackTimingSnapshotLocked().p95
    }
    var logQueueDropped: Int { logWriter.takeDropped() }

    func start(host: String, pairing: Pairing, dualsense: Bool, bitrateKbps: UInt32,
               hdr: Bool = false, width: UInt32 = 1920, height: UInt32 = 1080) -> Bool {
        savedPin = pairing.loginPin
        decoder.hdrEnabled = hdr
        mic.onFrame = { [weak self] pcm in
            self?.withSession { ps_session_mic_frame($0, pcm) }
        }
        let user = Unmanaged.passUnretained(self).toOpaque()
        let startedSession = host.withCString { hostPtr in
            pairing.registKey.withUnsafeBytes { regist in
                pairing.morning.withUnsafeBytes { morning in
                    var cfg = PSConfig()
                    cfg.host = hostPtr
                    cfg.regist_key = regist.bindMemory(to: UInt8.self).baseAddress
                    cfg.morning = morning.bindMemory(to: UInt8.self).baseAddress
                    cfg.width = width
                    cfg.height = height
                    cfg.fps = 60
                    cfg.bitrate_kbps = bitrateKbps
                    cfg.dualsense = dualsense
                    cfg.hdr = hdr
                    cfg.verbose = verbose
                    cfg.user = user
                    cfg.video_cb = { buf, size, lost, recovered, user in
                        let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
                        let receivedAt = CACurrentMediaTime()
                        let started = DispatchTime.now().uptimeNanoseconds
                        let data = buf.map { Data(UnsafeBufferPointer(start: $0, count: size)) } ?? Data()
                        me.decodeInbox.enqueue(DecodeJob(
                            data: data, framesLost: lost, recovered: recovered,
                            receivedAt: receivedAt))
                        me.metricsLock.lock()
                        me._videoCallbacks += 1
                        me._bytesReceived += size
                        me._largestFrame = max(me._largestFrame, size)
                        me._framesLost += Int(lost)
                        me.recordCallbackDurationLocked(DispatchTime.now().uptimeNanoseconds - started)
                        me.metricsLock.unlock()
                        if lost > 0 {
                            Stage0Trace.shared.dumpIfStalled("fec lost \(lost)")
                        }
                        // Always report success: the decode happens later on the decode queue, so a
                        // failure here would be blamed on the wrong access unit and would drop a
                        // perfectly good frame (or the IDR that repairs the chain). A failure asks
                        // the console for a keyframe instead.
                        return true
                    }

                    cfg.audio_cb = { pcm, frames, channels, rate, user in
                        let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
                        me.audio.play(pcm: pcm!, frames: frames, channels: Int(channels), rate: Double(rate))
                    }
                    cfg.haptics_cb = { pcm, frames, user in
                        let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
                        me.feedback.haptics(pcm!, frames: frames)
                    }
                    cfg.event_cb = { event, user in
                        let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
                        me.handle(event!.pointee)
                    }
                    return ps_session_start(&cfg)
                }
            }
        }
        sessionLock.lock()
        sessionStopping = false
        session = startedSession
        sessionLock.unlock()
        return startedSession != nil
    }

    private func handle(_ e: PSEvent) {
        let text = e.message.map { String(cString: $0) } ?? ""
        switch e.type {
        case PS_EVENT_CONNECTED:
            print("stream: connected")
        case PS_EVENT_QUIT:
            // The PS5 doesn't send a final "motors off" when a session ends.
            feedback.detach()
            print("stream: ended (\(text))")
            DispatchQueue.main.async { self.onQuit?(text) }
        case PS_EVENT_RUMBLE:
            feedback.rumble(left: e.left, right: e.right)
        case PS_EVENT_TRIGGER_EFFECTS:
            var l = e.trigger_left, r = e.trigger_right
            let left = withUnsafeBytes(of: &l) { Array($0) }, right = withUnsafeBytes(of: &r) { Array($0) }
            feedback.triggers(leftType: e.trigger_type_left, left: left, rightType: e.trigger_type_right, right: right)
        case PS_EVENT_LED:
            feedback.light(r: e.rgb.0, g: e.rgb.1, b: e.rgb.2)
        case PS_EVENT_PLAYER_INDEX:
            feedback.player(index: e.player_index)
        case PS_EVENT_HAPTIC_INTENSITY:
            feedback.intensity(haptic: e.intensity)
        case PS_EVENT_TRIGGER_INTENSITY:
            feedback.intensity(trigger: e.intensity)
        case PS_EVENT_KEYBOARD_OPEN:
            DispatchQueue.main.async {
                guard !self.keyboardShown else { return }
                self.keyboardShown = true
                self.onKeyboard?(text)
            }
        case PS_EVENT_KEYBOARD_CLOSE:
            DispatchQueue.main.async { self.keyboardShown = false }
        case PS_EVENT_LOGIN_PIN:
            let wrong = e.intensity != 0
            if !wrong, let pin = savedPin {
                print("stream: sending saved login passcode")
                savedPin = nil  // only try it once
                sendLoginPin(pin)
            } else {
                DispatchQueue.main.async { self.onLoginPin?(wrong) }
            }
        case PS_EVENT_LOG:
            logWriter.write(text)

        default:
            break
        }
    }

    /// Counters since the previous call, for the once-a-second stats line.
    private var last = (bytes: 0, lost: 0, errors: 0, callbacks: 0, decodedOut: 0, recoveredOnly: 0)
    func takeInterval() -> (mbits: Double, lost: Int, errors: Int, largestKB: Int,
                           callbacks: Int, callbackP95Ms: Double, callbackMaxMs: Double,
                           inboxDropped: Int, decodedOut: Int, recoveredOnly: Int, logDropped: Int) {
        metricsLock.lock()
        let timing = callbackTimingSnapshotLocked()
        // This line is a one-second window: clear the ring so p95/max describe this second instead
        // of carrying up to 8.5 s of history (which made p95 drift upward after occlusion).
        callbackDurationCount = 0
        callbackDurationIndex = 0
        let decodedNow = decoder.framesOut
        let inboxDropped = decodeInbox.takeDropped()
        let logDropped = logWriter.takeDropped()
        let delta = (bytes: _bytesReceived - last.bytes,
                     lost: _framesLost - last.lost,
                     errors: _decodeFailures - last.errors,
                     largestKB: _largestFrame / 1024,
                     callbacks: _videoCallbacks - last.callbacks,
                     recoveredOnly: _recoveredOnly - last.recoveredOnly,
                     decodedOut: decodedNow - last.decodedOut,
                     inboxDropped: inboxDropped,
                     logDropped: logDropped)
        last = (_bytesReceived, _framesLost, _decodeFailures, _videoCallbacks,
                decodedNow, _recoveredOnly)
        _largestFrame = 0
        metricsLock.unlock()
        return (Double(delta.bytes) * 8 / 1_000_000, delta.lost, delta.errors, delta.largestKB,
                delta.callbacks, timing.p95, timing.max, delta.inboxDropped,
                delta.decodedOut, delta.recoveredOnly, delta.logDropped)
    }
    private func recordCallbackDurationLocked(_ nanoseconds: UInt64) {
        let ms = Double(nanoseconds) / 1_000_000.0
        if callbackDurationCount < callbackDurations.count {
            callbackDurations[callbackDurationCount] = ms
            callbackDurationCount += 1
            callbackDurationIndex = callbackDurationCount % callbackDurations.count
        } else {
            callbackDurations[callbackDurationIndex] = ms
            callbackDurationIndex = (callbackDurationIndex + 1) % callbackDurations.count
        }
    }

    private func callbackTimingSnapshotLocked() -> (max: Double, p95: Double) {
        guard callbackDurationCount > 0 else { return (0, 0) }
        let values = Array(callbackDurations[0..<callbackDurationCount]).sorted()
        let rank = min(values.count - 1, max(0, Int(ceil(Double(values.count) * 0.95)) - 1))
        return (values[values.count - 1], values[rank])
    }

    private func process(_ job: DecodeJob) {
        // `recovered` with zero lost frames is ordinary FEC reference recovery: chiaki found a
        // usable reference without a hole in the stream. Frame loss is already tracked in `lost`
        // and the decoder asks for an IDR by itself, so only the counter moves here.
        if job.recovered, job.framesLost == 0 {
            metricsLock.lock(); _recoveredOnly += 1; metricsLock.unlock()
        }
        let dequeuedAt = CACurrentMediaTime()
        Stage0Trace.shared.decodeInboxWait(max(0, (dequeuedAt - job.enqueuedAt) * 1000))
        let ok = job.data.withUnsafeBytes {
            decoder.decode($0.bindMemory(to: UInt8.self), receivedAt: job.receivedAt)
        }
        if !ok {
            metricsLock.lock()
            _decodeFailures += 1
            metricsLock.unlock()
            requestKeyframe()
        }
    }


    func send(_ controller: PSController) {
        var c = controller
        withSession { ps_session_set_controller($0, &c) }
    }

    func sendLoginPin(_ pin: String) {
        withSession { ps_session_set_login_pin($0, pin) }
    }

    func submitKeyboard(_ text: String?) {
        keyboardShown = false
        withSession { ps_session_keyboard_text($0, text ?? "", text != nil) }
    }

    /// Returns the new muted state.
    @discardableResult
    func toggleMic() -> Bool {
        if micMuted {
            guard mic.start() else { return true }
            guard withSession({ ps_session_set_mic_muted($0, false) }) != nil else {
                mic.stop()
                return true
            }
            micMuted = false
        } else {
            withSession { ps_session_set_mic_muted($0, true) }
            mic.stop()
            micMuted = true
        }
        print("mic: \(micMuted ? "muted" : "live")")
        return micMuted
    }

    func goToRest() {
        print("console: putting PS5 into rest mode")
        withSession { ps_session_goto_bed($0) }
    }

    func stop() {
        decoder.clearPendingFrameStats()
        // Zero the motors even if the session already ended; the controller keeps its last
        // output report otherwise.
        feedback.detach()
        mic.stop()
        // Mark the session as closing, take it out of reach, then wait until every call that is
        // already inside libchiaki has returned. ps_session_stop joins the chiaki threads and
        // frees the session, so it must run with the lock released and with no callers left.
        sessionLock.lock()
        sessionStopping = true
        let s = session
        session = nil
        while activeCalls > 0 { sessionLock.wait() }
        sessionLock.unlock()
        if let s { ps_session_stop(s) }
        audio.shutdown()
    }
}
