import FramePlanning
import XCTest

final class ViewportScalingTests: XCTestCase {
    func testFitLetterboxesWithoutCropping() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 2560, boundsHeight: 1600, backingScale: 1,
            maxTextureDimension: 16384, mode: .fit)

        XCTAssertEqual(scaling.drawableWidth, 2560)
        XCTAssertEqual(scaling.drawableHeight, 1600)
        XCTAssertEqual(scaling.contentRect, ViewportRect(x: 0, y: 80, width: 2560, height: 1440))
        XCTAssertEqual(scaling.uvScaleX, 1, accuracy: 1e-9)
        XCTAssertEqual(scaling.uvScaleY, 1, accuracy: 1e-9)
        XCTAssertEqual(scaling.uvOffsetX, 0, accuracy: 1e-9)
        XCTAssertEqual(scaling.uvOffsetY, 0, accuracy: 1e-9)
    }

    func testZoomCropsWideSourceToTallDrawable() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 2560, boundsHeight: 1600, backingScale: 1,
            maxTextureDimension: 16384, mode: .zoom)

        XCTAssertEqual(scaling.contentRect, ViewportRect(x: 0, y: 0, width: 2560, height: 1600))
        XCTAssertEqual(scaling.uvScaleX, 0.9, accuracy: 1e-9)
        XCTAssertEqual(scaling.uvScaleY, 1, accuracy: 1e-9)
        XCTAssertEqual(scaling.uvOffsetX, 0.05, accuracy: 1e-9)
        XCTAssertEqual(scaling.uvOffsetY, 0, accuracy: 1e-9)
    }

    func testStretchFillsDrawableWithoutCropping() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 2560, boundsHeight: 1600, backingScale: 1,
            maxTextureDimension: 16384, mode: .stretch)

        XCTAssertEqual(scaling.contentRect, ViewportRect(x: 0, y: 0, width: 2560, height: 1600))
        XCTAssertEqual(scaling.uvScaleX, 1, accuracy: 1e-9)
        XCTAssertEqual(scaling.uvScaleY, 1, accuracy: 1e-9)
        XCTAssertEqual(scaling.uvOffsetX, 0, accuracy: 1e-9)
        XCTAssertEqual(scaling.uvOffsetY, 0, accuracy: 1e-9)
    }

    func testDrawableSizeKeepsOddBackingPixels() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 1201, boundsHeight: 675, backingScale: 1,
            maxTextureDimension: 16384, mode: .fit)

        XCTAssertEqual(scaling.drawableWidth, 1201)
        XCTAssertEqual(scaling.drawableHeight, 675)
    }

    func testDrawableSizeClampsMaxDimensionAndPreservesAspect() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 6000, boundsHeight: 4000, backingScale: 1,
            maxTextureDimension: 4096, mode: .fit)

        XCTAssertEqual(scaling.drawableWidth, 4096)
        XCTAssertEqual(scaling.drawableHeight, 2731)
    }

    func testDownscaledViewportBypassesCas() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 960, boundsHeight: 540, backingScale: 1,
            maxTextureDimension: 16384, mode: .fit)

        XCTAssertEqual(scaling.casStrengthScale, 0)
    }

    func testFullSizeViewportKeepsCas() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 1920, boundsHeight: 1080, backingScale: 1,
            maxTextureDimension: 16384, mode: .fit)

        XCTAssertEqual(scaling.casStrengthScale, 1)
    }

    func testScalingModeLabelsMatchSettingsChoices() {
        XCTAssertEqual(ScalingMode.allCases.map(\.label), ["Fit", "Zoom", "Stretch"])
        XCTAssertEqual(ScalingMode.fit.rawValue, "fit")
        XCTAssertEqual(ScalingMode.zoom.rawValue, "zoom")
        XCTAssertEqual(ScalingMode.stretch.rawValue, "stretch")
    }
    func testDownscaledViewportUsesLinearFallback() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 960, boundsHeight: 540, backingScale: 1,
            maxTextureDimension: 16384, mode: .fit)

        XCTAssertFalse(scaling.usesEwaUpscaling)
    }

    func testUpscaledViewportUsesEwa() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 2560, boundsHeight: 1600, backingScale: 1,
            maxTextureDimension: 16384, mode: .fit)

        XCTAssertTrue(scaling.usesEwaUpscaling)
    }
    func testZoomCropCanStillUpscaleTheVisibleSourceRegion() {
        let scaling = ViewportScaling(
            sourceWidth: 1920, sourceHeight: 1080,
            boundsWidth: 1600, boundsHeight: 1200, backingScale: 1,
            maxTextureDimension: 16384, mode: .zoom)

        XCTAssertTrue(scaling.usesEwaUpscaling)
    }

}
