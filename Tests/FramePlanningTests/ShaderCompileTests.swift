import Metal
import RenderShaders
import XCTest

final class ShaderCompileTests: XCTestCase {
    func testLiveShaderLibraryCompiles() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let library = try device.makeLibrary(
            source: renderShaderSource + clearShaderSource + clampedCasShaderSource, options: nil)
        XCTAssertTrue(library.functionNames.contains("clearfrag"))
        XCTAssertTrue(library.functionNames.contains("clampedCasFrag"))
        XCTAssertFalse(library.functionNames.contains("restorationLuma"))
    }

    private enum CasFixture {
        static let width = 5
        static let height = 5
        static let dark: [Float] = [0.05, 0.10, 0.15, 1]
        static let mid: [Float] = [0.30, 0.35, 0.40, 1]
        static let bright: [Float] = [0.80, 0.75, 0.70, 1]

        static var pixels: [Float] {
            var out = [Float](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let sample = y == 2 && x == 2 ? mid : (y == 2 && x == 3 ? bright : dark)
                    for c in 0..<4 { out[(y * width + x) * 4 + c] = sample[c] }
                }
            }
            return out
        }
    }

    private func makeCasTexture(_ device: MTLDevice, pixels: [Float]) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: CasFixture.width, height: CasFixture.height,
            mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw XCTSkip("Metal texture unavailable")
        }
        var bits = [UInt16](repeating: 0, count: pixels.count)
        for i in pixels.indices { bits[i] = Float16(pixels[i]).bitPattern }
        texture.replace(region: MTLRegionMake2D(0, 0, CasFixture.width, CasFixture.height),
                        mipmapLevel: 0, withBytes: bits,
                        bytesPerRow: CasFixture.width * 8)
        return texture
    }

    private func runClampedCas(_ device: MTLDevice, input: MTLTexture,
                               strength: Float) throws -> [UInt16] {
        let library = try device.makeLibrary(
            source: renderShaderSource + clearShaderSource + clampedCasShaderSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vmain")
        descriptor.fragmentFunction = library.makeFunction(name: "clampedCasFrag")
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let output = try makeCasTexture(device, pixels: [Float](
            repeating: 0, count: CasFixture.width * CasFixture.height * 4))
        guard let queue = device.makeCommandQueue(), let buffer = queue.makeCommandBuffer() else {
            throw XCTSkip("Metal command queue unavailable")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(input, index: 0)
        var uniform = strength
        encoder.setFragmentBytes(&uniform, length: MemoryLayout<Float>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()

        var bits = [UInt16](repeating: 0, count: CasFixture.width * CasFixture.height * 4)
        bits.withUnsafeMutableBytes { raw in
            output.getBytes(raw.baseAddress!, bytesPerRow: CasFixture.width * 8,
                            from: MTLRegionMake2D(0, 0, CasFixture.width, CasFixture.height),
                            mipmapLevel: 0)
        }
        return bits
    }

    func testClampedCasPreservesChromaAndLocalRange() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let input = try makeCasTexture(device, pixels: CasFixture.pixels)
        let output = try runClampedCas(device, input: input, strength: 1)
        let center = (2 * CasFixture.width + 2) * 4
        let values = (0..<3).map { Float(Float16(bitPattern: output[center + $0])) }

        XCTAssertGreaterThanOrEqual(values[0], CasFixture.dark[0])
        XCTAssertLessThanOrEqual(values[0], CasFixture.bright[0])
        XCTAssertGreaterThanOrEqual(values[1], CasFixture.dark[1])
        XCTAssertLessThanOrEqual(values[1], CasFixture.bright[1])
        XCTAssertGreaterThanOrEqual(values[2], CasFixture.dark[2])
        XCTAssertLessThanOrEqual(values[2], CasFixture.bright[2])
        XCTAssertEqual(values[0] - values[1],
                       CasFixture.mid[0] - CasFixture.mid[1], accuracy: 0.002)
        XCTAssertEqual(values[1] - values[2],
                       CasFixture.mid[1] - CasFixture.mid[2], accuracy: 0.002)
    }

    func testClampedCasStrengthZeroIsExactIdentity() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let pixels = CasFixture.pixels
        let input = try makeCasTexture(device, pixels: pixels)
        let output = try runClampedCas(device, input: input, strength: 0)
        var expected = [UInt16](repeating: 0, count: pixels.count)
        for i in pixels.indices { expected[i] = Float16(pixels[i]).bitPattern }

        XCTAssertEqual(output, expected)
    }

    func testClampedCasDoesNotBrightenDarkCenterOnBrightEdge() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        var pixels = [Float](repeating: 0.235, count: CasFixture.width * CasFixture.height * 4)
        let center = (2 * CasFixture.width + 2) * 4
        for channel in 0..<4 { pixels[center + channel] = 0.0001 }
        let input = try makeCasTexture(device, pixels: pixels)
        let output = try runClampedCas(device, input: input, strength: 1)

        let out = (0..<3).map { Float(Float16(bitPattern: output[center + $0])) }
        let outLuma = out[0] * 0.2126 + out[1] * 0.7152 + out[2] * 0.0722
        XCTAssertLessThanOrEqual(outLuma, 0.0001 + 0.0002)
    }
}
