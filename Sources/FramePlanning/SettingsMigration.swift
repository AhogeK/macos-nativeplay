import Foundation

public enum SettingsMigration {
    public static func outputResolution(from values: [String: Any]) -> OutputResolution {
        if values.keys.contains("outputResolution") {
            guard let raw = values["outputResolution"] as? String,
                  let stored = OutputResolution(rawValue: raw)
            else { return SettingsDefaults.outputResolution }
            return stored
        }


        let mode = values["upscalingMode"] as? String
        let target = values["targetResolution"] as? String

        switch mode {
        case "off":
            return .native
        case "crisp":
            return .p2160
        case "clear":
            return target == "p1440" ? .p1440 : .p2160
        default:
            return SettingsDefaults.outputResolution
        }
    }

    public static func sharpness(from values: [String: Any]) -> Double {
        if values.keys.contains("upscaleSharpness") {
            guard let stored = finiteDouble(values["upscaleSharpness"])
            else { return SettingsDefaults.sharpness }
            return min(max(stored, 0), 1)
        }

        if let old = finiteDouble(values["rcasSharpness"]) {
            return min(max(old, 0), 1)
        }
        return SettingsDefaults.sharpness
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let value else { return nil }
        let candidate: Double?
        switch value {
        case let number as Double:
            candidate = number
        case let number as Int:
            candidate = Double(number)
        case let number as NSNumber:
            candidate = number.doubleValue
        default:
            return nil
        }
        guard let candidate, candidate.isFinite else { return nil }
        return candidate
    }
}
