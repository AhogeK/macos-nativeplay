import CoreMedia
import CoreVideo
import Foundation
import FramePlanning
import VideoToolbox
import QuartzCore

/// Optional 60→120 Hz frame generation through VideoToolbox's low-latency frame interpolator.
///
/// Input is one 1080p 8-bit NV12 or 10-bit x420 frame every 16.67 ms. The interpolator
/// produces the missing `T(n-0.5)` picture and the renderer presents `[T(n-0.5), T(n)]`
/// on successive display beats. The class owns the VideoToolbox session and the aligned
/// pools; the renderer only sees an `Output` pair and never touches VideoToolbox on the
/// decode thread.
final class FrameInterpolator {
    struct Output {
        let sequence: UInt64
        let token: UInt64
        let interpolated: CVPixelBuffer
        let real: CVPixelBuffer
        let interpolatedPTS: CMTime
        let realPTS: CMTime
        let realReceivedAt: CFTimeInterval
        let producedAt: CFTimeInterval
        let format: Phase0TraceFormat
        let fiMs: Double
        let isInterpolated: Bool
    }

    private struct PendingPair {
        let targetAt: CFTimeInterval
        let delivery: FramePairDelivery
        let output: Output?
        let real: (buffer: CVPixelBuffer, pts: CMTime, receivedAt: CFTimeInterval, token: UInt64)?
    }

    var onOutput: ((Output) -> Void)?
    var onRealOnly: ((CVPixelBuffer, CMTime, CFTimeInterval, UInt64) -> Void)?

    private let queue = DispatchQueue(label: "ps5stream.fi", qos: .userInitiated)
    private let lock = NSLock()
    private var processor: VTFrameProcessor?
    private var config: VTLowLatencyFrameInterpolationConfiguration?
    private var sourcePool: CVPixelBufferPool?
    private var destinationPool: CVPixelBufferPool?
    private var hdrOutputPool: CVPixelBufferPool?
    private var previousBuffer: CVPixelBuffer?
    private var previousPTS: CMTime?
    private var lastDecodeAt: CFTimeInterval = 0
    private var staticBypass = false
    private var busy = false
    private var generation = 0
    private var active = false
    private var lastPairLogAt: CFTimeInterval = 0
    private(set) var lastLatencyMs: Double = 0
    private var motionPhaseCount = 0
    private var lastMotionPhaseLogAt: CFTimeInterval = 0
    private var pairOrder = FramePairOrder()
    private var pendingPairs: [UInt64: PendingPair] = [:]
    private var nextSequence: UInt64 = 1
    private var pairTimer: DispatchSourceTimer?

