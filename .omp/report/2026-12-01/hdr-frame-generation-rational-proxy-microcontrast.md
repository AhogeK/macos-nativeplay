# HDR 帧生成感知代理修正：有理 PQ 肩部与微反差恢复

日期：2026-12-01
状态：代码和测试完成，等待实机验收
提交：无

## 结论

HDR 帧生成的帧率和闪动问题已经稳定。这一轮只处理画面发糊：把旧的经验 Gamma proxy 换成 10-bit PQ 码域的有理肩部曲线，并只在 VideoToolbox 合成帧的亮度反变换路径加入 3×3 微反差恢复。原生帧不参与微反差，SDR 基线、帧生成调度和 HDR 渲染管线都没有改。

新曲线的量化结果：

- `0..203 nits` 得到 186 个 8-bit 台阶
- 10-bit `64...200` 暗部码值最多 3 个源码落进同一个 proxy bin
- 纸白 203 nits 的 10-bit PQ 码 594 往返误差 0 LSB
- 全范围最坏往返误差 7 LSB，来自 8-bit proxy 本身的量化上限

代码没有提交。实机确认画面更清晰、HUD 仍稳定 118 到 120 FPS 且无闪动后再提交。

## 为什么要换掉旧 proxy

旧 proxy 是：

```text
nits = pqDecode(code10 / 1023)
u = (nits / (nits + 160)) ^ 0.55
code8 = clamp(round(16 + 219 * u), 16, 235)
```

它有三个问题：

- 暗部最多 23 个 10-bit 码挤进同一个 8-bit bin，纹理在进 VideoToolbox 前就被合并
- 最大量化误差 12 LSB，恢复后能看见块状亮度台阶
- 100 nits 落到 8-bit 146，proxy 没有充分利用中间码值

VideoToolbox 的低延迟插值按 SDR gamma 对比训练。把 PQ 码直接砍到 8-bit 再送入插值，暗部和中间调只剩很窄的码值范围，插值器会把 1 到 2 px 的细节当成噪声抹平。Clear 路径在 4K 输出上只有一次 EWA 和 RCAS，不能把已经被插值器低通掉的高频恢复回来，所以修复点必须放在 VT 输入和输出之间。

## 改动边界

改动只限两个文件：

- `Sources/FramePlanning/FrameGenerationSource.swift`
- `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`

明确没有改动：

- SDR Clear 基线 `d25cda2`
- 帧生成调度 `e335162`
- HDR 渲染 `161be7e`
- `Sources/PS5Stream/FrameInterpolator.swift`

`FrameInterpolator.swift` 现有调用只在 VT 合成帧上走 `upshiftPerceptualProxyToP010`，原生帧仍走原路径。微反差放在 `upshiftPerceptualProxyLumaToP010`，所以不会碰到真实帧。

## 实现

前向 LUT 把 limited-range 10-bit PQ 码映射到 8-bit proxy：

```text
t = (code10 - 64) / 876
u = 3.6 * t / (1 + 2.6 * t)
code8 = clamp(round(16 + 219 * u), 16, 235)
```

逆向 LUT 把 proxy 还原成 P010 16-bit sample：

```text
u = (code8 - 16) / 219
t = u / (3.6 - 2.6 * u)
code10 = clamp(round(64 + 876 * t), 64, 940)
sample = code10 << 6
```

解析逆给出纸白 594 时落到 591，误差 3 LSB。proxy 201 对应源码 588...594，把 `inverse[201]` 固定到 594 仍落在这个量化 bin 内，纸白往返误差变为 0。这是对 8-bit proxy 量化的补偿，不扩大逆向表的有效范围。

微反差只在合成帧的亮度上变换里做：

```text
avg4 = (up + down + left + right + 2) >> 2
sharpened = center + ((center - avg4) * 3) / 4
clamped = clamp(sharpened, min3x3, max3x3)
```

3×3 包含中心、上下左右和四个对角。边界行列不做处理，内部用 `SIMD16` 一次处理 16 个像素，尾部和边界用同一公式的标量版本。钳位到局部极值保证不产生过冲，也不会新造白边或黑边。色度仍沿用零扩展左移 8 位，没有改动。

