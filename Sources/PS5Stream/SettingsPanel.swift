// The whole settings surface: native stream readout, output resolution, restoration mode,
// latency, the in-app performance HUD, audio/microphone and controller vibration.

import AppKit
import FramePlanning

final class SettingsPanel: NSVisualEffectView {
    private weak var renderView: RenderView?
    var micLive: (() -> Bool?)?
    var toggleMic: (() -> Void)?
    var audioVolume: (() -> Float?)?
    var setAudioVolume: ((Float) -> Void)?

    private let restoration = NSPopUpButton(frame: .zero, pullsDown: false)
    private let hud = NSButton(checkboxWithTitle: "Performance HUD", target: nil, action: nil)
    private let hudOpacity = NSSlider(value: 0.45, minValue: 0.1, maxValue: 1, target: nil, action: nil)
    private let hudNote = NSTextField(labelWithString: "")
    private let volume = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let volumeNote = NSTextField(labelWithString: "")
    private let mic = NSButton(checkboxWithTitle: "Microphone", target: nil, action: nil)
    private let vibration = NSSlider(value: 0.2, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let vibrationNote = NSTextField(labelWithString: "")
    private let mode = NSPopUpButton(frame: .zero, pullsDown: false)
    private let modeNote = NSTextField(labelWithString: "")
    private let stream = NSTextField(labelWithString: "1080p60 · SDR")
    private let outputResolution = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sharpness = NSSlider(value: 0.50, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let sharpnessNote = NSTextField(labelWithString: "")
    private let casStrength = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let casStrengthNote = NSTextField(labelWithString: "")
    private var casStrengthRow: NSView?
    private let reset = NSButton(title: "Reset to defaults", target: nil, action: nil)
    private var sharpnessRow: NSView?
    private var trackingMenus = Set<ObjectIdentifier>()
    private var menuObservers: [NSObjectProtocol] = []

    init(renderView: RenderView) {
        self.renderView = renderView
        super.init(frame: .zero)
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification,
                               object: nil, queue: .main) { [weak self] notification in
                guard let self, let menu = notification.object as? NSMenu else { return }
                self.trackingMenus.insert(ObjectIdentifier(menu))
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification,
                               object: nil, queue: .main) { [weak self] notification in
                guard let self, let menu = notification.object as? NSMenu else { return }
                self.trackingMenus.remove(ObjectIdentifier(menu))
                if self.trackingMenus.isEmpty { self.refresh() }
            },
        ]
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

        for note in [hudNote, volumeNote, vibrationNote, modeNote, sharpnessNote, casStrengthNote] {
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.maximumNumberOfLines = 2
            note.lineBreakMode = .byWordWrapping
            note.preferredMaxLayoutWidth = 222
            note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        stream.textColor = .secondaryLabelColor
        stream.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        outputResolution.addItems(withTitles: OutputResolution.allCases.map(\.label))
        outputResolution.target = self
        outputResolution.action = #selector(outputResolutionChanged)
        mode.addItems(withTitles: StreamMode.allCases.map(\.label))
        mode.target = self
        mode.action = #selector(modeChanged)
        restoration.addItems(withTitles: RestorationMode.displayCases.map(\.label))
        restoration.target = self
        restoration.action = #selector(restorationChanged)

        sharpness.target = self
        sharpness.action = #selector(sharpnessChanged)
        sharpness.isContinuous = true
        casStrength.target = self
        casStrength.action = #selector(casStrengthChanged)
        casStrength.isContinuous = true
        casStrength.widthAnchor.constraint(equalToConstant: 200).isActive = true
        sharpness.widthAnchor.constraint(equalToConstant: 200).isActive = true

        reset.bezelStyle = .rounded
        reset.controlSize = .small
        reset.target = self
        reset.action = #selector(resetToDefaults)

        hud.target = self; hud.action = #selector(toggled(_:))
        mic.target = self; mic.action = #selector(toggled(_:))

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

        let sharpnessRow = row("Sharpness", sharpness, sharpnessNote)
        self.sharpnessRow = sharpnessRow
        let casStrengthRow = row("Crispness", casStrength, casStrengthNote)
        self.casStrengthRow = casStrengthRow
        let stack = NSStackView(views: [
            header,
            row("Stream", stream),
            row("Restoration", restoration),
            row("Mode", mode, modeNote),
            row("Resolution", outputResolution),
            sharpnessRow,
            casStrengthRow,
            row("Monitor", hud, hudOpacity, hudNote),
            row("Audio", volume, volumeNote, mic),
            row("Controller", vibration, vibrationNote),
            row("Reset", reset),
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
        if let index = RestorationMode.displayCases.firstIndex(of: v.restorationMode) {
            setPopupSelection(restoration, index: index)
        }

        hud.state = v.hudEnabled ? .on : .off
        hudOpacity.floatValue = Float(v.hudOpacity)
        hudNote.stringValue = String(format: "Opacity %.0f%% · applies live", v.hudOpacity * 100)
        if let index = StreamMode.allCases.firstIndex(of: v.streamMode) {
            setPopupSelection(mode, index: index)
        }
        modeNote.stringValue = v.streamMode.note
        if let index = OutputResolution.allCases.firstIndex(of: v.outputResolution) {
            setPopupSelection(outputResolution, index: index)
        }
        sharpness.floatValue = Float(v.sharpness)
        sharpnessRow?.isHidden = v.outputResolution == .native
        sharpnessNote.stringValue = String(format: "Luma RCAS %.2f · Clear", v.sharpness)
        casStrength.floatValue = Float(v.clampedCasStrength)
        let casVisible = v.outputResolution == .native && v.restorationMode == .classic
        casStrengthRow?.isHidden = !casVisible
        casStrengthNote.stringValue = v.clampedCasNote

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

        let gain = (UserDefaults.standard.object(forKey: "vibration") as? NSNumber)?.floatValue ?? Float(SettingsDefaults.vibration)
        vibration.floatValue = min(max(gain, 0), 1)
        vibrationNote.stringValue = String(format: "Haptics %.0f%%", vibration.floatValue * 100)
    }

    @objc private func outputResolutionChanged() {
        let index = min(max(outputResolution.indexOfSelectedItem, 0), OutputResolution.allCases.count - 1)
        renderView?.setOutputResolution(OutputResolution.allCases[index])
        done()
    }

    @objc private func modeChanged() {
        let index = min(max(mode.indexOfSelectedItem, 0), StreamMode.allCases.count - 1)
        renderView?.setStreamMode(StreamMode.allCases[index])
        done()
    }

    @objc private func restorationChanged() {
        let modes = RestorationMode.displayCases
        let index = min(max(restoration.indexOfSelectedItem, 0), modes.count - 1)
        guard RestorationMode.publicCases.contains(modes[index]) else { return }
        renderView?.setRestorationMode(modes[index])
        done()
    }

    @objc private func sharpnessChanged() {
        renderView?.setSharpness(Double(sharpness.floatValue))
        sharpnessNote.stringValue = String(format: "Luma RCAS %.2f · Clear", sharpness.floatValue)
    }

    @objc private func casStrengthChanged() {
        renderView?.setClampedCasStrength(Double(casStrength.floatValue))
        casStrengthNote.stringValue = renderView?.clampedCasNote ?? ""
    }

    @objc private func resetToDefaults() {
        renderView?.resetSettings()
        setAudioVolume?(SettingsDefaults.audioVolume)
        UserDefaults.standard.set(SettingsDefaults.vibration, forKey: "vibration")
        done()
    }

    @objc private func toggled(_ b: NSButton) {
        guard let v = renderView else { return }
        switch b {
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

    /// Never mutate a popup while its menu is tracking: AppKit can leave the old and new
    /// items checked. Closing the menu refreshes once and applies the desired selection.
    private func setPopupSelection(_ popup: NSPopUpButton, index: Int) {
        guard trackingMenus.isEmpty else { return }
        if popup.indexOfSelectedItem != index {
            popup.selectItem(at: index)
        }
        normalizePopup(popup)
    }

    /// Exactly one checked item, even if AppKit left a stale duplicate checkmark.
    private func normalizePopup(_ popup: NSPopUpButton) {
        let selected = popup.indexOfSelectedItem
        for (offset, item) in popup.itemArray.enumerated() {
            let wanted: NSControl.StateValue = offset == selected ? .on : .off
            if item.state != wanted { item.state = wanted }
        }
    }

    @objc private func hide() { renderView?.onToggleSettings?() }

    private func done() {
        if let v = renderView { window?.makeFirstResponder(v) }
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    deinit {
        for observer in menuObservers { NotificationCenter.default.removeObserver(observer) }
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
