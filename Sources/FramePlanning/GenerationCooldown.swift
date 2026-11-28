/// Short-window late-result policy for frame generation.
///
/// Two consecutive late results are a real stall; three within two seconds are a persistent
/// problem. Sparse lates over a long session are not: stopping generation for them would make a
/// mostly smooth stream oscillate between 60 and 30 fps. After cooldown expires, require two
/// normal source arrivals before allowing another VT request.
public struct GenerationCooldown: Equatable, Sendable {
    public private(set) var until: Double = 0
    public private(set) var recoveryStreak = 0

    private var consecutive = 0
    private var lateSamples: [Double] = []

    public init() {}

    public mutating func reset() {
        until = 0
        recoveryStreak = 0
        consecutive = 0
        lateSamples.removeAll(keepingCapacity: true)
    }

    /// Clears the consecutive-late streak after a VT result completed before its deadline.
    /// Arrival timestamps alone cannot distinguish a healthy frame from a still-pending one.
    public mutating func noteSuccess() {
        consecutive = 0
    }
    public mutating func observeArrival(_ now: Double, interval: Double) {
        guard until > 0 else { return }
        if now < until {
            recoveryStreak = 0
            return
        }
        // A normal 30 fps game arrives as 60 fps picture pairs (~16.7 ms). Allow Wi-Fi bursts
        // and mild jitter, but not a stream that is still stalled.
        if interval >= 0.008 && interval <= 0.05 {
            recoveryStreak += 1
        } else {
            recoveryStreak = 0
        }
        if recoveryStreak >= 2 {
            reset()
        }
    }

    /// Returns true when this late result starts a cooldown.
    public mutating func markLate(_ now: Double) -> Bool {
        consecutive += 1
        lateSamples.append(now)
        lateSamples.removeAll { now - $0 > 2 }
        guard consecutive >= 2 || lateSamples.count >= 3 else { return false }
        consecutive = 0
        lateSamples.removeAll(keepingCapacity: true)
        until = now + 1.5
        recoveryStreak = 0
        return true
    }

    public func allowsGeneration(at now: Double) -> Bool {
        now >= until && (until == 0 || recoveryStreak >= 2)
    }
}