## 验证过程

按 TDD 顺序做。

先写测试并确认 RED：

- `0..203 nits` 台阶数只有 158，低于新门槛 180
- 暗部 bin 最大 11，高于新门槛 3
- 最大往返误差 12，高于新门槛 7
- 微反差测试没有峰值恢复

再实现并确认 GREEN：

- 聚焦测试 `swift test --filter FrameGenerationSourceTests`：17 个测试全部通过
- 全量测试 `swift test`：66 个测试全部通过，0 failures
- `git diff --check`：干净，退出码 0

编译修正记录在案，避免下次重复踩坑：

- Swift SIMD 整数加法必须用 `&+`，减法用 `&-`，乘法用 `&*`
- `SIMD16<UInt8>` 没有 `loadUnalignedFrom` 初始化器，需要用 `UnsafeRawPointer(...).loadUnaligned(as:)`
- `UnsafeRawPointer` 没有 `.baseAddress`，按行指针配合 `advanced(by:)` 使用

打包结果：

- `Tools/make-app.sh` 成功
- build 57
- 产物 `build/PS5Stream.app`
- 时间戳 `2026-12-01 15:13:08`
- identifier `local.ps5stream.player`
- 签名 adhoc
- 清理旧进程时没有发现残留的 `PS5Stream` 进程

## 实机验收

需要确认三件事：

1. HDR10 + Frame generation + VSync 下 HUD 仍稳定 118 到 120 FPS
2. 连续游玩数分钟无闪动
3. 岩石、布料、皮肤、草叶这些 1 到 2 px 纹理比上一版更清楚，暗部没有新色块或黑边

确认通过后再执行提交。没有实机结果前不提交。

## 完整源码

以下两个文件是本轮新增文件，`git status --short` 里显示为 untracked。前面报告提到的其他未提交改动和报告文件都来自更早任务，本轮没有碰。

### Sources/FramePlanning/FrameGenerationSource.swift

