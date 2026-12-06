import Foundation
import VideoToolbox
import CoreMedia

guard let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: 1920, frameHeight: 1080, numberOfInterpolatedFrames: 1) else { print("config nil"); exit(1) }
print("supported", VTLowLatencyFrameInterpolationConfiguration.isSupported)
print("config", c.frameWidth, c.frameHeight, c.numberOfInterpolatedFrames, c.spatialScaleFactor)
print("formats", c.supportedPixelFormats)
print("source attrs", c.sourcePixelBufferAttributes)
print("dest attrs", c.destinationPixelBufferAttributes)
if #available(macOS 27.0, *) { print("max dim 1", VTLowLatencyFrameInterpolationConfiguration.maximumDimension(forSpatialScaleFactor: 1) as Any) }
if #available(macOS 27.0, *) { print("max pix 1", VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 1) as Any) }
if #available(macOS 27.0, *) { print("max dim 2", VTLowLatencyFrameInterpolationConfiguration.maximumDimension(forSpatialScaleFactor: 2) as Any) }
if #available(macOS 27.0, *) { print("max pix 2", VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 2) as Any) }
