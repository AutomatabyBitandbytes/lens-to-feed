import CoreLocation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

func emit(_ object: Any) throws {
  let data = try JSONSerialization.data(withJSONObject: object)
  FileHandle.standardOutput.write(data)
}
let args = CommandLine.arguments
func run() throws {
  if args[1] == "distances" {
    let paths = try JSONDecoder().decode(
      [String].self, from: FileHandle.standardInput.readDataToEndOfFile())
    let prints = try paths.map { path -> VNFeaturePrintObservation in
      guard
        let p = try NSKeyedUnarchiver.unarchivedObject(
          ofClass: VNFeaturePrintObservation.self,
          from: Data(contentsOf: URL(fileURLWithPath: path)))
      else { throw Failure.invalid }
      return p
    }
    var rows = [[Float]]()
    for i in prints.indices {
      var row = [Float]()
      for j in 0..<i {
        var d: Float = 0
        try prints[i].computeDistance(&d, to: prints[j])
        row.append(d)
      }
      rows.append(row)
    }
    try emit(rows)
    return
  }
  if args[1] == "geo" {
    let geo = CLGeocoder()
    geo.reverseGeocodeLocation(CLLocation(latitude: Double(args[2])!, longitude: Double(args[3])!))
    { places, _ in
      if let p = places?.first {
        try? emit([
          "city": p.locality ?? "", "region": p.administrativeArea ?? "",
          "country": p.country ?? "",
        ])
      } else {
        try? emit([String: String]())
      }
      exit(0)
    }
    RunLoop.main.run()
    return
  }
  let buffer = NSMutableData()
  let caption = args[1] == "caption"
  let url = URL(fileURLWithPath: args[caption ? 2 : 1])
  let opts: [CFString: Any] = [
    kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailFromImageAlways: true,
    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: caption ? 768 : 1280,
  ]
  guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw Failure.source }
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
  if caption {
    FileHandle.standardOutput.write(buffer as Data)
    return
  }
  try buffer.write(to: URL(fileURLWithPath: args[2]), options: .atomic)
  let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]
  var result = [String: Any]()
  if let exif = meta?["{Exif}"] as? [String: Any] { result["captured"] = exif["DateTimeOriginal"] }
  if let g = meta?["{GPS}"] as? [String: Any], let lat = g["Latitude"] as? Double,
    let lon = g["Longitude"] as? Double
  {
    result["gps"] = [
      abs(lat) * (g["LatitudeRef"] as? String == "S" ? -1 : 1),
      abs(lon) * (g["LongitudeRef"] as? String == "W" ? -1 : 1),
    ]
  }
  let handler = VNImageRequestHandler(cgImage: image)
  let score = VNCalculateImageAestheticsScoresRequest()
  let feature = VNGenerateImageFeaturePrintRequest()
  if ProcessInfo.processInfo.environment["CURATOR_CPU"] == "1" {
    score.usesCPUOnly = true
    feature.usesCPUOnly = true
  }
  do {
    try handler.perform([score])
    if let s = score.results?.first {
      result["raw_score"] = s.overallScore
      result["is_utility"] = s.isUtility
    }
  } catch { result["score_error"] = error.localizedDescription }
  do {
    try handler.perform([feature])
    if let f = feature.results?.first {
      try NSKeyedArchiver.archivedData(withRootObject: f, requiringSecureCoding: true).write(
        to: URL(fileURLWithPath: args[3]), options: .atomic)
      result["feature"] = true
    }
  } catch { result["feature_error"] = error.localizedDescription }
  try emit(result)
}
enum Failure: Error { case invalid, source, image, emptyPixelBuffer }
do { try run() } catch {
  fputs("\(error)\n", stderr)
  exit(1)
}