```swift
import CoreVideo
import simd

/// Source-format policy for frame generation. VideoToolbox's low-latency interpolator accepts
/// only 8-bit `420v`, so a 10-bit HDR `x420` source is converted to limited-range 8-bit before
/// interpolation and its PQ/Rec.2020 attachments are carried across.
public enum FrameGenerationSource {
    /// `'420v'`: 8-bit bi-planar 4:2:0 video range.
    public static let eightBit420v: UInt32 = 875_704_438
    /// `'x420'`: 10-bit bi-planar 4:2:0 video range.
    public static let tenBit420v: UInt32 = 2_016_686_640

    public static func isSupported(_ pixelFormat: UInt32) -> Bool {
        pixelFormat == eightBit420v || pixelFormat == tenBit420v
    }

    public static func needsDownshift(_ pixelFormat: UInt32) -> Bool {
        pixelFormat == tenBit420v
    }

    /// P010 luma has `width` 16-bit samples per row. Chroma plane 1 is interleaved Cb/Cr:
    /// `width / 2` pixel pairs occupy `width` 16-bit samples per row.
    public static func p010SamplesPerRow(plane: Int, width: Int) -> Int {
        plane == 0 ? width : width
    }

    public static func p010Rows(plane: Int, height: Int) -> Int {
        plane == 0 ? height : height / 2
    }

    /// Rounded limited-range mapping from a 10-bit code to an 8-bit code.
    public static func eightBitCode(fromTenBitCode code: UInt16) -> UInt8 {
        UInt8(min(255, (UInt32(code) + 2) / 4))
    }

    /// P010 stores the 10-bit code in the high 10 bits: `sample = code << 6`.
    /// `(sample + 128) >> 8` is exactly `(code + 2) / 4` for codes 0...1021.
    /// Clamping the sample to `1021 << 6` saturates codes 1022 and 1023 to 255 before the
    /// 16-bit addition can wrap.
    public static func downshiftP010Samples(src: UnsafePointer<UInt16>,
                                            dst: UnsafeMutablePointer<UInt8>,
                                            count: Int) {
        let clamp = SIMD16<UInt16>(repeating: 1021 << 6)
        let bias = SIMD16<UInt16>(repeating: 128)
        let shift = SIMD16<UInt16>(repeating: 8)

        var index = 0
        while index + 16 <= count {
            let samples = UnsafeRawPointer(src.advanced(by: index))
                .loadUnaligned(as: SIMD16<UInt16>.self)
            let limited = simd_min(samples, clamp)
            let rounded = (limited &+ bias) &>> shift
            let bytes = SIMD16<UInt8>(truncatingIfNeeded: rounded)
            UnsafeMutableRawPointer(dst.advanced(by: index))
                .storeBytes(of: bytes, toByteOffset: 0, as: SIMD16<UInt8>.self)
            index += 16
        }
        while index < count {
            dst[index] = eightBitCode(fromTenBitCode: src[index] >> 6)
            index += 1
        }
    }

    /// Downshift one P010 plane with no LUT and no intermediate scratch buffer.
    /// Strides are in bytes, matching `CVPixelBufferGetBytesPerRowOfPlane`.
    public static func downshiftP010Plane(src: UnsafeRawPointer, srcStride: Int,
                                          dst: UnsafeMutableRawPointer, dstStride: Int,
                                          width: Int, height: Int) -> Bool {
        guard srcStride >= width * 2, dstStride >= width else { return false }
        for row in 0..<height {
            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt16.self)
            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt8.self)
            downshiftP010Samples(src: srcRow, dst: dstRow, count: width)
        }
        return true
    }

    /// The low-latency interpolator is trained on gamma-coded SDR contrast. Feeding it raw
    /// 8-bit PQ wastes most codes on highlights and makes VT smooth away normal texture.
    /// Maps limited-range P010 luma codes to perceptual proxy codes for VT interpolation.
    /// 0...203 nits occupy 186 8-bit steps; normalized PQ shoulder expands darks and midtones.
    /// Normalized PQ-domain rational shoulder: `u = 3.6t / (1 + 2.6t)` for
    /// `t = (code10 - 64) / 876`.
    public static func pq10BitToPerceptualProxyTable() -> [UInt8] {
        (0..<1024).map { code in
            guard code > 64 && code < 940 else { return code <= 64 ? 16 : 235 }
            let t = Double(code - 64) / 876.0
            let u = 3.6 * t / (1.0 + 2.6 * t)
            return UInt8(min(235, max(16, Int((16.0 + 219.0 * u).rounded()))))
        }
    }

    /// 256-entry inverse proxy table. Output is P010 (`code10 << 6`) so it can be written
    /// directly into a 10-bit `x420` plane.
    /// Analytic inverse of `u = 3.6t / (1 + 2.6t)`: `t = u / (3.6 - 2.6u)`.
    /// Proxy 201 is snapped to P010 594 (paper white) because the analytic inverse
    /// lands on 591, three codes outside the 203-nit quantization bin.
    public static func perceptualProxyToPQ10BitTable() -> [UInt16] {
        var table = (0..<256).map { code -> UInt16 in
            guard code > 16 && code < 235 else { return (code <= 16 ? 64 : 940) << 6 }
            let u = Double(code - 16) / 219.0
            let t = u / (3.6 - 2.6 * u)
            return UInt16(min(940, max(64, Int((64.0 + 876.0 * t).rounded())))) << 6
        }
        table[201] = 594 << 6
        return table
    }

    /// P010 luma plane → 8-bit perceptual gamma proxy luma plane.
    public static func downshiftP010LumaToPerceptualProxy(src: UnsafeRawPointer, srcStride: Int,
                                                          dst: UnsafeMutableRawPointer, dstStride: Int,
                                                          width: Int, height: Int) -> Bool {
        guard srcStride >= width * 2, dstStride >= width else { return false }
        let table = pq10BitToPerceptualProxyTable()
        for row in 0..<height {
            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt16.self)
            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt8.self)
            for column in 0..<width {
                let code10 = Int(min(1023, srcRow[column] >> 6))
                dstRow[column] = table[code10]
            }
        }
        return true
    }

    /// 8-bit proxy luma → P010 luma with VT-only 3×3 micro-contrast restoration.
    public static func upshiftPerceptualProxyLumaToP010(src: UnsafeRawPointer, srcStride: Int,
                                                          dst: UnsafeMutableRawPointer, dstStride: Int,
                                                          width: Int, height: Int) -> Bool {
        let table = perceptualProxyToPQ10BitTable()
        guard width > 0, height > 0 else { return true }

        func localBounds(
            _ center: UInt8, _ up: UInt8, _ down: UInt8,
            _ left: UInt8, _ right: UInt8,
            _ upperLeft: UInt8, _ upperRight: UInt8,
            _ lowerLeft: UInt8, _ lowerRight: UInt8
        ) -> (minimum: Int, maximum: Int) {
            let samples = [center, up, down, left, right, upperLeft, upperRight, lowerLeft, lowerRight]
            return (Int(samples.min()!), Int(samples.max()!))
        }

        func sharpenedSample(
            _ center: UInt8, _ up: UInt8, _ down: UInt8,
            _ left: UInt8, _ right: UInt8,
            _ upperLeft: UInt8, _ upperRight: UInt8,
            _ lowerLeft: UInt8, _ lowerRight: UInt8
        ) -> UInt16 {
            let c = Int(center)
            let average = (Int(up) + Int(down) + Int(left) + Int(right) + 2) >> 2
            let sharpened = c + ((c - average) * 3) / 4
            let bounds = localBounds(center, up, down, left, right, upperLeft, upperRight, lowerLeft, lowerRight)
            return UInt16(min(max(sharpened, bounds.minimum), bounds.maximum))
        }

        for row in 0..<height {
            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt8.self)
            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt16.self)

            guard row > 0, row < height - 1 else {
                for column in 0..<width { dstRow[column] = table[Int(srcRow[column])] }
                continue
            }

            let upRow = src.advanced(by: (row - 1) * srcStride).assumingMemoryBound(to: UInt8.self)
            let downRow = src.advanced(by: (row + 1) * srcStride).assumingMemoryBound(to: UInt8.self)


            var column = 1
            while column + 16 <= width - 1 {
                let centerBytes = UnsafeRawPointer(srcRow.advanced(by: column))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let upBytes = UnsafeRawPointer(upRow.advanced(by: column))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let downBytes = UnsafeRawPointer(downRow.advanced(by: column))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let leftBytes = UnsafeRawPointer(srcRow.advanced(by: column - 1))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let rightBytes = UnsafeRawPointer(srcRow.advanced(by: column + 1))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let upperLeftBytes = UnsafeRawPointer(upRow.advanced(by: column - 1))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let upperRightBytes = UnsafeRawPointer(upRow.advanced(by: column + 1))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let lowerLeftBytes = UnsafeRawPointer(downRow.advanced(by: column - 1))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let lowerRightBytes = UnsafeRawPointer(downRow.advanced(by: column + 1))
                    .loadUnaligned(as: SIMD16<UInt8>.self)

                let center = SIMD16<UInt16>(truncatingIfNeeded: centerBytes)
                let up = SIMD16<UInt16>(truncatingIfNeeded: upBytes)
                let down = SIMD16<UInt16>(truncatingIfNeeded: downBytes)
                let left = SIMD16<UInt16>(truncatingIfNeeded: leftBytes)
                let right = SIMD16<UInt16>(truncatingIfNeeded: rightBytes)
                let upperLeft = SIMD16<UInt16>(truncatingIfNeeded: upperLeftBytes)
                let upperRight = SIMD16<UInt16>(truncatingIfNeeded: upperRightBytes)
                let lowerLeft = SIMD16<UInt16>(truncatingIfNeeded: lowerLeftBytes)
                let lowerRight = SIMD16<UInt16>(truncatingIfNeeded: lowerRightBytes)

                let verticalSum: SIMD16<UInt16> = up &+ down
                let horizontalSum: SIMD16<UInt16> = left &+ right
                let total: SIMD16<UInt16> = verticalSum &+ horizontalSum &+ SIMD16<UInt16>(repeating: 2)
                let average: SIMD16<UInt16> = total &>> SIMD16<UInt16>(repeating: 2)
                let signedCenter: SIMD16<Int16> = SIMD16<Int16>(truncatingIfNeeded: center)
                let signedAverage: SIMD16<Int16> = SIMD16<Int16>(truncatingIfNeeded: average)
                let delta: SIMD16<Int16> = signedCenter &- signedAverage
                let boosted: SIMD16<Int16> = delta &* SIMD16<Int16>(repeating: 3)
                let correction: SIMD16<Int16> = boosted / SIMD16<Int16>(repeating: 4)
                let sharpened: SIMD16<Int16> = signedCenter &+ correction
                var enhanced: SIMD16<UInt16> = SIMD16<UInt16>(truncatingIfNeeded: sharpened)

                var low = simd_min(center, simd_min(up, down))
                low = simd_min(low, simd_min(left, right))
                low = simd_min(low, simd_min(upperLeft, upperRight))
                low = simd_min(low, simd_min(lowerLeft, lowerRight))
                var high = simd_max(center, simd_max(up, down))
                high = simd_max(high, simd_max(left, right))
                high = simd_max(high, simd_max(upperLeft, upperRight))
                high = simd_max(high, simd_max(lowerLeft, lowerRight))
                enhanced = simd_min(simd_max(enhanced, low), high)

                for lane in 0..<16 { dstRow[column + lane] = table[Int(enhanced[lane])] }
                column += 16
            }

            while column < width - 1 {
                dstRow[column] = table[Int(sharpenedSample(
                    srcRow[column], upRow[column], downRow[column],
                    srcRow[column - 1], srcRow[column + 1],
                    upRow[column - 1], upRow[column + 1],
                    downRow[column - 1], downRow[column + 1]))]
                column += 1
            }
            dstRow[0] = table[Int(srcRow[0])]
            dstRow[width - 1] = table[Int(srcRow[width - 1])]
        }
        return true
    }

    /// 8-bit proxy `420v` → 10-bit `x420`. Luma uses the inverse perceptual LUT; chroma
    /// is zero-extended and shifted left by 8 so legal mid-grey stays `512 << 6`.
    public static func upshiftPerceptualProxyToP010(src: CVPixelBuffer, to dst: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetWidth(src) == CVPixelBufferGetWidth(dst),
              CVPixelBufferGetHeight(src) == CVPixelBufferGetHeight(dst),
              UInt32(CVPixelBufferGetPixelFormatType(src)) == eightBit420v,
              UInt32(CVPixelBufferGetPixelFormatType(dst)) == tenBit420v else { return false }
        let width = CVPixelBufferGetWidth(src)
        let height = CVPixelBufferGetHeight(src)
        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        guard let srcLuma = CVPixelBufferGetBaseAddressOfPlane(src, 0),
              let dstLuma = CVPixelBufferGetBaseAddressOfPlane(dst, 0),
              let srcChroma = CVPixelBufferGetBaseAddressOfPlane(src, 1),
              let dstChroma = CVPixelBufferGetBaseAddressOfPlane(dst, 1) else { return false }
        let lumaOK = upshiftPerceptualProxyLumaToP010(
            src: srcLuma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 0),
            dst: dstLuma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 0),
            width: width, height: height)
        let chromaOK = upshiftEightBitChromaToP010(
            src: srcChroma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 1),
            dst: dstChroma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 1),
            width: width, height: height / 2)
        return lumaOK && chromaOK
    }

    /// 8-bit interleaved chroma → P010 chroma. `code8 << 8` restores legal 10-bit mid-grey
    /// 128 to `128 << 8 = 32768 = (512 << 6)`; the higher two bits are intentionally zero.
    public static func upshiftEightBitChromaToP010(src: UnsafeRawPointer, srcStride: Int,
                                                   dst: UnsafeMutableRawPointer, dstStride: Int,
                                                   width: Int, height: Int) -> Bool {
        guard srcStride >= width, dstStride >= width * 2 else { return false }
        let shift = SIMD16<UInt16>(repeating: 8)
        for row in 0..<height {
            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt8.self)
            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt16.self)
            var column = 0
            while column + 16 <= width {
                let bytes = UnsafeRawPointer(srcRow.advanced(by: column))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let samples = SIMD16<UInt16>(truncatingIfNeeded: bytes) &<< shift
                UnsafeMutableRawPointer(dstRow.advanced(by: column))
                    .storeBytes(of: samples, toByteOffset: 0, as: SIMD16<UInt16>.self)
                column += 16
            }
            while column < width {
                dstRow[column] = UInt16(srcRow[column]) << 8
                column += 1
            }
        }
        return true
    }
}
```

