import Metal
import RenderShaders
import XCTest
import simd

/// Regression for the `chromaBicubic` luma-weight collapse: constant chroma plus a white luma
/// line must stay magenta, not turn green, and the adjacent rows must not pick up the line's luma.
final class ClearChromaRegressionTests: XCTestCase {
    private struct ClearUniforms {
        var matrix: simd_float3x3
        var offset: simd_float3
        var chroma: simd_float4
        var scale: Float
        var hdr: Float
        var cleanup: Float
        var restorationMode: UInt32
        var restorationStrength: Float
    }

    func testConstantChromaWhiteLineStaysMagenta() throws {
        try assertConstantChroma(width: 16, height: 16, whiteRow: 8)
    }

    func testConstantChroma1080pRows308to310() throws {
        try assertConstantChroma(width: 1920, height: 1080, whiteRow: 309)
    }

    func testTinyRestoreStrengthDoesNotJumpDeband() throws {
        let off = try renderRamp(width: 32, height: 32, mode: 0, strength: 0)
        let zero = try renderRamp(width: 32, height: 32, mode: 1, strength: 0)
        let tiny = try renderRamp(width: 32, height: 32, mode: 1, strength: 0.001)
        XCTAssertEqual(zero, off, "strength=0 must be exactly Off")

        var maxDelta = 0
        var index = 0
        while index < off.count {
            for channel in 0..<3 {
                maxDelta = max(maxDelta, abs(Int(off[index + channel]) - Int(tiny[index + channel])))
            }
            index += 4
        }
        XCTAssertLessThanOrEqual(maxDelta, 1,
                                  "strength 0.001 jumped the deband by \(maxDelta) codes")
    }


    private func assertConstantChroma(width: Int, height: Int, whiteRow: Int) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let library = try device.makeLibrary(
            source: renderShaderSource + clearShaderSource, options: nil)
        let vertex = try XCTUnwrap(library.makeFunction(name: "vmain"))
        let fragment = try XCTUnwrap(library.makeFunction(name: "clearfrag"))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

        let chromaWidth = width / 2
        let chromaHeight = height / 2
        let luma = try makeTexture(device, format: .r8Unorm, width: width, height: height,
                                   usage: .shaderRead)
        let chroma = try makeTexture(device, format: .rg8Unorm, width: chromaWidth,
                                     height: chromaHeight, usage: .shaderRead)
        let output = try makeTexture(device, format: .rgba8Unorm, width: width, height: height,
                                     usage: [.shaderRead, .renderTarget])

