import FramePlanning
import QuartzCore
import Metal

/// A fixed-size ring of output-sized textures. Pre-rendering borrows a slot, renders into it, and
/// hands it to the presenter; the presenter returns it after the blit completes.
final class ReadyTexturePool {
    struct Slot {
        let ring: ReadySlotRing.Slot
        let texture: MTLTexture
    }

    private let device: MTLDevice
    private let lock = NSLock()
    private var ring: ReadySlotRing
    private var textures: [MTLTexture] = []
    private var width = 0
    private var height = 0
    private var format: MTLPixelFormat = .rgba16Float
    private var lifecycle: [SlotLifecycle] = []

    init(device: MTLDevice, capacity: Int = 3) {
        self.device = device
        self.ring = ReadySlotRing(capacity: capacity)
        self.lifecycle = (0..<capacity).map { _ in SlotLifecycle(now: CACurrentMediaTime()) }
    }

    /// Rebuilds the textures when the drawable geometry or format changes. Outstanding slots from
    /// the previous generation become invalid; frames still holding them can be returned safely.
    @discardableResult
    func ensure(width: Int, height: Int, format: MTLPixelFormat) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard width > 0, height > 0 else { return false }
        if width == self.width, height == self.height, format == self.format, !textures.isEmpty {
            return true
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead, .shaderWrite]
        desc.storageMode = .private
        var fresh: [MTLTexture] = []
        fresh.reserveCapacity(ring.capacity)
        for _ in 0..<ring.capacity {
            guard let texture = device.makeTexture(descriptor: desc) else { return false }
            fresh.append(texture)
        }
        textures = fresh
        self.width = width
        self.height = height
        self.format = format
        ring.rebuild()
        lifecycle = (0..<ring.capacity).map { _ in SlotLifecycle(now: CACurrentMediaTime()) }
        return true
    }

    func borrow() -> Slot? {
        lock.lock()
        defer { lock.unlock() }
        guard let slot = ring.borrow(), textures.indices.contains(slot.index) else { return nil }
        lifecycle[slot.index].transition(to: .borrowedByPreRender, now: CACurrentMediaTime())
        return Slot(ring: slot, texture: textures[slot.index])
    }

    func giveBack(_ slot: Slot) {
        lock.lock()
        defer { lock.unlock() }
        guard ring.giveBack(slot.ring), lifecycle.indices.contains(slot.ring.index) else { return }
        lifecycle[slot.ring.index].transition(to: .available, now: CACurrentMediaTime())
    }
    func markInFlightPreRender(_ slot: Slot) {
        transition(slot, to: .inFlightPreRenderGPU)
    }
    func markReadyForPresent(_ slot: Slot) {
        transition(slot, to: .readyForPresent)
    }
    func markBorrowedByPresent(_ slot: Slot) {
        transition(slot, to: .borrowedByPresent)
    }
    func markInFlightPresent(_ slot: Slot) {
        transition(slot, to: .inFlightPresentGPU)
    }
    func diagnostics() -> String {
        lock.lock()
        defer { lock.unlock() }
        let now = CACurrentMediaTime()
        return lifecycle.map { "\($0.phase.rawValue):\($0.heldMs(now: now))" }.joined(separator: ",")
    }

    private func transition(_ slot: Slot, to phase: SlotLifecycle.Phase) {
        lock.lock()
        guard slot.ring.generation == ring.generation,
              lifecycle.indices.contains(slot.ring.index) else { lock.unlock(); return }
        lifecycle[slot.ring.index].transition(to: phase, now: CACurrentMediaTime())
        lock.unlock()
    }

    var available: Int {
        lock.lock()
        defer { lock.unlock() }
        return ring.available
    }

    var size: (width: Int, height: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (width, height)
    }
}
