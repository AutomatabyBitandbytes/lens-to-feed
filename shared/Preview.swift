import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Failure: Error { case invalid, source, image, emptyPixelBuffer }

func renderPreview(_ src: CGImageSource, caption: Bool = false) throws -> (CGImage, Data) {
  let buffer = NSMutableData()
  let opts: [CFString: Any] = [
    kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailFromImageAlways: true,
    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: caption ? 768 : 1280,
  ]
  guard
    let original = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
  else { throw Failure.image }
  guard
    let dest = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil)
  else { throw Failure.invalid }
  guard
    let ctx = CGContext(
      data: nil, width: original.width, height: original.height, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
  else { throw Failure.invalid }
  ctx.draw(original, in: CGRect(x: 0, y: 0, width: original.width, height: original.height))
  if let pixels = ctx.data,
    UnsafeRawBufferPointer(start: pixels, count: ctx.bytesPerRow * ctx.height).allSatisfy({
      $0 == 0
    })
  {
    throw Failure.emptyPixelBuffer
  }
  guard let image = ctx.makeImage() else { throw Failure.invalid }
  CGImageDestinationAddImage(dest, image, nil)
  guard CGImageDestinationFinalize(dest) else { throw Failure.invalid }
  return (image, buffer as Data)
}
