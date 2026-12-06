// Plays the decoded PCM audio from the stream.
//
// libchiaki invokes `play` on a real-time audio thread. Never call AVAudioEngine
// lifecycle methods from that thread: a dying output device can make
// `start()/stop()` block in CoreAudio, which has taken WindowServer down with it.
// This class only copies samples on the caller's thread; engine setup, teardown
// and scheduling are serialized on `engineQueue`.

import AVFoundation
import QuartzCore

final class AudioPlayer {
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var configurationObserver: NSObjectProtocol?
    private let engineQueue = DispatchQueue(label: "ps5stream.audio.engine", qos: .userInitiated)
    private let lock = NSLock()
    private var queued = 0
    private let maxQueued = 8  // ~80 ms; beyond this we drop audio rather than drift behind the picture
    private var configuring = false
    private var shuttingDown = false
    private var lastProgressAt = CACurrentMediaTime()

    /// App-level stream volume, independent of the macOS output volume.
    private var _volume: Float = {
        let saved = UserDefaults.standard.object(forKey: "audioVolume") as? NSNumber
        return min(max(saved?.floatValue ?? 1, 0), 1)
    }()
    var volume: Float {
        get {
            lock.lock(); defer { lock.unlock() }
            return _volume
        }
        set {
            let v = min(max(newValue, 0), 1)
            lock.lock()
            _volume = v
            lock.unlock()
            engineQueue.async { [weak self] in
                self?.engine?.mainMixerNode.outputVolume = v
            }
        }
    }

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    /// Called from libchiaki's audio thread with interleaved 16-bit samples.
    func play(pcm: UnsafePointer<Int16>, frames: Int, channels: Int, rate: Double) {
        guard frames > 0, channels > 0 else { return }

        lock.lock()
        let blocked = shuttingDown || configuring || queued >= maxQueued
        if !blocked { queued += 1 }
        let currentFormat = format
        let stalled = blocked && CACurrentMediaTime() - lastProgressAt > 1
        lock.unlock()
        if blocked {
            if stalled { requestConfigure(channels: channels, rate: rate) }
            return
        }

        guard let currentFormat,
              Int(currentFormat.channelCount) == channels,
              currentFormat.sampleRate == rate else {
            releaseOne()
            requestConfigure(channels: channels, rate: rate)
            return
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: currentFormat, frameCapacity: AVAudioFrameCount(frames)),
              let out = buffer.floatChannelData
        else {
            releaseOne()
            return
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        for ch in 0..<channels {
            let dst = out[ch]
            for i in 0..<frames { dst[i] = Float(pcm[i * channels + ch]) / 32768 }
        }

        engineQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let node = self.node
            let active = self.format != nil && !self.shuttingDown
            self.lock.unlock()
            guard active, let node else {
                self.releaseOne()
                return
            }
            node.scheduleBuffer(buffer) { [weak self] in self?.releaseOne() }
        }
    }

    /// Called when the stream stops; all later audio packets are dropped.
    func shutdown() {
        lock.lock()
        shuttingDown = true
        lock.unlock()
        engineQueue.async { [weak self] in
            guard let self else { return }
            self.teardown()
            self.lock.lock()
            self.shuttingDown = false
            self.lock.unlock()
        }
    }

    private func releaseOne() {
        lock.lock()
        queued = max(0, queued - 1)
        lastProgressAt = CACurrentMediaTime()
        lock.unlock()
    }

    private func requestConfigure(channels: Int, rate: Double) {
        lock.lock()
        if configuring || shuttingDown {
            lock.unlock()
            return
        }
        configuring = true
        lock.unlock()
        engineQueue.async { [weak self] in
            guard let self else { return }
            self.configure(channels: channels, rate: rate)
            self.lock.lock()
            self.configuring = false
            self.lock.unlock()
        }
    }

    private func configure(channels: Int, rate: Double) {
        lock.lock()
        let stopping = shuttingDown
        lock.unlock()
        guard !stopping else { return }

        teardown()
        guard let f = AVAudioFormat(standardFormatWithSampleRate: rate,
                                    channels: AVAudioChannelCount(channels)) else {
            print("audio: unsupported format \(channels)ch @ \(rate) Hz")
            return
        }

        let e = AVAudioEngine()
        let n = AVAudioPlayerNode()
        e.attach(n)
        e.mainMixerNode.outputVolume = volume
        do {
            try e.connectNode(n, to: e.mainMixerNode, format: f)
            try e.start()
            try n.playAudio()
        } catch {
            e.stop()
            print("audio: \(error.localizedDescription)")
            return
        }

        lock.lock()
        engine = e
        node = n
        format = f
        queued = 0
        lastProgressAt = CACurrentMediaTime()
        lock.unlock()
        observeConfiguration(of: e)
    }

    private func teardown() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        lock.lock()
        let e = engine
        let n = node
        engine = nil
        node = nil
        format = nil
        queued = 0
        lastProgressAt = CACurrentMediaTime()
        lock.unlock()
        n?.stop()
        e?.stop()
    }

    private func observeConfiguration(of engine: AVAudioEngine) {
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.configurationChanged()
        }
    }

    private func configurationChanged() {
        lock.lock()
        let f = format
        let stopping = shuttingDown
        lock.unlock()
        guard !stopping, let f else { return }
        print("audio: output configuration changed; rebuilding")
        requestConfigure(channels: Int(f.channelCount), rate: f.sampleRate)
    }
}
