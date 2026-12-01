🥷 # HDR 帧生成感知代理平滑化：移除微反差与 k=1.1 有理肩部曲线

日期：2026-12-01

## 结论

本轮只修改 `Sources/FramePlanning/FrameGenerationSource.swift` 与 `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`。`FrameGenerationSource.swift` 与对应测试文件目前是未跟踪文件，因此 `git diff -- <paths>` 为空，本文用完整当前源码替代 diff，确保报告自包含。

没有 `commit`。HEAD 仍是 `161be7e fix(hdr): finalize HDR color and text-edge pipeline`。

实机结论仍待你确认。已打包 `build/PS5Stream.app`，需要在真实 PS5 HDR10 加 `Frame generation`、VSync 开启下确认白字和白色高亮区域是否干净无噪点，同时确认帧率与无闪动没有回退。

## 用户给定的根因

上一版在白字和白色高亮区域产生大量脏噪点，且运动画面偏软。根因不是推测，来自你的实测定位：

1. `upshiftPerceptualProxyLumaToP010` 在 8-bit 代理域做 3×3 锐化，放大 H.265 压缩噪点与 `±1` 量化抖动，再经逆向 LUT 拉伸和 `Clear 4K` 的 `2.2×` HDR RCAS 二次锐化，形成白字内部的脏斑。线性运动模糊边缘的 `c - avg4 ≈ 0`，因此 3×3 锐化也没有恢复真实运动细节。
2. `k = 2.6` 曲线对白字压缩过狠，每个 8-bit 台阶跨 7 到 14 个 10-bit 码值。人工设置 `table[201] = 594 << 6` 又制造 `584 → 594 → 599` 亮度跳变。

## 改动范围

保持以下版本完全不动：

- SDR `d25cda2`
- 帧生成调度 `e335162`
- 已封板 HDR 渲染 `161be7e`

只改动两个文件：

- `Sources/FramePlanning/FrameGenerationSource.swift`
- `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`

## 实现内容

### 1. 删除 8-bit 预锐化

`upshiftPerceptualProxyLumaToP010` 现在只做逆向 LUT：

- 删除 `upRow`、`downRow`、`leftBytes`、`rightBytes`、四角邻域加载。
- 删除 `avg4`、`sharpened`、`localBounds`、`simd_min`、`simd_max` 与 3×3 极值钳位。
- 每个像素的值只由其自身 8-bit 代理码和 `perceptualProxyToPQ10BitTable()` 决定。
- SIMD16 只用于批量查表写入，不改变像素值。尾部不足 16 个样本时用标量查表。

这样 VT 量化抖动和 H.265 噪点不会在插帧输出阶段被二次放大，4K 锐化统一交给后端 `Clear 4K` 的 EWA 加 RCAS。

### 2. 换成平滑的 k = 1.1 有理肩部曲线

前向表（`64 < code10 < 940`）：

`t = (code10 - 64) / 876.0`

`u = 2.1 * t / (1.0 + 1.1 * t)`

`code8 = clamp(round(16 + 219 * u), 16, 235)`

逆向表（`16 < code8 < 235`）：

`u = (code8 - 16) / 219.0`

`t = u / (2.1 - 1.1 * u)`

`code10 = clamp(round(64 + 876 * t), 64, 940) << 6`

删除了 `table[201] = 594 << 6`。纸白 594 由解析逆自然还原为 594，误差 0 LSB。

计算结果：

| 指标 | 结果 |
| --- | --- |
| `0..203 nits` 的 8-bit 台阶数 | 168 |
| `64...200` 暗部最大 bin | 3 |
| `64...940` 最大往返误差 | 4 LSB |
| 纸白 594 往返 | 594，误差 0 LSB |

### 3. 测试更新

删除 `testSynthesizedLumaMicroContrastClampsToLocalExtrema`。

更新与新增断言：

- 前向表单调、两端钳位。
- `0..203 nits` 台阶数 `>= 165`。
- 暗部最大 bin `<= 3`。
- 全范围最大往返误差 `<= 4 LSB`。
- 纸白 594 往返误差 `0 LSB`。
- `CVPixelBuffer` 上变换仍验证亮度查表和色度左移 8 位。

## TDD 过程

先改测试再改实现。

RED：

- 聚焦测试 `swift test --filter FrameGenerationSourceTests` 失败。
- 失败点：`testPerceptualProxyRoundTripErrorIsLimitedByEightBitBinning`，`XCTAssertLessThanOrEqual failed: ("7") is greater than ("4")`。
- 此时旧曲线 worst 为 7 LSB，`k = 2.6` 不满足新门槛。

GREEN：

- 实现 k = 1.1 曲线和纯逆查表后，聚焦测试全绿。
- 全量 `swift test` 通过，最终聚合结果 `Test Suite 'All tests' passed`，`Executed 65 tests, with 0 failures`。
- 构建阶段出现 Homebrew OpenSSL、miniupnpc、libevent、nghttp2 对 macOS 27 目标库与链接目标 macOS 26 的版本警告，属于本机依赖环境问题，不是本轮代码错误。

## 复核

运行两个独立 reviewer：

