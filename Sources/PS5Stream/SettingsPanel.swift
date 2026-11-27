// On-screen settings panel over the video (S or Cmd-, shows and hides it). Everything here can also be
// changed with the single-key shortcuts; both go through the same RenderView setters, so the panel
// always shows what's actually running.

import AppKit

final class SettingsPanel: NSVisualEffectView {
    private weak var renderView: RenderView?
    /// Microphone state, nil when there's no live session (file playback).
    var micLive: (() -> Bool?)?
    var toggleMic: (() -> Void)?

    private let power = NSSegmentedControl(labels: RenderView.Power.allCases.map(\.name), trackingMode: .selectOne, target: nil, action: nil)
    private let powerNote = NSTextField(labelWithString: "")
    private let upscaler = NSPopUpButton()
    private let statusNote = NSTextField(labelWithString: "")
    private let motion = NSPopUpButton()
    private let motionNote = NSTextField(labelWithString: "")
    private let output = NSPopUpButton()
    private let present = NSPopUpButton()
    private let contentNote = NSTextField(labelWithString: "")
    private let boost = NSButton(checkboxWithTitle: "HDR highlight boost (HDR stream only)", target: nil, action: nil)
    private let cleanup = NSButton(checkboxWithTitle: "Artifact clean-up", target: nil, action: nil)
    private let look = NSButton(checkboxWithTitle: "Enhanced look (depth + colour)", target: nil, action: nil)
    private let aiGrade = NSButton(checkboxWithTitle: "AI grade (real-camera colour)", target: nil, action: nil)
    private let aiStrength = NSSlider(value: 1, minValue: 0, maxValue: 1.5, target: nil, action: nil)
    private let sharpness = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let chroma = NSPopUpButton()
    private let mic = NSButton(checkboxWithTitle: "Microphone", target: nil, action: nil)
    private let hud = NSButton(checkboxWithTitle: "Performance HUD (Metal)", target: nil, action: nil)
    private let hudOpacity = NSSlider(value: 0.35, minValue: 0.1, maxValue: 1, target: nil, action: nil)
    private let hudNote = NSTextField(labelWithString: "")
    private let compare = NSButton(checkboxWithTitle: "Split screen: standard | enhanced", target: nil, action: nil)
    private let record = NSButton(title: "Start recording", target: nil, action: nil)
    private let recordNote = NSTextField(labelWithString: "Saves to Movies (R)")
    private let vibrationLevel = NSSlider(value: 0.2, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let vibrationNote = NSTextField(labelWithString: "")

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

        let noteFields = [powerNote, motionNote, recordNote, contentNote, statusNote, hudNote, vibrationNote]
        for note in noteFields {
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.maximumNumberOfLines = 2
            note.lineBreakMode = .byWordWrapping
            note.preferredMaxLayoutWidth = 222
            note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        power.target = self; power.action = #selector(powerChanged)
        upscaler.addItems(withTitles: RenderView.Upscale.allCases.map(\.rawValue))
        upscaler.target = self; upscaler.action = #selector(upscalerChanged)
        motion.addItems(withTitles: InterpolationMode.allCases.map(\.displayName))
        output.addItems(withTitles: ["Native stream", "1440p (2K)", "2160p (4K)"])
        output.target = self; output.action = #selector(outputChanged)
        present.addItems(withTitles: ["1 frame", "2 frames", "3 frames"])
        present.target = self; present.action = #selector(presentChanged)
        motion.target = self; motion.action = #selector(motionChanged)
        chroma.addItems(withTitles: RenderView.ChromaFilter.allCases.map(\.displayName))
        chroma.target = self; chroma.action = #selector(chromaChanged)
        chroma.widthAnchor.constraint(equalToConstant: 130).isActive = true
        aiStrength.target = self; aiStrength.action = #selector(strengthChanged)
        aiStrength.isContinuous = true
        aiStrength.widthAnchor.constraint(equalToConstant: 220).isActive = true
        sharpness.target = self; sharpness.action = #selector(sharpnessChanged)
        sharpness.isContinuous = true
        sharpness.widthAnchor.constraint(equalToConstant: 220).isActive = true
        record.bezelStyle = .rounded
        record.controlSize = .small
        for b in [boost, cleanup, look, aiGrade, mic, compare, record, hud] { b.target = self; b.action = #selector(toggled(_:)) }
        vibrationLevel.target = self; vibrationLevel.action = #selector(vibrationChanged)
        vibrationLevel.isContinuous = true
        vibrationLevel.widthAnchor.constraint(equalToConstant: 200).isActive = true
        hudOpacity.target = self; hudOpacity.action = #selector(hudOpacityChanged)
        hudOpacity.isContinuous = true
        hudOpacity.widthAnchor.constraint(equalToConstant: 180).isActive = true
        hudNote.font = .systemFont(ofSize: 11)
        hudNote.textColor = .secondaryLabelColor
        vibrationNote.textColor = .secondaryLabelColor

        func note(_ view: NSView) -> NSView {
            let pad = NSView()
            pad.widthAnchor.constraint(equalToConstant: 12).isActive = true
            let indented = NSStackView(views: [pad, view])
            indented.orientation = .horizontal
            indented.alignment = .top
            indented.spacing = 0
            return indented
        }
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
            row("Power", power, note(powerNote)),
            row("Upscaler", upscaler, note(statusNote)),
            row("Output", output, note(contentNote)),
            row("Present", present),
            row("Motion", motion, note(motionNote)),
            row("Picture", aiGrade, look, boost, cleanup, compare),
            row("AI strength", aiStrength),
            row("Sharpness", sharpness),
            row("Monitor", hud, hudOpacity, note(hudNote)),
            row("Colour", chroma),
            row("Audio", mic),
            row("Controller", vibrationLevel, note(vibrationNote)),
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
        let gain = (UserDefaults.standard.object(forKey: "vibration") as? NSNumber)?.floatValue ?? 0.2
        vibrationLevel.floatValue = min(max(gain, 0), 1)
        vibrationNote.stringValue = String(format: "Haptics %.0f%%", vibrationLevel.floatValue * 100)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Re-reads every setting from the renderer.
    func refresh() {
        guard let v = renderView else { return }
        power.selectedSegment = v.chosenPower.rawValue
        if v.power != v.chosenPower {
            powerNote.stringValue = "Running \(v.power.name) because of \(v.powerLimitReason)"
        } else {
            switch v.chosenPower {
            case .cool: powerNote.stringValue = "60 fps, lowest GPU work"
            case .balanced:
                powerNote.stringValue = v.interpolating && v.cadence.halfRate
                    ? "60 fps, 30→60 frame generation"
                    : "60 fps"
            case .max:
                powerNote.stringValue = v.interpolating && v.cadence.halfRate
                    ? "60 fps, \(v.interpolationMode == .fps120 ? "30→120" : "30→60") frame generation"
                    : "60 fps"
            }
        }
        output.selectItem(at: v.outputHeight == 2160 ? 2 : v.outputHeight == 1440 ? 1 : 0)
        present.selectItem(at: v.frameLatency - 1)
        let heavy4K = v.outputHeight == 2160 && v.upscale == .neuralHQ
        contentNote.stringValue = v.contentResolution + (heavy4K ? "\nHQ 4K is heavy; use MetalFX/fast" : "")
        contentNote.toolTip = "Actual game-content resolution, not the size of the letterboxed drawable"
        motion.selectItem(withTitle: v.interpolationMode.displayName)
        motion.isEnabled = FrameInterpolator.isSupported
        if !FrameInterpolator.isSupported {
            motionNote.stringValue = "Needs macOS 26"
        } else if v.interpolationMode == .off {
            motionNote.stringValue = "30 fps: lowest aiming latency"
        } else if v.power == .cool {
            motionNote.stringValue = "Not in Cool"
        } else if v.interpolationMode == .fps120 && v.power != .max {
            motionNote.stringValue = "120 fps needs Max"
        } else if v.interpTooSlow {
            motionNote.stringValue = "30 fps: frame generation too slow"
        } else if v.cadence.halfRate {
            motionNote.stringValue = "30 → \(v.interpolationMode == .fps60 ? 60 : 120) fps"
        } else {
            motionNote.stringValue = "60 fps: no extra frames"
        }
        motionNote.isHidden = false
        upscaler.selectItem(at: RenderView.Upscale.allCases.firstIndex(of: v.upscale) ?? 0)
        let running = v.activeScaler.isEmpty ? "starting" : "\(v.activeScaler) running"
        statusNote.stringValue = "\(v.streamHDR ? "HDR" : "SDR") stream · \(running)"
        statusNote.textColor = v.streamHDR ? .systemOrange : .secondaryLabelColor
        boost.state = v.highlightBoost ? .on : .off
        boost.isHidden = !v.streamHDR
        boost.isEnabled = v.streamHDR
        chroma.selectItem(withTitle: v.chromaFilter.displayName)
        cleanup.state = v.cleanup ? .on : .off
        look.state = v.enhanceLook ? .on : .off
        aiGrade.state = v.aiGrade ? .on : .off
        aiStrength.floatValue = v.aiGradeStrength
        aiStrength.isEnabled = v.aiGrade
        sharpness.floatValue = v.sharpnessValue
        sharpness.toolTip = String(format: "Sharpness %.2f", v.sharpnessValue)
        aiStrength.toolTip = String(format: "Strength %.1fx", v.aiGradeStrength)
        compare.state = v.compare ? .on : .off
        let hudOn = (UserDefaults.standard.object(forKey: "metalHUD") as? NSNumber)?.boolValue ?? true
        let opacity = (UserDefaults.standard.object(forKey: "hudOpacity") as? NSNumber)?.doubleValue ?? 0.35
        hud.state = hudOn ? .on : .off
        hudOpacity.floatValue = Float(opacity)
        hudNote.stringValue = String(format: "Opacity %.0f%% · next launch", opacity * 100)
        record.title = v.isRecording ? "Stop recording" : "Start recording"
        recordNote.stringValue = v.isRecording ? "Recording… (R to stop)" : "Saves to Movies (R)"
        if let live = micLive?() {
            mic.isEnabled = true
            mic.state = live ? .on : .off
        } else {
            mic.isEnabled = false
            mic.state = .off
        }
    }

    @objc private func powerChanged() {
        renderView?.setPower(RenderView.Power(rawValue: power.selectedSegment) ?? .balanced)
        done()
    }
    @objc private func upscalerChanged() {
        let all = RenderView.Upscale.allCases
        let i = upscaler.indexOfSelectedItem
        guard i >= 0, i < all.count else { return }
        renderView?.setUpscale(all[i])
        done()
    }
    @objc private func presentChanged() {
        renderView?.setFrameLatency(present.indexOfSelectedItem + 1)
        done()
    }
    @objc private func outputChanged() {
        let values = [0, 1440, 2160]
        let i = output.indexOfSelectedItem
        if i >= 0, i < values.count { renderView?.setOutputHeight(values[i]) }
        done()
    }
    @objc private func motionChanged() {
        let all = InterpolationMode.allCases
        let i = motion.indexOfSelectedItem
        if i >= 0, i < all.count { renderView?.setInterpolation(all[i]) }
        done()
    }
    @objc private func chromaChanged() {
        let all = RenderView.ChromaFilter.allCases
        let i = chroma.indexOfSelectedItem
        if i >= 0, i < all.count { renderView?.setChromaFilter(all[i]) }
        done()
    }
    @objc private func toggled(_ b: NSButton) {
        guard let v = renderView else { return }
        switch b {
        case boost: v.setHighlightBoost(b.state == .on)
        case cleanup: v.setCleanup(b.state == .on)
        case look: v.setEnhancedLook(b.state == .on)
        case aiGrade: v.setAIGrade(b.state == .on)
        case mic: toggleMic?()
        case compare: v.setCompare(b.state == .on)
        case hud:
            let on = b.state == .on
            UserDefaults.standard.set(on, forKey: "metalHUD")
            setenv("MTL_HUD_ENABLED", on ? "1" : "0", 1)
            hudNote.stringValue = "HUD \(on ? "on" : "off") · restart to apply"
        case record: v.toggleRecording()
        default: break
        }
        done()
    }
    @objc private func hudOpacityChanged() {
        let value = min(max(hudOpacity.floatValue, 0.1), 1)
        UserDefaults.standard.set(Double(value), forKey: "hudOpacity")
        setenv("MTL_HUD_OPACITY", String(format: "%.2f", value), 1)
        hudNote.stringValue = String(format: "Opacity %.0f%% · restart to apply", Double(value) * 100)
    }
    @objc private func strengthChanged() { renderView?.setAIGradeStrength(aiStrength.floatValue) }
    @objc private func sharpnessChanged() { renderView?.setSharpness(sharpness.floatValue) }
    @objc private func vibrationChanged() {
        UserDefaults.standard.set(vibrationLevel.floatValue, forKey: "vibration")
        vibrationNote.stringValue = String(format: "Haptics %.0f%%", vibrationLevel.floatValue * 100)
    }
    @objc private func hide() { renderView?.onToggleSettings?() }

    /// After a click, keys go back to the game.
    private func done() {
        refresh()
        if let v = renderView { window?.makeFirstResponder(v) }
    }
}

/// A small readout of the resolution the game is actually rendered at. The drawable is larger
/// because it includes letterbox bars; this deliberately reports the picture, not the layer.
private final class ContentBadge: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        layer?.cornerRadius = 5
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: NSSize {
        let size = label.intrinsicContentSize
        return NSSize(width: size.width + 16, height: size.height + 6)
    }
}

/// Window content: the video, with the settings panel and a resolution readout over it.
final class VideoContainer: NSView {
    let video: RenderView
    let settings: SettingsPanel
    private let contentBadge = ContentBadge()

    init(video: RenderView) {
        self.video = video
        settings = SettingsPanel(renderView: video)
        super.init(frame: .zero)
        // The video view hosts its own Metal layer, so the panel is a sibling above it, not a child.
        video.autoresizingMask = [.width, .height]
        addSubview(video)
        settings.translatesAutoresizingMaskIntoConstraints = false
        settings.isHidden = true
        addSubview(settings)
        contentBadge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentBadge)
        NSLayoutConstraint.activate([
            settings.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            settings.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            contentBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            contentBadge.topAnchor.constraint(equalTo: topAnchor, constant: 16),
        ])
        video.onSettingsChanged = { [weak self] in
            self?.settings.refresh()
            self?.updateContentBadge()
        }
        video.onToggleSettings = { [weak self] in self?.toggleSettings() }
        updateContentBadge()
    }

    private func updateContentBadge() {
        contentBadge.isHidden = video.contentSize.0 == 0
        contentBadge.text = "Content \(video.contentResolution)"
    }

    required init?(coder: NSCoder) { fatalError() }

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
