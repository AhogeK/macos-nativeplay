enum MemoryGuard {
    static let ownLimitMB: Double = 1_200
    static let systemFreeLimitMB: Double = 256
    static let swapDeltaLimitMB: Double = 2_048
    static let swapAbsoluteLimitMB: Double = 12_288
    static let swapAbsoluteDeltaFloorMB: Double = 512

    static func shouldStop(ownMB: Double, systemFreeMB: Double, swapUsedMB: Double,
                           baselineSwapMB: Double?) -> Bool {
        if ownMB >= ownLimitMB { return true }
        if let baselineSwapMB {
            let delta = swapUsedMB - baselineSwapMB
            if delta >= swapDeltaLimitMB { return true }
            if swapUsedMB >= swapAbsoluteLimitMB, delta >= swapAbsoluteDeltaFloorMB { return true }
        }
        // A failed sample reports zero; never treat "unknown" as critical.
        if systemFreeMB > 0, systemFreeMB < systemFreeLimitMB { return true }
        return false
    }
}