- 逻辑复核：未发现缺陷，置信度 0.96。确认 LUT 公式、端点钳位、无人工 snap、纯 LUT 上变换、SIMD 边界与测试断言都符合要求。
- 风格复核：发现 3 个 P3 问题，已全部修复：
  - `Sources/FramePlanning/FrameGenerationSource.swift:99` 的 “perceptual gamma proxy” 改成 “perceptual proxy”。
  - `Sources/FramePlanning/FrameGenerationSource.swift:117-119` 的续行缩进对齐。
  - `Tests/FramePlanningTests/FrameGenerationSourceTests.swift` 两处多余空行删除。

风格修复后需要重新跑检查才能作为最终结果，见“最终验证”一节。

## 最终验证

最终检查在风格修复后运行：

- `swift test`：全绿，`65 tests, 0 failures`。
- `git diff --check`：干净。
- `pgrep -x PS5Stream`：无旧进程。
- `Tools/make-app.sh`：成功，`build/PS5Stream.app`，build 57。
- 可执行 UUID：`25b9e900-1ee5-59da-a68f-5ae21e3dfeb7`。
- 签名：仅替换现有签名。
- HEAD：`161be7e`，无新提交。

## 待实机确认

请在真实 PS5 HDR10 环境用 `build/PS5Stream.app` 验证：

1. 白字内部是否干净，无脏斑和噪点。
2. 白色高亮区域是否连续，无 `584 → 594 → 599` 式亮度跳变。
3. 开启 `Frame generation`、VSync 开启时是否仍稳定 `118–120 FPS`。
4. 静止与运动切换是否无闪动。
5. 运动画面清晰度是否较上一版改善。

已知物理限制：Apple 的 8-bit `420v` 插帧接口固定了信息量上限，HDR 120 FPS 的绝对锐度仍会略逊于原生 10-bit 60 FPS HDR `161be7e`。这是接口约束，不是本轮代码缺陷。

---

## `Sources/FramePlanning/FrameGenerationSource.swift` 完整源码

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

    /// Maps limited-range P010 luma codes to a smooth perceptual proxy for VT interpolation.
    /// The rational shoulder `2.1t / (1 + 1.1t)` gives 168 eight-bit steps from 0 to 203 nits.
    public static func pq10BitToPerceptualProxyTable() -> [UInt8] {
        (0..<1024).map { code in
            guard code > 64 && code < 940 else { return code <= 64 ? 16 : 235 }
            let t = Double(code - 64) / 876.0
            let u = 2.1 * t / (1.0 + 1.1 * t)
            return UInt8(min(235, max(16, Int((16.0 + 219.0 * u).rounded()))))
        }
    }

    /// Exact analytic inverse of `u = 2.1t / (1 + 1.1t)`, quantized to limited-range P010.
    public static func perceptualProxyToPQ10BitTable() -> [UInt16] {
        (0..<256).map { code -> UInt16 in
            guard code > 16 && code < 235 else { return (code <= 16 ? 64 : 940) << 6 }
            let u = Double(code - 16) / 219.0
            let t = u / (2.1 - 1.1 * u)
            return UInt16(min(940, max(64, Int((64.0 + 876.0 * t).rounded())))) << 6
        }
    }

    /// P010 luma plane → 8-bit perceptual proxy luma plane.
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

    /// 8-bit proxy luma → P010 luma using the inverse perceptual LUT only.
    public static func upshiftPerceptualProxyLumaToP010(src: UnsafeRawPointer, srcStride: Int,
                                                        dst: UnsafeMutableRawPointer, dstStride: Int,
                                                        width: Int, height: Int) -> Bool {
        guard width > 0, height > 0, srcStride >= width, dstStride >= width * 2 else { return false }
        let table = perceptualProxyToPQ10BitTable()
        for row in 0..<height {
            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt8.self)
            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt16.self)
            var column = 0
            while column + 15 < width {
                let source = UnsafeRawPointer(srcRow.advanced(by: column)).loadUnaligned(as: SIMD16<UInt8>.self)
                var converted = SIMD16<UInt16>(repeating: 0)
                for lane in 0..<16 {
                    converted[lane] = table[Int(source[lane])]
                }
                UnsafeMutableRawPointer(dstRow.advanced(by: column)).storeBytes(of: converted, as: SIMD16<UInt16>.self)
                column += 16
            }
            while column < width {
                dstRow[column] = table[Int(srcRow[column])]
                column += 1
            }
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

---

## `Tests/FramePlanningTests/FrameGenerationSourceTests.swift` 完整源码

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
        XCTAssertGreaterThanOrEqual(levels.count, 165)
    }

    func testPerceptualProxyRoundTripErrorIsLimitedByEightBitBinning() {
        let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
        var worst = 0
        var darkCounts = [Int: Int]()
        for code in 64...940 {
            let proxy = Int(forward[code])
            if code <= 200 { darkCounts[proxy, default: 0] += 1 }
            worst = max(worst, abs(Int(inverse[proxy] >> 6) - code))
        }
        XCTAssertLessThanOrEqual(darkCounts.values.max() ?? 0, 3)
        XCTAssertLessThanOrEqual(worst, 4)

        let paperWhiteCode = 594
        let restored = Int(inverse[Int(forward[paperWhiteCode])] >> 6)
        XCTAssertEqual(restored, paperWhiteCode)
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

}
```
