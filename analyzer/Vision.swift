import CoreLocation
import Foundation
import ImageIO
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
  let caption = args[1] == "caption"
  let url = URL(fileURLWithPath: args[caption ? 2 : 1])
  guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw Failure.source }
  let (image, buffer) = try renderPreview(src, caption: caption)
  if caption {
    FileHandle.standardOutput.write(buffer)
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
@main
struct VisionCLI {
  static func main() {
    do { try run() } catch {
      fputs("\(error)\n", stderr)
      exit(1)
    }
  }
}
