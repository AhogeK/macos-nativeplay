import Testing
@testable import FramePlanning

/// Pure-state simulation of fixed 60→120 drops: still scene, active motion,
/// an FEC-style source gap, motion resuming, and a burst of soft VT deadline misses.
/// It drives the real FrameGenerationPlan, FramePairScheduler and GenerationCooldown types.
struct FrameGenerationDropSimulationTests {
    private struct PendingPair {
        let id: UInt64
        let realAt: Double
        let deadlineAt: Double
        let callbackAt: Double
        var deadlineFired = false
    }

    @Test func stillToMotionGapAndLateBurstNeverStopRealFrames() {
        var planner = FrameGenerationPlan()
        var scheduler = FramePairScheduler()
        var cooldown = GenerationCooldown()
        var nextID: UInt64 = 1
        var pending: PendingPair?
        var realEmissions: [Double] = []
        var allEmissions: [Double] = []
        var generated = 0
        var softLateDrops = 0

        func emitReal(_ t: Double) {
            realEmissions.append(t)
            allEmissions.append(t)
        }

        let sourceInterval = 1000.0 / 60.0
        var nextSourceAt = 0.0
        var t = 0.0
        while t < 4000.0 {
            if var pair = pending {
                if pair.callbackAt <= pair.deadlineAt, t >= pair.callbackAt {
                    if scheduler.complete(pair.id) == .emitPair {
                        generated += 1
                        emitReal(pair.realAt)
                        allEmissions.append(pair.realAt + sourceInterval / 2000)
                    }
                    pending = nil
                } else if t >= pair.deadlineAt, !pair.deadlineFired {
                    if scheduler.expire(pair.id) == .releaseReal {
                        emitReal(pair.realAt)
                        softLateDrops += 1
                    }
                    pair.deadlineFired = true
                    pending = pair
                } else if pair.deadlineFired, t >= pair.callbackAt {
                    _ = scheduler.complete(pair.id)  // discard the late generated frame
                    pending = nil
                }
            }

            if t >= nextSourceAt {
                nextSourceAt += sourceInterval
                let stillScene = t < 1000 || (t >= 2000 && t < 2500)
                let sourceGap = t >= 2500 && t < 3000
                if !sourceGap {
                    let isRepeat = Int((t / sourceInterval).rounded()) % 2 == 1
                    let canGenerate = cooldown.allowsGeneration(at: t / 1000) && pending == nil
                    let decision = planner.decide(
                        repeatFrame: isRepeat, stillScene: stillScene,
                        mode: .fps120, canGenerate: canGenerate)

                    switch decision {
                    case .drop:
                        break
                    case .real:
                        emitReal(t / 1000)
                    case .duplicate:
                        emitReal(t / 1000)
                        allEmissions.append(t / 1000 + sourceInterval / 2000)
                    case .generated:
                        let id = nextID
                        nextID += 1
                        if scheduler.begin(id) == .hold {
                            // Alternating 18/22 ms callbacks with a 20 ms deadline; the
                            // 22 ms result is discarded after the real frame was released.
                            let callbackDelay = id % 2 == 0 ? 22.0 : 18.0
                            pending = PendingPair(id: id, realAt: t / 1000,
                                                  deadlineAt: t + 20,
                                                  callbackAt: t + callbackDelay)
                        } else {
                            emitReal(t / 1000)
                        }
                    }
                }

                // FEC recovery clears endpoints/planner but keeps session and explicit mode.
                if t >= 3000, t < 3000 + sourceInterval {
                    planner.reset()
                    cooldown.reset()
                    if let pair = pending {
                        _ = scheduler.invalidate()
                        emitReal(pair.realAt)
                        pending = nil
                        scheduler.abandon(pair.id)
                    }
                }
            }
            t += 1
        }
        // Before the deliberate hard-failure check, the simulated soft-late burst must not have
        // stopped generation at all.
        #expect(cooldown.allowsGeneration(at: 3.999))

        cooldown.hardFailure(at: 4, seconds: 2)
        #expect(!cooldown.allowsGeneration(at: 5))
        cooldown.observeArrival(6.1, interval: 1.0 / 60)
        cooldown.observeArrival(6.12, interval: 1.0 / 60)
        #expect(cooldown.allowsGeneration(at: 6.12))
        let reals = realEmissions.sorted()
        let all = allEmissions.sorted()
        let realGaps = zip(reals, reals.dropFirst()).map { $1 - $0 }
        let allGaps = zip(all, all.dropFirst()).map { $1 - $0 }

        #expect(realEmissions.count > 100)
        #expect(generated > 0)
        #expect(softLateDrops > 0)
        #expect((realGaps.max() ?? 0) < 0.6)
        #expect((allGaps.max() ?? 0) < 0.6)
    }
}
