import Foundation

typealias Object = [String: Any]
struct Problem: LocalizedError {
  let message: String
  init(_ text: String) { message = text }
  var errorDescription: String? { message }
}

final class Project {
  let folder: URL
  var analysis: Data
  let projectID: String
  var thumbnails = [String: URL]()
  var originals = [String: (URL, String)]()
  var missing = [String]()
  var noPreview = [String]()
  var legacyDraft: Data?
  var legacy = false

  init(_ url: URL) throws {
    guard url.hasDirectoryPath || ["project.json", "analysis.json"].contains(url.lastPathComponent)
    else {
      throw Problem("Choose project.json or an older analysis.json file.")
    }
    folder = (url.hasDirectoryPath ? url : url.deletingLastPathComponent())
      .resolvingSymlinksInPath()
    let current = folder.appendingPathComponent("project.json")
    legacy = !FileManager.default.fileExists(atPath: current.path)
    let file = legacy ? folder.appendingPathComponent("analysis.json") : current
    analysis = try Data(contentsOf: file)
    guard let doc = try JSONSerialization.jsonObject(with: analysis) as? Object,
      doc["schema_version"] as? String == "1.0", let id = doc["project_id"] as? String,
      let images = doc["images"] as? [Object], doc[legacy ? "suggested_posts" : "posts"] is [Object]
    else {
      throw Problem("This file is not a supported Photo Curator analysis.")
    }
    projectID = id
    for image in images {
      guard let key = image["id"] as? String, let filename = image["filename"] as? String,
        let root = (image["source_directory"] ?? doc["source_directory"]) as? String,
        let hash = image["sha256"] as? String,
        hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
        originals[key] == nil, root.hasPrefix("/"), !filename.hasPrefix("/"),
        !filename.split(separator: "/").contains("..")
      else {
        throw Problem("Invalid source image record.")
      }
      let source = URL(fileURLWithPath: root).appendingPathComponent(filename)
      originals[key] = (source, hash)
      if !FileManager.default.isReadableFile(atPath: source.path) { missing.append(key) }
      let thumb = folder.appendingPathComponent("thumbnails/\(hash).jpg").resolvingSymlinksInPath()
      if thumb.path.hasPrefix(folder.path + "/thumbnails/"),
        FileManager.default.isReadableFile(atPath: thumb.path)
      {
        thumbnails[hash] = thumb
      } else {
        noPreview.append(key)
      }
    }
    if legacy { legacyDraft = try read("draft.json") }
  }

  private func read(_ name: String) throws -> Data? {
    let url = folder.appendingPathComponent(name)
    return FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
  }

  func payload() throws -> Object {
    var result: Object = [
      "analysis": try JSONSerialization.jsonObject(with: analysis),
      "project": folder.lastPathComponent,
      "missing": missing, "noPreview": noPreview,
    ]
    if let legacyDraft { result["draft"] = try JSONSerialization.jsonObject(with: legacyDraft) }
    return result
  }

  func write(_ data: Object) throws {
    guard data["project_id"] as? String == projectID, let posts = data["posts"] as? [Object] else {
      throw Problem("Invalid project data.")
    }
    let name = "project.json"
    let lock = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
    guard lock >= 0 else { throw Problem("Cannot write in this project folder.") }
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
      throw Problem("Project busy. Try again after analysis finishes.")
    }
    let prior = try read(name)
    if legacy {
      guard prior == nil, try read("analysis.json") == analysis,
        try read("draft.json") == legacyDraft
      else {
        throw Problem("The project changed. Reopen it before saving.")
      }
    } else if prior != analysis {
      throw Problem(
        "The project changed on disk. Reopen it before saving to avoid overwriting newer work.")
    }
    var output = try JSONSerialization.jsonObject(with: analysis) as! Object
    output.removeValue(forKey: "suggested_posts")
    output["platform"] = "instagram"
    var final = [Object]()
    let excluded = Set(data["excluded"] as? [String] ?? [])
    let unassigned = data["unassigned"] as? [String] ?? []
    var used = excluded
    for id in unassigned {
      guard used.insert(id).inserted else { throw Problem("Repeated unassigned image.") }
    }
    for var post in posts {
      guard let ids = post["image_ids"] as? [String], !ids.isEmpty else {
        throw Problem("Empty post.")
      }
      var files = [Object]()
      for (n, key) in ids.enumerated() {
        guard used.insert(key).inserted, let (url, _) = originals[key] else {
          throw Problem("Unknown or repeated image.")
        }
        files.append(["path": url.path, "order": n + 1])
      }
      post["images"] = files
      final.append(post)
    }
    guard used == Set(originals.keys) else { throw Problem("Incomplete photo library.") }
    output["posts"] = final
    output["unassigned"] = unassigned
    var images = output["images"] as! [Object]
    for i in images.indices {
      images[i]["excluded"] = excluded.contains(images[i]["id"] as! String)
    }
    output["images"] = images
    var summary = output["summary"] as? Object ?? [:]
    summary["posts"] = posts.count
    summary["pending_captions"] = posts.filter { $0["caption_pending"] as? Bool == true }.count
    output["summary"] = summary
    let bytes = try JSONSerialization.data(
      withJSONObject: output, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    if let prior {
      try prior.write(to: folder.appendingPathComponent(name + ".bak"), options: .atomic)
    }
    try bytes.write(to: folder.appendingPathComponent(name), options: .atomic)
    analysis = bytes
    legacy = false
    legacyDraft = nil
  }
}
