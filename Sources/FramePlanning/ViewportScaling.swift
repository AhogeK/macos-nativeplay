import Foundation

/// Aspect-mode labels shown in settings and telemetry.
public enum ScalingMode: String, CaseIterable, Sendable {
    case fit
    case zoom
    case stretch

    public var label: String {
        switch self {
        case .fit: return "Fit"
        case .zoom: return "Zoom"
        case .stretch: return "Stretch"
        }
    }
}

/// Integer pixel rectangle in drawable space, with origin at the top-left.
public struct ViewportRect: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Pure geometry for one source frame and one window backing size. No AppKit or Metal types.
public struct ViewportScaling: Equatable, Sendable {
    public let mode: ScalingMode
    public let sourceWidth: Int
    public let sourceHeight: Int
    public let drawableWidth: Int
    public let drawableHeight: Int
    public let contentRect: ViewportRect
    public let uvScaleX: Double
    public let uvScaleY: Double
    public let uvOffsetY: Double
    public let uvOffsetX: Double
    public let usesEwaUpscaling: Bool
    public let casStrengthScale: Double

    public init(sourceWidth: Int, sourceHeight: Int,
                boundsWidth: Double, boundsHeight: Double, backingScale: Double,
                maxTextureDimension: Int, mode: ScalingMode) {
        let srcW = max(1, sourceWidth)
        let srcH = max(1, sourceHeight)
        let backing = max(1, backingScale)
        let rawWidth = max(1, boundsWidth * backing)
        let rawHeight = max(1, boundsHeight * backing)
        let limit = Double(max(1, maxTextureDimension))
        let aspectClamp = min(1, limit / max(rawWidth, rawHeight))
        let dstW = max(1, Int((rawWidth * aspectClamp).rounded()))
        let dstH = max(1, Int((rawHeight * aspectClamp).rounded()))

        let sourceAspect = Double(srcW) / Double(srcH)
        let drawableAspect = Double(dstW) / Double(dstH)
        let rect: ViewportRect
        var scaleX = 1.0
        var scaleY = 1.0
        var offsetX = 0.0
        var offsetY = 0.0

        switch mode {
        case .fit:
            var width = dstW
            var height = dstH
            if sourceAspect > drawableAspect {
                height = min(dstH, max(1, Int((Double(dstW) / sourceAspect).rounded())))
            } else {
                width = min(dstW, max(1, Int((Double(dstH) * sourceAspect).rounded())))
            }
            rect = ViewportRect(x: (dstW - width) / 2, y: (dstH - height) / 2,
                                width: width, height: height)
        case .zoom:
            rect = ViewportRect(x: 0, y: 0, width: dstW, height: dstH)
            if sourceAspect > drawableAspect {
                let visibleWidth = Double(srcH) * drawableAspect
                scaleX = min(1, visibleWidth / Double(srcW))
                offsetX = (1 - scaleX) / 2
            } else {
                let visibleHeight = Double(srcW) / drawableAspect
                scaleY = min(1, visibleHeight / Double(srcH))
                offsetY = (1 - scaleY) / 2
            }
        case .stretch:
            rect = ViewportRect(x: 0, y: 0, width: dstW, height: dstH)
        }

        self.mode = mode
        self.sourceWidth = srcW
        self.sourceHeight = srcH
        self.drawableWidth = dstW
        self.drawableHeight = dstH
        self.contentRect = rect
        self.uvScaleX = scaleX
        self.uvScaleY = scaleY
        self.uvOffsetX = offsetX
        self.uvOffsetY = offsetY
        let effectiveWidth = Double(srcW) * scaleX
        let effectiveHeight = Double(srcH) * scaleY
        let downscaled = Double(rect.width) < effectiveWidth
            || Double(rect.height) < effectiveHeight
        self.usesEwaUpscaling = !downscaled
        self.casStrengthScale = downscaled ? 0 : 1
    }
}