    private var lastAttachmentLogAt: CFTimeInterval = 0
    private var queuedFrame: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval,
                              receivedAt: CFTimeInterval, token: UInt64,
                              format: Phase0TraceFormat, sequence: UInt64)?
    private var queuedPrevious: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval,
                                 token: UInt64)?

    private let width = 1920
    private let height = 1080

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    func currentLatencyMs() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return lastLatencyMs
    }

    func canAccept(_ pixelBuffer: CVPixelBuffer) -> Bool {
        isActive
            && CVPixelBufferGetWidth(pixelBuffer) == width
            && CVPixelBufferGetHeight(pixelBuffer) == height
            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
    }

    @discardableResult
    func start() -> Bool {
        lock.lock()
        if active {
            lock.unlock()
            return true
        }
        lock.unlock()

        guard VTLowLatencyFrameInterpolationConfiguration.isSupported else {
            print("fi: low-latency frame interpolation unsupported on this Mac")
            return false
        }
        guard let config = VTLowLatencyFrameInterpolationConfiguration(
            frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1
        ) else {
            print("fi: no configuration for 1920x1080")
            return false
        }
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: config)
        } catch {
            print("fi: startSession failed: \(error)")
            return false
        }
        let sourceAttributes: [String: Any] = config.sourcePixelBufferAttributes
        let destinationAttributes: [String: Any] = config.destinationPixelBufferAttributes
        let sourcePool = makePool(sourceAttributes, label: "source")
        let destinationPool = makePool(destinationAttributes, label: "destination")
        guard destinationPool != nil else {
            print("fi: destination pool unavailable")
            processor.endSession()
            return false
        }

        lock.lock()
        self.processor = processor
        self.config = config
        self.sourcePool = sourcePool
        self.destinationPool = destinationPool
        self.previousBuffer = nil
        self.previousPTS = nil
        self.lastDecodeAt = 0
        self.staticBypass = false
        self.busy = false
        self.generation += 1
        self.active = true
        startPairTimerLocked()
        lock.unlock()
        print("fi: session started 1920x1080, source pool \(sourcePool != nil ? "yes" : "no"), destination pool yes")
        return true
    }

    /// Called from the decoder thread. Never waits for VideoToolbox; a busy interpolator falls
    /// back to the real frame so a long ANE call cannot add another source interval of latency.
    func submit(_ pixelBuffer: CVPixelBuffer, decodedAt: CFTimeInterval,
                receivedAt: CFTimeInterval, token: UInt64) {
        let pts = CMTime(seconds: decodedAt, preferredTimescale: 600)
        let format: Phase0TraceFormat =
            UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)) == FrameGenerationSource.tenBit420v
            ? .hdrProxy : .sdr420v
        lock.lock()
        guard active, processor != nil, canAcceptLocked(pixelBuffer) else {
            lock.unlock()
            onRealOnly?(pixelBuffer, pts, receivedAt, token)
            return
        }
        let sequence = nextSequence
        nextSequence &+= 1
        if busy {
            if let old = queuedFrame {
                queuedPrevious = (old.buffer, old.pts, old.decodedAt, old.token)
                previousBuffer = old.buffer
                previousPTS = old.pts
                lastDecodeAt = old.decodedAt
                queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt, token, format, sequence)
                let oldSequence = old.sequence
                let oldBuffer = old.buffer
                let oldPTS = old.pts
                let oldReceivedAt = old.receivedAt
                let oldToken = old.token
                let oldDecodedAt = old.decodedAt
                lock.unlock()
                parkRealOnly(sequence: oldSequence, buffer: oldBuffer, pts: oldPTS,
                             receivedAt: oldReceivedAt, token: oldToken,
                             sourceTime: oldDecodedAt)
                return
            }
            queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt, token, format, sequence)
            lock.unlock()
            return
        }
        busy = true
        let generation = self.generation
        lock.unlock()

        queue.async { [weak self] in
            self?.process(pixelBuffer, pts: pts, decodedAt: decodedAt,
                          receivedAt: receivedAt, token: token, format: format,
                          generation: generation, sequence: sequence)
        }
    }

    func stop() {
        lock.lock()
        guard active || processor != nil else { lock.unlock(); return }
        active = false
        busy = false
        queuedPrevious = nil
        clearPairsLocked()
        cancelPairTimerLocked()
        generation += 1
        previousBuffer = nil
        previousPTS = nil
        lastDecodeAt = 0
        staticBypass = false
        let processor = self.processor
        self.processor = nil
        self.config = nil
        self.sourcePool = nil
        self.hdrOutputPool = nil
        self.destinationPool = nil
        lock.unlock()
        processor?.endSession()
        print("fi: session stopped")
    }

    func reset() {
        lock.lock()
        previousBuffer = nil
        previousPTS = nil
        lastDecodeAt = 0
        queuedPrevious = nil
        clearPairsLocked()
        busy = false
        generation += 1
        lock.unlock()
    }

    private func canAcceptLocked(_ pixelBuffer: CVPixelBuffer) -> Bool {
        CVPixelBufferGetWidth(pixelBuffer) == width
            && CVPixelBufferGetHeight(pixelBuffer) == height
            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
    }

    private func clearPairsLocked() {
        pendingPairs.removeAll()
        pairOrder.reset()
        nextSequence = 1
        queuedFrame = nil
        queuedPrevious = nil
        staticBypass = false
    }

    private func startPairTimerLocked() {
        cancelPairTimerLocked()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.002, repeating: 0.002, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.drainPairs() }
        timer.resume()
        pairTimer = timer
    }

    private func cancelPairTimerLocked() {
        pairTimer?.cancel()
        pairTimer = nil
    }

    private func shiftedPTS(_ pts: CMTime) -> CMTime {
        pts + CMTime(seconds: FrameGenerationPlan.pairOutputDelay,
                     preferredTimescale: pts.timescale)
    }

    private func enqueuePending(_ pair: PendingPair, sequence: UInt64) {
        lock.lock()
        guard pendingPairs[sequence] == nil else { lock.unlock(); return }
        pendingPairs[sequence] = pair
        pairOrder.enqueue(sequence, delivery: pair.delivery)
        lock.unlock()
    }

    private func parkOutput(_ output: Output, targetAt: CFTimeInterval) {
        let pair = PendingPair(targetAt: targetAt, delivery: .interpolatedPair,
                               output: output, real: nil)
        enqueuePending(pair, sequence: output.sequence)
    }

    private func parkRealOnly(sequence: UInt64, buffer: CVPixelBuffer, pts: CMTime,
                              receivedAt: CFTimeInterval, token: UInt64,
                              sourceTime: CFTimeInterval) {
        let pair = PendingPair(
            targetAt: FrameGenerationPlan.pairTargetTime(sourceTime: sourceTime),
            delivery: .realOnly, output: nil,
            real: (buffer, shiftedPTS(pts), receivedAt, token))
        enqueuePending(pair, sequence: sequence)
    }

    private func drainPairs() {
        while true {
            lock.lock()
            let now = CACurrentMediaTime()
            guard let sequence = pairOrder.nextReady(now: now,
                                                     targetAt: { pendingPairs[$0]?.targetAt }) else {
                lock.unlock()
                return
            }
            guard let pair = pendingPairs.removeValue(forKey: sequence) else {
                lock.unlock()
                return
            }
            guard pairOrder.emit(sequence) != nil else {
                lock.unlock()
                return
            }
            lock.unlock()
            switch pair.delivery {
            case .interpolatedPair:
                guard let output = pair.output else { return }
                onOutput?(output)
            case .realOnly:
                guard let real = pair.real else { return }
                onRealOnly?(real.buffer, real.pts, real.receivedAt, real.token)
            }
        }
    }

    private func process(_ pixelBuffer: CVPixelBuffer, pts: CMTime,
                         decodedAt: CFTimeInterval, receivedAt: CFTimeInterval,
                         token: UInt64, format: Phase0TraceFormat,
                         generation: Int, sequence: UInt64) {
        lock.lock()
        let isCurrent = active && generation == self.generation
        let previousSnapshot = previousBuffer
        let previousPTS = self.previousPTS
        let gap = lastDecodeAt > 0 ? decodedAt - lastDecodeAt : 0
        let wasStaticBypass = self.staticBypass
        lock.unlock()
        guard isCurrent else {
            finish(generation: generation)
            return
        }
        let previous = previousSnapshot.flatMap { adaptSource($0) } ?? previousSnapshot

        let source = adaptSource(pixelBuffer)
        let sourceForCompare = source ?? pixelBuffer
        let isHDRSource = UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)) == FrameGenerationSource.tenBit420v
        guard let previous else {
            lock.lock()
            previousBuffer = sourceForCompare
            self.previousPTS = pts
            lastDecodeAt = decodedAt
            self.staticBypass = false
            pairOrder.skip(sequence)
            lock.unlock()
            finish(generation: generation)
            return
        }

        let metrics = lumaSADMetrics(previous, sourceForCompare)
        let sad = metrics.global
        let localPeakSad = metrics.peak
        let useMotionPhase = FrameGenerationPlan.shouldUseMotionCompensatedPhase(
            globalSad: sad, localPeakSad: localPeakSad)
        let phase = FrameGenerationPlan.interpolationPhase(useMotionCompensatedPhase: useMotionPhase)
        let shouldInterpolate = FrameGenerationPlan.shouldInterpolate(
            previous: previousPTS?.seconds ?? decodedAt - gap,
            current: decodedAt,
            sad: sad)
        let staticBypass = FrameGenerationPlan.shouldBypassStatic(
            currentlyBypassed: wasStaticBypass, sad: sad)
        lock.lock()
        self.staticBypass = staticBypass
        lock.unlock()
        if useMotionPhase {
            motionPhaseCount += 1
            let now = CACurrentMediaTime()
            if now - lastMotionPhaseLogAt > 5 {
                lastMotionPhaseLogAt = now
                print(String(format: "fi: motion-compensated phase %.2f %d (sad %.4f peak %.4f)",
                             phase, motionPhaseCount, sad, localPeakSad))
            }
        }
        guard shouldInterpolate, !staticBypass else {
            lock.lock()
            previousBuffer = sourceForCompare
            self.previousPTS = pts
            lastDecodeAt = decodedAt
            lock.unlock()
            parkRealOnly(sequence: sequence, buffer: pixelBuffer, pts: pts,
                         receivedAt: receivedAt, token: token, sourceTime: decodedAt)
            finish(generation: generation)
            return
        }


        lock.lock()
        previousBuffer = sourceForCompare
        self.previousPTS = pts
        lastDecodeAt = decodedAt
        lock.unlock()


        guard let destination = destinationBuffer() else {
            parkRealOnly(sequence: sequence, buffer: pixelBuffer, pts: pts,
                         receivedAt: receivedAt, token: token, sourceTime: decodedAt)
            finish(generation: generation)
            return
        }


        copyAttachments(from: sourceForCompare, to: destination)
        let previousFrame = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: previousPTS ?? pts)
        let sourceFrame = VTFrameProcessorFrame(buffer: sourceForCompare, presentationTimeStamp: pts)
        let previousValue = previousPTS?.value ?? pts.value
        let phaseValue = Int64(Double(pts.value - previousValue) * Double(phase))
        let destinationPTS = CMTime(value: previousValue + phaseValue,
                                    timescale: pts.timescale)
        let destinationFrame = VTFrameProcessorFrame(buffer: destination,
                                                     presentationTimeStamp: destinationPTS)
        guard let previousFrame, let sourceFrame, let destinationFrame,
              let parameters = VTLowLatencyFrameInterpolationParameters(
                sourceFrame: sourceFrame,
                previousFrame: previousFrame,
                interpolationPhase: [phase],
                destinationFrames: [destinationFrame]),
              let processor = currentProcessor() else {
            parkRealOnly(sequence: sequence, buffer: pixelBuffer, pts: pts,
                         receivedAt: receivedAt, token: token, sourceTime: decodedAt)
            finish(generation: generation)
            return
        }

        let started = CFAbsoluteTimeGetCurrent()
        processor.process(parameters: parameters) { [weak self] _, error in
            guard let self else { return }
            let completedAt = CACurrentMediaTime()
            let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
            self.lock.lock()
            self.lastLatencyMs = ms
            let stillCurrent = self.active && generation == self.generation
            self.lock.unlock()
            if error == nil, stillCurrent {
                var interpolated = destination
                var attachmentSource = sourceForCompare
                var upshiftFailed = false
                if isHDRSource {
                    if let hdrDestination = self.hdrOutputBuffer(),
                       FrameGenerationSource.upshiftPerceptualProxyToP010(
                        src: destination, to: hdrDestination) {
                        interpolated = hdrDestination
                        attachmentSource = pixelBuffer
                    } else {
                        upshiftFailed = true
                    }
                }
                if upshiftFailed {
                    self.copyAttachments(from: sourceForCompare, to: destination)
                    self.parkRealOnly(sequence: sequence, buffer: pixelBuffer, pts: pts,
                                      receivedAt: receivedAt, token: token,
                                      sourceTime: decodedAt)
                } else {
                    self.copyAttachments(from: attachmentSource, to: interpolated)
                    let attachmentsValid = self.colorAttachmentsMatch(attachmentSource, interpolated)
                    if !attachmentsValid && CACurrentMediaTime() - self.lastAttachmentLogAt > 5 {
                        self.lastAttachmentLogAt = CACurrentMediaTime()
                        print("fi: warning: VT output colour attachments differ from source")
                    }
                    let now = CACurrentMediaTime()
                    if now - self.lastPairLogAt > 5 {
                        self.lastPairLogAt = now
                        print(String(format: "fi: interpolated %.2f ms (sad %.3f, attachments %@, hdr %d)",
                                     ms, sad, attachmentsValid ? "ok" : "mismatch", isHDRSource ? 1 : 0))
                    }
                    if attachmentsValid {
                        let targetAt = FrameGenerationPlan.pairTargetTime(sourceTime: decodedAt)
                        self.parkOutput(Output(
                            sequence: sequence,
                            token: token, interpolated: interpolated, real: pixelBuffer,
                            interpolatedPTS: self.shiftedPTS(destinationPTS),
                            realPTS: self.shiftedPTS(pts),
                            realReceivedAt: receivedAt, producedAt: completedAt,
                            format: format, fiMs: ms, isInterpolated: true),
                            targetAt: targetAt)
                    } else {
                        self.parkRealOnly(sequence: sequence, buffer: pixelBuffer, pts: pts,
                                          receivedAt: receivedAt, token: token,
                                          sourceTime: decodedAt)
                    }
                }
            } else if stillCurrent {
                if let error { print("fi: process failed: \(error)") }
                self.parkRealOnly(sequence: sequence, buffer: pixelBuffer, pts: pts,
                                  receivedAt: receivedAt, token: token,
                                  sourceTime: decodedAt)
            }
            self.finish(generation: generation)
        }
    }

    private func currentProcessor() -> VTFrameProcessor? {
        lock.lock()
        defer { lock.unlock() }
        return processor
    }

    private func finish(generation: Int) {
        var next: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval,
                   receivedAt: CFTimeInterval, token: UInt64,
                   format: Phase0TraceFormat, sequence: UInt64)?
        var previousToAdapt: CVPixelBuffer?
        lock.lock()
        if generation == self.generation {
            busy = false
            if let queuedFrame {
                if let queuedPrevious {
                    previousBuffer = queuedPrevious.buffer
                    previousPTS = queuedPrevious.pts
                    lastDecodeAt = queuedPrevious.decodedAt
                    previousToAdapt = queuedPrevious.buffer
                    self.queuedPrevious = nil
                }
                next = queuedFrame
                self.queuedFrame = nil
                busy = true
            }
        }
        lock.unlock()
        if let previousToAdapt {
            let adapted = adaptSource(previousToAdapt) ?? previousToAdapt
            lock.lock()
            // adaptSource may allocate/copy. The identity check prevents an older
            // conversion from overwriting a newer previous frame installed by submit().
            if generation == self.generation, previousBuffer === previousToAdapt {
                previousBuffer = adapted
            }
            lock.unlock()
        }
        if let next {
            queue.async { [weak self] in
                self?.process(next.0, pts: next.1, decodedAt: next.2,
                              receivedAt: next.3, token: next.4,
                              format: next.5, generation: generation, sequence: next.6)
            }
        }
    }

    private func makePool(_ attributes: [String: Any], label: String) -> CVPixelBufferPool? {
        guard !attributes.isEmpty else {
            print("fi: \(label) attributes empty")
            return nil
        }
        var pool: CVPixelBufferPool?
        let poolAttributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 4,
        ]
        let result = CVPixelBufferPoolCreate(kCFAllocatorDefault,
                                             poolAttributes as CFDictionary,
                                             attributes as CFDictionary,
                                             &pool)
        if result != kCVReturnSuccess || pool == nil {
            print("fi: \(label) pool create failed \(result)")
            return nil
        }
        return pool
    }

    private func destinationBuffer() -> CVPixelBuffer? {
        lock.lock()
        let pool = destinationPool
        lock.unlock()
        guard let pool else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let aux: [String: Any] = [
            kCVPixelBufferPoolAllocationThresholdKey as String: 8,
        ]
        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
        guard result == kCVReturnSuccess else { return nil }
        return pixelBuffer
    }

    /// 10-bit `x420` output for HDR interpolation. The VT destination is an 8-bit perceptual
    /// proxy; the interpolated picture is upshifted back to native P010 before Renderer.
    private func hdrOutputBuffer() -> CVPixelBuffer? {
        lock.lock()
        if hdrOutputPool == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ]
            hdrOutputPool = makePool(attributes, label: "hdr output")
        }
        let pool = hdrOutputPool
        lock.unlock()
        guard let pool else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let aux: [String: Any] = [
            kCVPixelBufferPoolAllocationThresholdKey as String: 8,
        ]
        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
        guard result == kCVReturnSuccess else { return nil }
        return pixelBuffer
    }

    /// The decoder already produces an IOSurface-backed 1920×1080 420v/x420 buffer. A matching
    /// 420v buffer is used directly; only HDR x420 needs conversion to the 8-bit perceptual proxy.
    /// The `sourcePool` reference is snapshotted under the lock; allocation and conversion follow.
    private func adaptSource(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        let sourceFormat = UInt32(CVPixelBufferGetPixelFormatType(source))
        if sourceFormat == FrameGenerationSource.eightBit420v,
           CVPixelBufferGetWidth(source) == width,
           CVPixelBufferGetHeight(source) == height,
           CVPixelBufferGetBytesPerRowOfPlane(source, 0) >= width {
            return source
        }
        lock.lock()
        let pool = sourcePool
        lock.unlock()
        guard FrameGenerationSource.isSupported(sourceFormat),
              CVPixelBufferGetWidth(source) == width,
              CVPixelBufferGetHeight(source) == height,
              let pool else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let aux: [String: Any] = [
            kCVPixelBufferPoolAllocationThresholdKey as String: 8,
        ]
        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
        guard result == kCVReturnSuccess, let pixelBuffer else { return nil }
        let converted: Bool
        if FrameGenerationSource.needsDownshift(sourceFormat) {
            converted = downshiftTenBit420v(source, to: pixelBuffer)
        } else {
            converted = copy420(source, to: pixelBuffer)
        }
        guard converted else { return nil }
        copyAttachments(from: source, to: pixelBuffer)
        return pixelBuffer
    }

    private func downshiftTenBit420v(_ source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
        let sourceFormat = UInt32(CVPixelBufferGetPixelFormatType(source))
        let destinationFormat = UInt32(CVPixelBufferGetPixelFormatType(destination))
        guard FrameGenerationSource.needsDownshift(sourceFormat),
              destinationFormat == FrameGenerationSource.eightBit420v else { return false }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(destination, [])
        defer {
            CVPixelBufferUnlockBaseAddress(destination, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        for plane in 0..<2 {
            guard let src = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                  let dst = CVPixelBufferGetBaseAddressOfPlane(destination, plane) else { return false }
            let samplesPerRow = FrameGenerationSource.p010SamplesPerRow(plane: plane, width: width)
            let rows = FrameGenerationSource.p010Rows(plane: plane, height: height)
            let srcStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
            let dstStride = CVPixelBufferGetBytesPerRowOfPlane(destination, plane)
            // HDR luma uses the perceptual proxy so VT sees gamma-like contrast. Chroma keeps
            // the old rounded SIMD conversion.
            let ok = plane == 0
                ? FrameGenerationSource.downshiftP010LumaToPerceptualProxy(
                    src: src, srcStride: srcStride,
                    dst: dst, dstStride: dstStride,
                    width: samplesPerRow, height: rows)
                : FrameGenerationSource.downshiftP010Plane(
                    src: src, srcStride: srcStride,
                    dst: dst, dstStride: dstStride,
                    width: samplesPerRow, height: rows)
            guard ok else { return false }
        }
        return true
    }

    private func copy420(_ source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
        let proxyFormat = UInt32(FrameGenerationSource.eightBit420v)
        guard CVPixelBufferGetPixelFormatType(source) == proxyFormat,
              CVPixelBufferGetPixelFormatType(destination) == proxyFormat else { return false }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(destination, [])
        defer {
            CVPixelBufferUnlockBaseAddress(destination, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        for plane in 0..<2 {
            guard let src = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                  let dst = CVPixelBufferGetBaseAddressOfPlane(destination, plane) else { return false }
            let rows = plane == 0 ? height : height / 2
            let srcStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
            let dstStride = CVPixelBufferGetBytesPerRowOfPlane(destination, plane)
            let bytes = min(width, min(srcStride, dstStride))
            for row in 0..<rows {
                memcpy(dst.advanced(by: row * dstStride), src.advanced(by: row * srcStride), bytes)
            }
        }
        return true
    }

    private func copyAttachments(from source: CVPixelBuffer, to destination: CVPixelBuffer) {
        for key in Self.colorAttachmentKeys {
            if let value = CVBufferCopyAttachment(source, key, nil) {
                CVBufferSetAttachment(destination, key, value, .shouldPropagate)
            }
        }
    }

    private func colorAttachmentsMatch(_ source: CVPixelBuffer, _ destination: CVPixelBuffer) -> Bool {
        for key in Self.colorAttachmentKeys {
            let lhs = CVBufferCopyAttachment(source, key, nil)
            let rhs = CVBufferCopyAttachment(destination, key, nil)
            if (lhs == nil) != (rhs == nil) { return false }
            if let lhs, let rhs, !CFEqual(lhs, rhs) { return false }
        }
        return true
    }

    private static let colorAttachmentKeys: [CFString] = [
        kCVImageBufferYCbCrMatrixKey,
        kCVImageBufferTransferFunctionKey,
        kCVImageBufferColorPrimariesKey,
        kCVImageBufferChromaLocationTopFieldKey,
        kCVImageBufferMasteringDisplayColorVolumeKey,
        kCVImageBufferContentLightLevelInfoKey,
    ]

    private func lumaSADMetrics(_ a: CVPixelBuffer, _ b: CVPixelBuffer)
        -> (global: Double, peak: Double) {
        guard CVPixelBufferGetWidth(a) == width, CVPixelBufferGetHeight(a) == height,
              CVPixelBufferGetWidth(b) == width, CVPixelBufferGetHeight(b) == height,
              CVPixelBufferGetPixelFormatType(a) == FrameGenerationSource.eightBit420v,
              CVPixelBufferGetPixelFormatType(b) == FrameGenerationSource.eightBit420v else {
            return (1, 1)
        }
        CVPixelBufferLockBaseAddress(a, .readOnly)
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(b, .readOnly)
            CVPixelBufferUnlockBaseAddress(a, .readOnly)
        }
        guard let pa = CVPixelBufferGetBaseAddressOfPlane(a, 0),
              let pb = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return (1, 1) }
        let strideA = CVPixelBufferGetBytesPerRowOfPlane(a, 0)
        let strideB = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        let grid = 6
        var sum = 0
        for gy in 0..<grid {
            let y = min(height - 1, gy * height / grid)
            for gx in 0..<grid {
                let x = min(width - 1, gx * width / grid)
                let va = Int(pa.load(fromByteOffset: y * strideA + x, as: UInt8.self))
                let vb = Int(pb.load(fromByteOffset: y * strideB + x, as: UInt8.self))
                sum += abs(va - vb)
            }
        }
        let global = Double(sum) / Double(grid * grid * 255)

        let cellW = width / 16
        let cellH = height / 9
        var top: [Double] = []
        for cy in 0..<9 {
            for cx in 0..<16 {
                let x0 = cx * cellW
                let y0 = cy * cellH
                var cellSum = 0
                var cellCount = 0
                var y = y0
                while y < y0 + cellH {
                    var x = x0
                    while x < x0 + cellW {
                        let va = Int(pa.load(fromByteOffset: y * strideA + x, as: UInt8.self))
                        let vb = Int(pb.load(fromByteOffset: y * strideB + x, as: UInt8.self))
                        cellSum += abs(va - vb)
                        cellCount += 1
                        x += 4
                    }
                    y += 4
                }
                let value = Double(cellSum) / Double(max(1, cellCount) * 255)
                top.append(value)
                if top.count > 3 {
                    top.sort(by: >)
                    top = Array(top.prefix(3))
                }
            }
        }
        let peak = top.reduce(0, +) / Double(max(1, top.count))
        return (global, peak)
    }
}
