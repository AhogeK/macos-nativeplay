import Foundation
import VideoToolbox
import Metal
import MetalFX

print("lowLatencySupported", VTLowLatencySuperResolutionScalerConfiguration.isSupported)
if let maxDims = VTLowLatencySuperResolutionScalerConfiguration.maximumDimensions {
    print("lowLatencyMaxDimensions", maxDims.width, maxDims.height)
}
for (w, h) in [(1920, 1080), (1280, 720), (960, 540), (3840, 2160)] {
    print("lowLatencyScales", w, h,
          VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: w, frameHeight: h))
}
for sf in [1.5, 2.0] {
    print("lowLatencyLimit", sf,
          VTLowLatencySuperResolutionScalerConfiguration.maximumDimension(forSpatialScaleFactor: Float(sf)) ?? -1,
          VTLowLatencySuperResolutionScalerConfiguration.maximumPixelCount(forSpatialScaleFactor: Float(sf)) ?? -1)
}
let low = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: 1280, frameHeight: 720, scaleFactor: 1.5)
print("lowLatencyConfig", "ok", low.supportedPixelFormats, low.scaleFactor)
print("lowLatencySourceAttrs", low.sourcePixelBufferAttributes)
print("lowLatencyDestAttrs", low.destinationPixelBufferAttributes)

print("superResolutionSupportedScales", VTSuperResolutionScalerConfiguration.supportedScaleFactors)
for (w, h) in [(1920, 1080), (1280, 720), (960, 540)] {
    if let cfg = VTSuperResolutionScalerConfiguration(
        frameWidth: w, frameHeight: h, scaleFactor: 4,
        inputType: .video, usePrecomputedFlow: false,
        qualityPrioritization: .normal, revision: .revision1
    ) {
        print("superResolutionConfig", w, h, "ok", cfg.configurationModelStatus.rawValue, cfg.supportedPixelFormats)
        print("superResolutionDest", w, h, cfg.destinationPixelBufferAttributes)
    } else {
        print("superResolutionConfig", w, h, "nil")
    }
}
print("opticalFlowSupported", VTOpticalFlowConfiguration.isSupported)
if let flow = VTOpticalFlowConfiguration(frameWidth: 1920, frameHeight: 1080,
                                         qualityPrioritization: .quality, revision: .revision1) {
    print("opticalFlowConfig", "ok", flow.supportedPixelFormats)
} else {
    print("opticalFlowConfig nil")
}

let device = MTLCreateSystemDefaultDevice()!
print("metalDevice", device.name)
print("spatialSupported", MTLFXSpatialScalerDescriptor.supportsDevice(device))
print("temporalSupported", MTLFXTemporalScalerDescriptor.supportsDevice(device))
print("temporalScaleRange",
      MTLFXTemporalScalerDescriptor.supportedInputContentMinScale(device: device),
      MTLFXTemporalScalerDescriptor.supportedInputContentMaxScale(device: device))

for (name, color, output, mode) in [
    ("spatial-rgba16f-hdr", MTLPixelFormat.rgba16Float, MTLPixelFormat.rgba16Float, MTLFXSpatialScalerColorProcessingMode.hdr),
    ("spatial-bgra8-srgb", MTLPixelFormat.bgra8Unorm, MTLPixelFormat.bgra8Unorm, MTLFXSpatialScalerColorProcessingMode.perceptual),
    ("spatial-rgba16f-linear", MTLPixelFormat.rgba16Float, MTLPixelFormat.rgba16Float, MTLFXSpatialScalerColorProcessingMode.linear),
] {
    let d = MTLFXSpatialScalerDescriptor()
    d.colorTextureFormat = color
    d.outputTextureFormat = output
    d.inputWidth = 1920
    d.inputHeight = 1080
    d.outputWidth = 4112
    d.outputHeight = 2313
    d.colorProcessingMode = mode
    print(name, d.makeSpatialScaler(device: device) != nil)
}

let td = MTLFXTemporalScalerDescriptor()
td.colorTextureFormat = .rgba16Float
td.depthTextureFormat = .depth32Float
td.motionTextureFormat = .rg16Float
td.outputTextureFormat = .rgba16Float
td.inputWidth = 1920
td.inputHeight = 1080
td.outputWidth = 4112
td.outputHeight = 2313
td.isAutoExposureEnabled = false
print("temporal-rgba16f", td.makeTemporalScaler(device: device) != nil)