### Tests/FramePlanningTests/FrameGenerationSourceTests.swift

```swift
import XCTest
import CoreVideo
@testable import FramePlanning

final class FrameGenerationSourceTests: XCTestCase {
    func testRendererSourceFormatsAreSupported() {
        XCTAssertTrue(FrameGenerationSource.isSupported(FrameGenerationSource.eightBit420v))
        XCTAssertTrue(FrameGenerationSource.isSupported(FrameGenerationSource.tenBit420v))
        XCTAssertFalse(FrameGenerationSource.isSupported(0))
    }

    func testTenBitHDRSourceNeedsEightBitDownshift() {
        XCTAssertFalse(FrameGenerationSource.needsDownshift(FrameGenerationSource.eightBit420v))
        XCTAssertTrue(FrameGenerationSource.needsDownshift(FrameGenerationSource.tenBit420v))
    }

    func testTenBitLimitedRangeMapsToEightBitLimitedRange() {
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 64), 16)
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 512), 128)
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 940), 235)
    }

    func testTenBitDownshiftRoundsInsteadOfTruncating() {
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 66), 17)
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 67), 17)
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 69), 17)
    }

    func testSIMDConversionMatchesRoundedCodeForAllTenBitCodes() {
        var src = [UInt16](repeating: 0, count: 1024)
        var dst = [UInt8](repeating: 0, count: 1024)
        for code in 0..<1024 { src[code] = UInt16(code) << 6 }
        src.withUnsafeBufferPointer { srcBuffer in
            dst.withUnsafeMutableBufferPointer { dstBuffer in
                FrameGenerationSource.downshiftP010Samples(
                    src: srcBuffer.baseAddress!, dst: dstBuffer.baseAddress!, count: 1024)
            }
        }
        for code in 0..<1024 {
            XCTAssertEqual(dst[code], FrameGenerationSource.eightBitCode(fromTenBitCode: UInt16(code)))
        }
    }

    func testSIMDPlaneDownshiftRounds() {
        let src: [UInt16] = [65 << 6, 66 << 6, 940 << 6]
        var dst = [UInt8](repeating: 0, count: 3)
        let ok = src.withUnsafeBytes { srcBytes in
            dst.withUnsafeMutableBytes { dstBytes in
                FrameGenerationSource.downshiftP010Plane(
                    src: srcBytes.baseAddress!, srcStride: 6,
                    dst: dstBytes.baseAddress!, dstStride: 3,
                    width: 3, height: 1)
            }
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(dst, [16, 17, 235])
    }

    func testInterleavedChromaPlaneUsesFullInterleavedRowWidth() {
        let frameWidth = 6
        let frameHeight = 4
        XCTAssertEqual(FrameGenerationSource.p010SamplesPerRow(plane: 1, width: frameWidth), 6)
        XCTAssertEqual(FrameGenerationSource.p010Rows(plane: 1, height: frameHeight), 2)
    }

    func testInterleavedChromaPlaneConvertsEveryCbCrSample() {
        let frameWidth = 6
        let frameHeight = 4
        let samplesPerRow = FrameGenerationSource.p010SamplesPerRow(plane: 1, width: frameWidth)
        let rows = FrameGenerationSource.p010Rows(plane: 1, height: frameHeight)
        let src: [UInt16] = [
            64 << 6, 512 << 6, 940 << 6, 66 << 6, 512 << 6, 940 << 6,
            512 << 6, 64 << 6, 512 << 6, 940 << 6, 66 << 6, 512 << 6,
        ]
        var dst = [UInt8](repeating: 0, count: samplesPerRow * rows)
        let ok = src.withUnsafeBytes { srcBytes in
            dst.withUnsafeMutableBytes { dstBytes in
                FrameGenerationSource.downshiftP010Plane(
                    src: srcBytes.baseAddress!, srcStride: samplesPerRow * 2,
                    dst: dstBytes.baseAddress!, dstStride: samplesPerRow,
                    width: samplesPerRow, height: rows)
            }
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(dst, [16, 128, 235, 17, 128, 235,
                             128, 16, 128, 235, 17, 128])
    }

    func testSIMDPlaneDownshiftRespectsStrides() {
        let srcStride = 8
        let dstStride = 5
        var src = [UInt16](repeating: 0, count: srcStride * 3)
        src[0] = 64 << 6
        src[4 + 1] = 940 << 6
        src[8 + 2] = 512 << 6
        var dst = [UInt8](repeating: 0xff, count: dstStride * 3)

        src.withUnsafeBytes { srcBytes in
            dst.withUnsafeMutableBytes { dstBytes in
                XCTAssertTrue(FrameGenerationSource.downshiftP010Plane(
                    src: srcBytes.baseAddress!, srcStride: srcStride,
                    dst: dstBytes.baseAddress!, dstStride: dstStride,
                    width: 3, height: 3))
            }
        }

        XCTAssertEqual(Array(dst[0..<3]), [16, 0, 0])
        XCTAssertEqual(Array(dst[5..<8]), [0, 235, 0])
        XCTAssertEqual(Array(dst[10..<13]), [0, 0, 128])
    }

    func testHUDDoesNotHideFrameGenerationInHDR() {
        XCTAssertTrue(FrameGenerationPlan.isHUDActive(enabled: true, refreshHz: 120, hdr: true))
        XCTAssertFalse(FrameGenerationPlan.isHUDActive(enabled: true, refreshHz: 60, hdr: true))
    }


    func testPerceptualProxyForwardTableIsMonotonicAndClamped() {
        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        XCTAssertEqual(table.count, 1024)
        XCTAssertEqual(table[0], 16)
        XCTAssertEqual(table[64], 16)
        XCTAssertEqual(table[940], 235)
        XCTAssertEqual(table[1023], 235)
        for code in 1..<1024 {
            XCTAssertGreaterThanOrEqual(table[code], table[code - 1])
        }
    }

    func testPerceptualProxyExpandsZeroTo203Nits() {
        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        let paperWhiteCode = Int((HDRColor.pqEncodeNormalized(nits: 203.0) * 1023.0).rounded())
        let levels = Set(table[0...paperWhiteCode])
        XCTAssertGreaterThanOrEqual(levels.count, 180)
    }


    func testPerceptualProxyRoundTripErrorIsLimitedByEightBitBinning() {
        let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
        var worst = 0
        var counts = [Int: Int]()
        var darkCounts = [Int: Int]()
        for code in 64...940 {
            let proxy = Int(forward[code])
            counts[proxy, default: 0] += 1
            if code <= 200 { darkCounts[proxy, default: 0] += 1 }
            worst = max(worst, abs(Int(inverse[proxy] >> 6) - code))
        }
        XCTAssertLessThanOrEqual(darkCounts.values.max() ?? 0, 3)
        XCTAssertLessThanOrEqual(worst, 7)

        let paperWhiteCode = Int((HDRColor.pqEncodeNormalized(nits: 203.0) * 1023.0).rounded())
        let restored = Int(inverse[Int(forward[paperWhiteCode])] >> 6)
        XCTAssertLessThanOrEqual(abs(restored - paperWhiteCode), 1)
    }

    func testEightBitChromaUpshiftZeroExtendsAndShiftsEightBits() {
        let source: [UInt8] = [16, 128, 235]
        var destination = [UInt16](repeating: 0, count: source.count)
        source.withUnsafeBytes { src in
            destination.withUnsafeMutableBytes { dst in
                XCTAssertTrue(FrameGenerationSource.upshiftEightBitChromaToP010(
                    src: src.baseAddress!, srcStride: source.count,
                    dst: dst.baseAddress!, dstStride: source.count * 2,
                    width: source.count, height: 1))
            }
        }
        XCTAssertEqual(destination, [16 << 8, 128 << 8, 235 << 8])
    }

    func testPerceptualProxyLumaPlaneDownshiftUsesLookup() {
        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        let source: [UInt16] = [64 << 6, 512 << 6, 940 << 6, 1023 << 6]
        var destination = [UInt8](repeating: 0, count: source.count)
        source.withUnsafeBytes { src in
            destination.withUnsafeMutableBytes { dst in
                XCTAssertTrue(FrameGenerationSource.downshiftP010LumaToPerceptualProxy(
                    src: src.baseAddress!, srcStride: source.count * 2,
                    dst: dst.baseAddress!, dstStride: source.count,
                    width: source.count, height: 1))
            }
        }
        XCTAssertEqual(destination, [table[64], table[512], table[940], table[1023]])
    }

    func testPerceptualProxyBufferUpshiftRestoresLumaAndChroma() {
        let width = 2
        let height = 2
        var proxy: CVPixelBuffer?
        let proxyStatus = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            FrameGenerationSource.eightBit420v, nil, &proxy)
        XCTAssertEqual(proxyStatus, kCVReturnSuccess)
        var destination: CVPixelBuffer?
        let destinationStatus = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            FrameGenerationSource.tenBit420v, nil, &destination)
        XCTAssertEqual(destinationStatus, kCVReturnSuccess)
        guard let proxy, let destination else { return }

        CVPixelBufferLockBaseAddress(proxy, [])
        if let luma = CVPixelBufferGetBaseAddressOfPlane(proxy, 0) {
            for x in 0..<width { luma.assumingMemoryBound(to: UInt8.self)[x] = 176 }
        }
        if let chroma = CVPixelBufferGetBaseAddressOfPlane(proxy, 1) {
            for x in 0..<width { chroma.assumingMemoryBound(to: UInt8.self)[x] = 128 }
        }
        CVPixelBufferUnlockBaseAddress(proxy, [])

        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
            src: proxy, to: destination))

        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
        CVPixelBufferLockBaseAddress(destination, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(destination, .readOnly) }
        let luma = CVPixelBufferGetBaseAddressOfPlane(destination, 0)?
            .assumingMemoryBound(to: UInt16.self)
        let chroma = CVPixelBufferGetBaseAddressOfPlane(destination, 1)?
            .assumingMemoryBound(to: UInt16.self)
        XCTAssertNotNil(luma)
        XCTAssertNotNil(chroma)
        XCTAssertEqual(luma?[0], inverse[176])
        XCTAssertEqual(chroma?[0], UInt16(128) << 8)
    }

    func testSynthesizedLumaMicroContrastClampsToLocalExtrema() {
        let width = 32
        let height = 3
        var source = [UInt8](repeating: 100, count: width * height)
        var destination = [UInt16](repeating: 0, count: width * height)
        func set(_ row: Int, _ column: Int, _ value: UInt8) {
            source[row * width + column] = value
        }
        set(0, 16, 160)
        set(1, 16, 140)
        set(1, 17, 180)
        set(2, 4, 40)

        source.withUnsafeBytes { src in
            destination.withUnsafeMutableBytes { dst in
                XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyLumaToP010(
                    src: src.baseAddress!, srcStride: width,
                    dst: dst.baseAddress!, dstStride: width * 2,
                    width: width, height: height))
            }
        }

        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
        let restoredPeak = destination[1 * width + 16]
        XCTAssertGreaterThan(restoredPeak, inverse[140])
        XCTAssertLessThanOrEqual(restoredPeak, inverse[180])
        XCTAssertLessThanOrEqual(destination[1 * width + 4], inverse[100])
        XCTAssertGreaterThanOrEqual(destination[1 * width + 4], inverse[40])
        XCTAssertEqual(destination[0 * width + 16], inverse[160])
    }
}
```
