// The whole settings surface: native stream readout, upscaling/target resolution, Artifact
// clean-up, latency, the in-app performance HUD, audio/microphone and controller vibration.

import AppKit

final class SettingsPanel: NSVisualEffectView {
    private weak var renderView: RenderView?
    var micLive: (() -> Bool?)?
    var toggleMic: (() -> Void)?
    var audioVolume: (() -> Float?)?
    var setAudioVolume: ((Float) -> Void)?

    private let cleanup = NSButton(checkboxWithTitle: "Artifact clean-up", target: nil, action: nil)
    private let hud = NSButton(checkboxWithTitle: "Performance HUD", target: nil, action: nil)
    private let hudOpacity = NSSlider(value: 0.45, minValue: 0.1, maxValue: 1, target: nil, action: nil)
    private let hudNote = NSTextField(labelWithString: "")
    private let volume = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let volumeNote = NSTextField(labelWithString: "")
    private let mic = NSButton(checkboxWithTitle: "Microphone", target: nil, action: nil)
    private let vibration = NSSlider(value: 0.2, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let vibrationNote = NSTextField(labelWithString: "")
    private let lowLatency = NSButton(checkboxWithTitle: "Low latency (tearing)", target: nil, action: nil)
    private let lowLatencyNote = NSTextField(labelWithString: "")
    private let frameGeneration = NSButton(checkboxWithTitle: "Frame generation (60→120)", target: nil, action: nil)
    private let frameGenerationNote = NSTextField(labelWithString: "")
    private let stream = NSTextField(labelWithString: "1080p60 · SDR")
    private let upscaling = NSPopUpButton(frame: .zero, pullsDown: false)
    private let targetResolution = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sharpness = NSSlider(value: 0.50, minValue: 0, maxValue: 0.85, target: nil, action: nil)
    private let sharpnessNote = NSTextField(labelWithString: "")

    init(renderView: RenderView) {
        self.renderView = renderView
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .vibrantDark)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true

        let title = NSTextField(labelWithString: "Settings")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let hint = NSTextField(labelWithString: "S to hide")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let close = NSButton(title: "Hide", target: self, action: #selector(hide))
        close.bezelStyle = .rounded
        close.controlSize = .small
        let header = NSStackView(views: [title, hint, NSView(), close])
        header.alignment = .firstBaseline

        for note in [hudNote, volumeNote, vibrationNote, lowLatencyNote, frameGenerationNote, sharpnessNote] {
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.maximumNumberOfLines = 2
            note.lineBreakMode = .byWordWrapping
            note.preferredMaxLayoutWidth = 222
            note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        stream.textColor = .secondaryLabelColor
        stream.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        upscaling.addItems(withTitles: ["Off (Catmull)", "Crisp (EASU + RCAS)", "Clear (Lanczos 4K)"])
        targetResolution.addItems(withTitles: ["1440p (1.33×)", "2160p (2.0×)"])
        upscaling.target = self
        upscaling.action = #selector(upscalingChanged)
        targetResolution.target = self
        targetResolution.action = #selector(targetResolutionChanged)

        sharpness.target = self
        sharpness.action = #selector(sharpnessChanged)
        sharpness.isContinuous = true
        sharpness.widthAnchor.constraint(equalToConstant: 200).isActive = true

        cleanup.target = self; cleanup.action = #selector(toggled(_:))
        hud.target = self; hud.action = #selector(toggled(_:))
        mic.target = self; mic.action = #selector(toggled(_:))
        lowLatency.target = self; lowLatency.action = #selector(toggled(_:))
        frameGeneration.target = self
        frameGeneration.action = #selector(toggled(_:))

        hudOpacity.target = self; hudOpacity.action = #selector(hudOpacityChanged)
        hudOpacity.isContinuous = true
        hudOpacity.widthAnchor.constraint(equalToConstant: 200).isActive = true

        volume.target = self; volume.action = #selector(volumeChanged)
        volume.isContinuous = true
        volume.widthAnchor.constraint(equalToConstant: 200).isActive = true

        vibration.target = self; vibration.action = #selector(vibrationChanged)
        vibration.isContinuous = true
        vibration.widthAnchor.constraint(equalToConstant: 200).isActive = true

        func row(_ label: String, _ views: NSView...) -> NSView {
            let l = NSTextField(labelWithString: label)
            l.textColor = .secondaryLabelColor
            l.alignment = .right
            l.widthAnchor.constraint(equalToConstant: 82).isActive = true
            let right = NSStackView(views: views)
            right.orientation = .vertical
            right.alignment = .leading
            right.spacing = 3
            right.widthAnchor.constraint(equalToConstant: 234).isActive = true
            let r = NSStackView(views: [l, right])
            r.orientation = .horizontal
            r.alignment = .top
            r.spacing = 12
            r.widthAnchor.constraint(equalToConstant: 328).isActive = true
            return r
        }

        let stack = NSStackView(views: [
            header,
            row("Stream", stream),
            row("Clean-up", cleanup),
            row("Latency", lowLatency, lowLatencyNote),
            row("Frame Gen", frameGeneration, frameGenerationNote),
            row("Upscale", upscaling),
            row("Target", targetResolution),
            row("Sharpness", sharpness, sharpnessNote),
            row("Monitor", hud, hudOpacity, hudNote),
            row("Audio", volume, volumeNote, mic),
            row("Controller", vibration, vibrationNote),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            widthAnchor.constraint(equalToConstant: 360),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        guard let v = renderView else { return }
        cleanup.state = v.cleanup ? .on : .off

        hud.state = v.hudEnabled ? .on : .off
        hudOpacity.floatValue = Float(v.hudOpacity)
        hudNote.stringValue = String(format: "Opacity %.0f%% · applies live", v.hudOpacity * 100)
        lowLatency.state = v.lowLatency ? .on : .off
        lowLatencyNote.stringValue = v.lowLatency ? "On · may tear" : "Default off · VSync"
        frameGeneration.state = v.frameGeneration ? .on : .off
        frameGenerationNote.stringValue = v.frameGeneration
            ? "On · 118–120 FPS"
            : "Off · low-latency 60 FPS"
        switch v.upscalingMode {
        case .off: upscaling.selectItem(at: 0)
        case .crisp: upscaling.selectItem(at: 1)
        case .clear: upscaling.selectItem(at: 2)
        }
        targetResolution.selectItem(at: v.targetResolution == .p1440 ? 0 : 1)
        sharpness.floatValue = Float(v.sharpness)
        if v.upscalingMode == .clear {
            sharpnessNote.stringValue = String(format: "Luma RCAS %.2f · Clear", v.sharpness)
        } else {
            sharpnessNote.stringValue = String(format: "RCAS %.2f · 0 = off", v.sharpness)
        }

        let level = audioVolume?() ?? 1
        volume.floatValue = level
        volumeNote.stringValue = String(format: "Stream volume %.0f%%", level * 100)

        if let live = micLive?() {
            mic.isEnabled = true
            mic.state = live ? .on : .off
        } else {
            mic.isEnabled = false
            mic.state = .off
        }

        let gain = (UserDefaults.standard.object(forKey: "vibration") as? NSNumber)?.floatValue ?? 0.2
        vibration.floatValue = min(max(gain, 0), 1)
        vibrationNote.stringValue = String(format: "Haptics %.0f%%", vibration.floatValue * 100)
    }

    @objc private func upscalingChanged() {
        switch upscaling.indexOfSelectedItem {
        case 1: renderView?.setUpscalingMode(.crisp)
        case 2: renderView?.setUpscalingMode(.clear)
        default: renderView?.setUpscalingMode(.off)
        }
        done()
    }

    @objc private func targetResolutionChanged() {
        renderView?.setTargetResolution(targetResolution.indexOfSelectedItem == 0 ? .p1440 : .p2160)
        done()
    }

    @objc private func sharpnessChanged() {
        renderView?.setSharpness(Double(sharpness.floatValue))
        sharpnessNote.stringValue = renderView?.upscalingMode == .clear
            ? String(format: "Luma RCAS %.2f · Clear", sharpness.floatValue)
            : String(format: "RCAS %.2f · 0 = off", sharpness.floatValue)
    }

    @objc private func toggled(_ b: NSButton) {
        guard let v = renderView else { return }
        switch b {
        case cleanup: v.setCleanup(b.state == .on)
        case lowLatency: v.setLowLatency(b.state == .on)
        case frameGeneration: v.setFrameGeneration(b.state == .on)
        case hud: v.setHUDEnabled(b.state == .on)
        case mic: toggleMic?()
        default: break
        }
        done()
    }

    @objc private func hudOpacityChanged() {
        renderView?.setHUDOpacity(Double(hudOpacity.floatValue))
        hudNote.stringValue = String(format: "Opacity %.0f%% · applies live", hudOpacity.floatValue * 100)
    }

    @objc private func volumeChanged() {
        setAudioVolume?(volume.floatValue)
        volumeNote.stringValue = String(format: "Stream volume %.0f%%", volume.floatValue * 100)
    }

    @objc private func vibrationChanged() {
        UserDefaults.standard.set(vibration.floatValue, forKey: "vibration")
        vibrationNote.stringValue = String(format: "Haptics %.0f%%", vibration.floatValue * 100)
    }

    @objc private func hide() { renderView?.onToggleSettings?() }

    private func done() {
        refresh()
        if let v = renderView { window?.makeFirstResponder(v) }
    }
}

/// Window content: the video, the settings panel and the live performance HUD.
final class VideoContainer: NSView {
    let video: RenderView
    let settings: SettingsPanel
    private let hud = HUDView(frame: .zero)

    init(video: RenderView) {
        self.video = video
        settings = SettingsPanel(renderView: video)
        super.init(frame: .zero)
        video.autoresizingMask = [.width, .height]
        addSubview(video)
        settings.translatesAutoresizingMaskIntoConstraints = false
        settings.isHidden = true
        addSubview(settings)
        hud.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hud)
        NSLayoutConstraint.activate([
            settings.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            settings.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            hud.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            hud.topAnchor.constraint(equalTo: topAnchor, constant: 16),
        ])
        video.onSettingsChanged = { [weak self] in
            self?.settings.refresh()
            self?.applyHUD()
        }
        video.onToggleSettings = { [weak self] in self?.toggleSettings() }
        video.onHUDMetrics = { [weak self] metrics in self?.hud.update(metrics) }
        video.onHUDConfigChanged = { [weak self] in self?.applyHUD() }
        applyHUD()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyHUD() {
        hud.apply(enabled: video.hudEnabled, opacity: video.hudOpacity)
    }

    override func layout() {
        super.layout()
        video.frame = bounds
    }

    @objc func toggleSettings() {
        settings.isHidden.toggle()
        if !settings.isHidden { settings.refresh() }
        video.keepsCursor = !settings.isHidden
        window?.makeFirstResponder(video)
        print("settings panel \(settings.isHidden ? "hidden" : "shown")")
    }
}
