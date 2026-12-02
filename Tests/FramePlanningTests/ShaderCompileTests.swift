import Metal
import RenderShaders
import XCTest

final class ShaderCompileTests: XCTestCase {
    func testLiveShaderLibraryCompiles() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let library = try device.makeLibrary(
            source: renderShaderSource + clearShaderSource, options: nil)
        XCTAssertTrue(library.functionNames.contains("clearfrag"))
        XCTAssertFalse(library.functionNames.contains("restorationLuma"))
    }
}
