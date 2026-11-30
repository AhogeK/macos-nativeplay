// Rich in-app performance overlay. Apple's Metal HUD is launch-scoped, so this
// replaces it with a fully dynamic panel fed by the renderer's own telemetry.

import AppKit

struct HUDMetrics {
    var chip: String
    var resolution: String
    var refreshHz: Int
    var fps: Double
    var gpuMs: Double
    var gpuPercent: Double?
    var latencyP50: Double
    var latencyP95: Double
    var cpuPercent: Double
    var memoryMB: Double
    var systemFreeMB: Double
    var swapUsedMB: Double
    var frameMs: Double
    var frameTimes: [Double]
    var frameGen: String = "—"
    var superRes: String = "—"
    var latencyMode: String = "VSync"
    var hdr: Bool = false
    var upscale: String = "Off"
    var frameGeneration: Bool = false
    var sourceFPS: Double = 0
    var fiMs: Double = 0
}

final class HUDView: NSView {
    private let chip = NSTextField(labelWithString: "")
    private let stream = NSTextField(labelWithString: "")
    private let display = NSTextField(labelWithString: "")
    private let fps = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let memory = NSTextField(labelWithString: "")
    private let frameLine = NSTextField(labelWithString: "")
    private let upscaleLine = NSTextField(labelWithString: "")
    private let future = NSTextField(labelWithString: "")
    private let graph = FrameGraphView(frame: .zero)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        layer?.cornerRadius = 8
        layer?.masksToBounds = true

        for label in [chip, stream, display, fps, detail, memory, frameLine, upscaleLine, future] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            label.textColor = .white
            label.lineBreakMode = .byClipping
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        chip.font = .systemFont(ofSize: 11, weight: .semibold)
        chip.textColor = NSColor(calibratedWhite: 0.72, alpha: 1)
        stream.textColor = NSColor(calibratedWhite: 0.72, alpha: 1)
        display.textColor = NSColor(calibratedWhite: 0.72, alpha: 1)
        future.textColor = NSColor(calibratedWhite: 0.55, alpha: 1)
        upscaleLine.textColor = .systemGreen
        upscaleLine.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

        let top = NSStackView(views: [chip, NSView(), stream])
        top.orientation = .horizontal
        top.spacing = 8
        let displayRow = NSStackView(views: [fps, NSView(), display])
        displayRow.orientation = .horizontal
        displayRow.spacing = 8
        let stack = NSStackView(views: [top, displayRow, detail, memory, frameLine, upscaleLine, future, graph])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        graph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            widthAnchor.constraint(equalToConstant: 364),
            graph.widthAnchor.constraint(equalTo: stack.widthAnchor),
            graph.heightAnchor.constraint(equalToConstant: 38),
        ])
        self.fps.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ metrics: HUDMetrics) {
        chip.stringValue = metrics.chip
        let cadence = metrics.frameGeneration
            ? String(format: "%.0f → %.0f FPS", metrics.sourceFPS, metrics.fps)
            : String(format: "%.0f FPS", metrics.fps)
        stream.stringValue = "Stream \(metrics.resolution) · \(metrics.hdr ? "HDR10" : "SDR") · \(cadence)"
        fps.stringValue = String(format: "%.2f FPS", metrics.fps)
        display.stringValue = "Display \(metrics.refreshHz) Hz"
        let gpu = metrics.gpuPercent.map {
            String(format: "GPU %.2f ms · %.0f%%", metrics.gpuMs, $0)
        } ?? String(format: "GPU %.2f ms · —", metrics.gpuMs)
        let fi = metrics.fiMs > 0 ? String(format: " · FI %.1f ms", metrics.fiMs) : ""
        detail.stringValue = String(format: "%@ · CPU %.0f%%", gpu, metrics.cpuPercent) + fi
        memory.stringValue = String(format: "MEM %.0f MB · SYS %.1f GB free · SWAP %.1f GB",
                                    metrics.memoryMB, metrics.systemFreeMB / 1024,
                                    metrics.swapUsedMB / 1024)
        let latency = metrics.latencyP50 > 0
            ? String(format: "%.0f/%.0f", metrics.latencyP50, metrics.latencyP95)
            : "—/—"
        frameLine.stringValue = String(format: "Frame %.1f ms · Latency (Dec→Screen) P50/P95 %@ ms",
                                       metrics.frameMs, latency)
        future.stringValue = metrics.latencyMode
        upscaleLine.stringValue = "Upscale  \(metrics.upscale)"
        graph.values = metrics.frameTimes
    }

    func apply(enabled: Bool, opacity: Double) {
        isHidden = !enabled
        alphaValue = min(max(opacity, 0.1), 1)
    }
}

private final class FrameGraphView: NSView {
    var values: [Double] = [] {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()
        let maxValue = max(33.4, values.max() ?? 33.4)
        let inset: CGFloat = 1
        let w = bounds.width - inset * 2
        let h = bounds.height - inset * 2
        guard w > 2, h > 2 else { return }

        // 16.7 ms reference line.
        NSColor(calibratedWhite: 1, alpha: 0.18).setStroke()
        let ref = NSBezierPath()
        ref.move(to: NSPoint(x: inset, y: inset + h * (1 - 16.7 / maxValue)))
        ref.line(to: NSPoint(x: inset + w, y: inset + h * (1 - 16.7 / maxValue)))
        ref.lineWidth = 1
        ref.stroke()

        guard values.count >= 2 else { return }
        let path = NSBezierPath()
        for (i, value) in values.enumerated() {
            let x = inset + w * CGFloat(i) / CGFloat(values.count - 1)
            let y = inset + h * (1 - CGFloat(min(max(value, 0), maxValue)) / maxValue)
            if i == 0 { path.move(to: NSPoint(x: x, y: y)) }
            else { path.line(to: NSPoint(x: x, y: y)) }
        }
        NSColor.systemGreen.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }
}
