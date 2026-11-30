import Metal
import RenderShaders
import XCTest

final class ShaderCompileTests: XCTestCase {
    func testLiveShaderLibraryCompiles() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        XCTAssertNoThrow(try device.makeLibrary(
            source: renderShaderSource + clearShaderSource, options: nil))
    }
}
