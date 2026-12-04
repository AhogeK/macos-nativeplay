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

    public static func clampedCasStrength(from values: [String: Any]) -> Double {
        guard values.keys.contains("clampedCasStrength"),
              let stored = finiteDouble(values["clampedCasStrength"])
        else { return SettingsDefaults.clampedCasStrength }
        return ClampedCasLevel(strength: stored).strength
    }

    public static func clampedCasLastStrength(from values: [String: Any]) -> Double {
        if values.keys.contains("clampedCasLastStrength"),
           let stored = finiteDouble(values["clampedCasLastStrength"]),
           stored > SettingsDefaults.clampedCasStrength {
            return ClampedCasLevel(strength: min(stored, 1)).strength
        }
        if let active = finiteDouble(values["clampedCasStrength"]),
           active > SettingsDefaults.clampedCasStrength {
            return ClampedCasLevel(strength: active).strength
        }
        return SettingsDefaults.clampedCasLastStrength
    }

    public static func streamMode(from values: [String: Any]) -> StreamMode {
        StreamMode(lowLatency: boolValue(values["lowLatency"]),
                   frameGeneration: boolValue(values["frameGeneration"]))
    }

    public static func restorationMode(from values: [String: Any]) -> RestorationMode {
        if values.keys.contains("restorationMode") {
            guard let raw = values["restorationMode"] as? String,
                  let stored = RestorationMode(rawValue: raw),
                  RestorationMode.publicCases.contains(stored)
            else { return .off }
            return stored
        }
        if values.keys.contains("cleanup") {
            return boolValue(values["cleanup"]) ? .classic : .off
        }
        return .off
    }

    private static func boolValue(_ value: Any?) -> Bool {
        if let value = value as? Bool { return value }
        if let number = value as? NSNumber { return number.boolValue }
        return false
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
