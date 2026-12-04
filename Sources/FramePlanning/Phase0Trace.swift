import Foundation

public enum Phase0TraceKind: String, Codable, Sendable, Equatable {
    case real
    case generated
}

public enum Phase0TraceFormat: String, Codable, Sendable, Equatable {
    case sdr420v
    case hdrProxy
}

public struct Phase0TraceRecord: Codable, Sendable, Equatable {
    public let token: UInt64
    public let kind: Phase0TraceKind
    public let mode: String
    public let format: Phase0TraceFormat
    public let presentValid: Bool
    public let receivedAt: Double
    public let decodedAt: Double
    public let enqueuedAt: Double
    public let preRenderDequeuedAt: Double
    public let tickAt: Double
    public let targetAt: Double
    public let drawableRequestedAt: Double
    public let drawableAt: Double
    public let renderStartedAt: Double
    public let committedAt: Double
    public let presentTakenAt: Double
    public let presentCommittedAt: Double
    public let gpuStart: Double
    public let gpuEnd: Double
    public let presentedAt: Double
    public let pendingDepth: Int
    public let readyDepth: Int
    public let preRenderInFlight: Int
    public let presentInFlight: Int
    public let fiMs: Double
    public let fiPreRenderInFlight: Int
    public let fiRenderInFlight: Int
    public let fiPresentInFlight: Int

    public init(token: UInt64,
                kind: Phase0TraceKind,
                mode: String,
                format: Phase0TraceFormat,
                presentValid: Bool = true,
                receivedAt: Double,
                decodedAt: Double,
                enqueuedAt: Double,
                preRenderDequeuedAt: Double,
                tickAt: Double = 0,
                targetAt: Double = 0,
                drawableRequestedAt: Double = 0,
                drawableAt: Double = 0,
                renderStartedAt: Double = 0,
                committedAt: Double = 0,
                presentTakenAt: Double,
                presentCommittedAt: Double = 0,
                gpuStart: Double = 0,
                gpuEnd: Double = 0,
                presentedAt: Double,
                pendingDepth: Int,
                readyDepth: Int,
                preRenderInFlight: Int,
                presentInFlight: Int,
                fiMs: Double,
                fiPreRenderInFlight: Int,
                fiRenderInFlight: Int,
                fiPresentInFlight: Int) {
        self.token = token
        self.kind = kind
        self.mode = mode
        self.format = format
        self.presentValid = presentValid
        self.receivedAt = receivedAt
        self.decodedAt = decodedAt
        self.enqueuedAt = enqueuedAt
        self.preRenderDequeuedAt = preRenderDequeuedAt
        self.tickAt = tickAt
        self.targetAt = targetAt
        self.drawableRequestedAt = drawableRequestedAt
        self.drawableAt = drawableAt
        self.renderStartedAt = renderStartedAt
        self.committedAt = committedAt
        self.presentTakenAt = presentTakenAt
        self.presentCommittedAt = presentCommittedAt
        self.gpuStart = gpuStart
        self.gpuEnd = gpuEnd
        self.presentedAt = presentedAt
        self.pendingDepth = pendingDepth
        self.readyDepth = readyDepth
        self.preRenderInFlight = preRenderInFlight
        self.presentInFlight = presentInFlight
        self.fiMs = fiMs
        self.fiPreRenderInFlight = fiPreRenderInFlight
        self.fiRenderInFlight = fiRenderInFlight
        self.fiPresentInFlight = fiPresentInFlight
    }
}

public struct Phase0TraceRing<Element> {
    private var storage: [Element?]
    private var head = 0
    private var count = 0

    public init(capacity: Int) {
        precondition(capacity > 0)
        storage = Array(repeating: nil, count: capacity)
    }

    /// Returns the number of overwritten records. All work is O(1).
    @discardableResult
    public mutating func append(_ element: Element) -> Int {
        if count == storage.count {
            head = (head + 1) % storage.count
            storage[(head + count - 1) % storage.count] = element
            return 1
        }
        storage[(head + count) % storage.count] = element
        count += 1
        return 0
    }

    /// Oldest-to-newest drain. The writer calls this off the hot path.
    public mutating func drain() -> [Element] {
        var result: [Element] = []
        result.reserveCapacity(count)
        for offset in 0..<count {
            if let element = storage[(head + offset) % storage.count] {
                result.append(element)
            }
        }
        storage = Array(repeating: nil, count: storage.count)
        head = 0
        count = 0
        return result
    }
}

public struct Phase0Percentiles: Sendable {
    public let p10: Double
    public let p50: Double
    public let p95: Double
    public let p99: Double

    public init(_ values: [Double]) {
        guard !values.isEmpty else {
            p10 = 0; p50 = 0; p95 = 0; p99 = 0
            return
        }
        let sorted = values.sorted()
        p10 = Self.quantile(sorted, 0.10)
        p50 = Self.quantile(sorted, 0.50)
        p95 = Self.quantile(sorted, 0.95)
        p99 = Self.quantile(sorted, 0.99)
    }

    private static func quantile(_ sorted: [Double], _ fraction: Double) -> Double {
        let rank = max(1, Int(ceil(fraction * Double(sorted.count))))
        return sorted[min(sorted.count - 1, rank - 1)]
    }
}

public struct FrameInterpolationTiming: Sendable, Equatable {
    public let ms: Double
    public let format: Phase0TraceFormat
    public let preRenderInFlight: Int
    public let renderInFlight: Int
    public let presentInFlight: Int

    public init(ms: Double, format: Phase0TraceFormat,
                preRenderInFlight: Int, renderInFlight: Int, presentInFlight: Int) {
        self.ms = ms
        self.format = format
        self.preRenderInFlight = preRenderInFlight
        self.renderInFlight = renderInFlight
        self.presentInFlight = presentInFlight
    }

    public var gpuContended: Bool {
        preRenderInFlight > 0 || renderInFlight > 0 || presentInFlight > 0
    }
}

/// Bounded writer used by diagnostics. `enqueue` is O(1) and does no file I/O; `flush` is called
/// from a low-QoS queue so JSON encoding and disk writes never run in a frame callback.
public final class Phase0TraceWriter {
    public let url: URL
    private let lock = NSLock()
    private var ring: Phase0TraceRing<Phase0TraceRecord>
    private var dropped = 0
    private let encoder = JSONEncoder()

    public init(url: URL, capacity: Int = 8192) {
        self.url = url
        ring = Phase0TraceRing<Phase0TraceRecord>(capacity: capacity)
    }

    @discardableResult
    public func enqueue(_ record: Phase0TraceRecord) -> Int {
        lock.lock()
        let overflow = ring.append(record)
        dropped += overflow
        lock.unlock()
        return overflow
    }

    @discardableResult
    public func flush() -> Int {
        lock.lock()
        let batch = ring.drain()
        let droppedNow = dropped
        dropped = 0
        lock.unlock()
        guard !batch.isEmpty else { return 0 }
        var data = Data()
        for record in batch {
            if let line = try? encoder.encode(record) {
                data.append(line)
                data.append(0x0A)
            }
        }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        if let handle = FileHandle(forWritingAtPath: url.path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.synchronize()
            try? handle.close()
        }
        return droppedNow
    }
}
