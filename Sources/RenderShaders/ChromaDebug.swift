import Foundation

public struct ChromaDebugConfig: Equatable {
    public var neutralChroma: Bool
    public var shiftOverride: Float?

    public init(neutralChroma: Bool = false, shiftOverride: Float? = nil) {
        self.neutralChroma = neutralChroma
        self.shiftOverride = shiftOverride
    }

    public static func fromEnvironment(_ environment: [String: String]) -> ChromaDebugConfig {
        let neutralValue = environment["PS5STREAM_DEBUG_NEUTRAL_CHROMA"]?.lowercased()
        let neutralChroma = neutralValue == "1" || neutralValue == "true" || neutralValue == "yes"
        let shiftOverride = environment["PS5STREAM_DEBUG_CHROMA_SHIFT"]
            .flatMap(Float.init)
            .flatMap { value in
                value.isFinite && value >= -1 && value <= 1 ? value : nil
            }
        return ChromaDebugConfig(neutralChroma: neutralChroma, shiftOverride: shiftOverride)
    }

    public func shift(for chromaLocation: String?, leftLocation: String) -> Float {
        if let shiftOverride { return shiftOverride }
        return chromaLocation == leftLocation ? 0.25 : 0
    }
}