        var lumaBytes = [UInt8](repeating: 142, count: width * height)
        for x in 0..<width {
            lumaBytes[whiteRow * width + x] = 235
        }
        lumaBytes.withUnsafeBytes { bytes in
            luma.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                         withBytes: bytes.baseAddress!, bytesPerRow: width)
        }

        var chromaBytes = [UInt8](repeating: 0, count: chromaWidth * chromaHeight * 2)
        for index in stride(from: 0, to: chromaBytes.count, by: 2) {
            chromaBytes[index] = 134
            chromaBytes[index + 1] = 134
        }
        chromaBytes.withUnsafeBytes { bytes in
            chroma.replace(region: MTLRegionMake2D(0, 0, chromaWidth, chromaHeight), mipmapLevel: 0,
                           withBytes: bytes.baseAddress!, bytesPerRow: width)
        }

        let forward = (0..<4096).map { Float($0) / 4095.0 }
        let forwardBuffer = try XCTUnwrap(device.makeBuffer(
            bytes: forward, length: 4096 * MemoryLayout<Float>.stride, options: .storageModeShared))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let encoder = try XCTUnwrap(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        encoder.setViewport(MTLViewport(originX: 0, originY: 0,
                                        width: Double(width), height: Double(height),
                                        znear: 0, zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(luma, index: 0)
        encoder.setFragmentTexture(chroma, index: 1)
        var uniforms = ClearUniforms(
            matrix: fullRangeBT709(),
            offset: simd_float3(0, 128.0 / 255.0, 128.0 / 255.0),
            chroma: simd_float4(0.25, 0, 0, 0),
            scale: 1,
            hdr: 0,
            cleanup: 0,
            restorationMode: 0,
            restorationStrength: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ClearUniforms>.stride, index: 0)
        encoder.setFragmentBuffer(forwardBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        var raw = [UInt8](repeating: 0, count: width * height * 4)
        raw.withUnsafeMutableBytes { bytes in
            output.getBytes(bytes.baseAddress!, bytesPerRow: width * 4,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }

        let sampleX = width >= 100 ? 200 : 2
        func pixel(_ y: Int) -> (Int, Int, Int) {
            let index = (y * width + sampleX) * 4
            return (Int(raw[index]), Int(raw[index + 1]), Int(raw[index + 2]))
        }

        let white = pixel(whiteRow)
        XCTAssertLessThanOrEqual(white.1, white.0,
                                 "white line turned green at row \(whiteRow): \(white)")
        XCTAssertLessThanOrEqual(white.1, white.2,
                                 "white line turned green at row \(whiteRow): \(white)")

        for y in [whiteRow - 1, whiteRow + 1] {
            let background = pixel(y)
            XCTAssertLessThan(background.1, 200,
                              "background row \(y) picked up white-line luma: \(background)")
            XCTAssertLessThanOrEqual(background.1, background.0,
                                     "background row \(y) turned green: \(background)")
            XCTAssertLessThanOrEqual(background.1, background.2,
                                     "background row \(y) turned green: \(background)")
        }
    }

    /// Renders a quantized ramp with constant chroma. `mode` and `strength` are passed straight
    /// through to `clearfrag`, so the test exercises the real fragment pipeline.
    private func renderRamp(width: Int, height: Int, mode: UInt32,
                            strength: Float) throws -> [UInt8] {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let library = try device.makeLibrary(
            source: renderShaderSource + clearShaderSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try XCTUnwrap(library.makeFunction(name: "vmain"))
        descriptor.fragmentFunction = try XCTUnwrap(library.makeFunction(name: "clearfrag"))
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

        let chromaWidth = width / 2
        let chromaHeight = height / 2
        let luma = try makeTexture(device, format: .r8Unorm, width: width, height: height,
                                   usage: .shaderRead)
        let chroma = try makeTexture(device, format: .rg8Unorm, width: chromaWidth,
                                     height: chromaHeight, usage: .shaderRead)
        let output = try makeTexture(device, format: .rgba8Unorm, width: width, height: height,
                                     usage: [.shaderRead, .renderTarget])

        var lumaBytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let value = UInt8(130 + (y * 5) / 16)
            for x in 0..<width { lumaBytes[y * width + x] = value }
        }
        lumaBytes.withUnsafeBytes { bytes in
            luma.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                         withBytes: bytes.baseAddress!, bytesPerRow: width)
        }
        let chromaBytes = [UInt8](repeating: 134, count: chromaWidth * chromaHeight * 2)
        chromaBytes.withUnsafeBytes { bytes in
            chroma.replace(region: MTLRegionMake2D(0, 0, chromaWidth, chromaHeight),
                           mipmapLevel: 0, withBytes: bytes.baseAddress!,
                           bytesPerRow: chromaWidth * 2)
        }

        let forward = (0..<4096).map { Float($0) / 4095.0 }
        let forwardBuffer = try XCTUnwrap(device.makeBuffer(
            bytes: forward, length: 4096 * MemoryLayout<Float>.stride, options: .storageModeShared))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let encoder = try XCTUnwrap(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        encoder.setViewport(MTLViewport(originX: 0, originY: 0,
                                        width: Double(width), height: Double(height),
                                        znear: 0, zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(luma, index: 0)
        encoder.setFragmentTexture(chroma, index: 1)
        var uniforms = ClearUniforms(
            matrix: fullRangeBT709(),
            offset: simd_float3(0, 128.0 / 255.0, 128.0 / 255.0),
            chroma: simd_float4(0.25, 0, 0, 0),
            scale: 1, hdr: 0, cleanup: 0,
            restorationMode: mode, restorationStrength: strength)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ClearUniforms>.stride, index: 0)
        encoder.setFragmentBuffer(forwardBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        var raw = [UInt8](repeating: 0, count: width * height * 4)
        raw.withUnsafeMutableBytes { bytes in
            output.getBytes(bytes.baseAddress!, bytesPerRow: width * 4,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return raw
    }

    private func makeTexture(_ device: MTLDevice, format: MTLPixelFormat,
                             width: Int, height: Int,
                             usage: MTLTextureUsage) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .shared
        return try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    }

    private func fullRangeBT709() -> simd_float3x3 {
        let kr: Float = 0.2126
        let kb: Float = 0.0722
        let kg: Float = 1 - kr - kb
        return simd_float3x3(columns: (
            simd_float3(1, 1, 1),
            simd_float3(0, -2 * (1 - kb) * kb / kg, 2 * (1 - kb)),
            simd_float3(2 * (1 - kr), -2 * (1 - kr) * kr / kg, 0)))
    }
}
