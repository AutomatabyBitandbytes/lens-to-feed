import CryptoKit
import ImageIO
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
        hash.count == 64, hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
        originals[key] == nil, root.hasPrefix("/"), !filename.hasPrefix("/"),
        !filename.split(separator: "/").contains("..")
      else {
        throw Problem("Invalid source image record.")
      }
      let source = URL(fileURLWithPath: root).appendingPathComponent(filename)
      originals[key] = (source, hash)
      if !FileManager.default.isReadableFile(atPath: source.path) { missing.append(key) }
      let candidates = [editedPreview(key), sharedPreview(hash)]
      if let thumb = candidates.first(where: { url in
        url.resolvingSymlinksInPath().path == url.path && FileManager.default.isReadableFile(atPath: url.path)
      }) {
        thumbnails[key] = thumb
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

  private func sharedPreview(_ hash: String) -> URL {
    folder.appendingPathComponent("thumbnails/\(hash).jpg")
  }

  // A file edited in place must not change the preview of its original duplicates.
  private func editedPreview(_ id: String) -> URL {
    let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    return folder.appendingPathComponent("thumbnails/edited-\(key).jpg")
  }

  private func acquireLock() throws -> Int32 {
    let lock = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
    guard lock >= 0 else { throw Problem("Cannot write in this project folder.") }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
      close(lock)
      throw Problem("Project busy. Try again after analysis finishes.")
    }
    return lock
  }

  private func checkedPrior() throws -> Data? {
    let prior = try read("project.json")
    if legacy {
      guard prior == nil, try read("analysis.json") == analysis,
        try read("draft.json") == legacyDraft
      else {
        throw Problem("The project changed. Reopen it to continue.")
      }
    } else if prior != analysis {
      throw Problem(
        "The project changed on disk. Reopen it to use the latest version.")
    }
    return prior
  }

  private func validPreview(_ url: URL) -> Bool {
    guard let bytes = try? Data(contentsOf: url), bytes.starts(with: [0xff, 0xd8]),
      bytes.suffix(2) == Data([0xff, 0xd9]),
      let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil
    else { return false }
    return CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
  }

  func refreshPreviews(progress: (Int, Int) -> Void) throws -> (Project, Object) {
    let lock = try acquireLock()
    defer { close(lock) }
    guard let prior = try checkedPrior() else {
      throw Problem("Save this legacy project before refreshing previews.")
    }
    let directory = folder.appendingPathComponent("thumbnails", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    guard directory.resolvingSymlinksInPath().path == directory.path else {
      throw Problem("The thumbnails folder must be inside the project.")
    }
    var document = try JSONSerialization.jsonObject(with: prior) as! Object
    var images = document["images"] as! [Object]
    let sourcePaths = Set(originals.values.map { $0.0.resolvingSymlinksInPath().path })
    let cache = AnalysisCache(folder: folder.appendingPathComponent("cache", isDirectory: true))
    var failures = [String]()
    var changes = [String: Set<String>]()
    var updates = [String: String]()
    var obsoleteFiles = [URL]()
    var verified = Set<String>()
    var repaired = 0
    for index in images.indices {
      let id = images[index]["id"] as! String
      let (url, old) = originals[id]!
      do {
        try autoreleasepool {
          guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Problem("Original is not a regular file.")
          }
          let data = try Data(contentsOf: url)
          let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
          let target = sharedPreview(digest)
          guard target.resolvingSymlinksInPath().path == target.path, !sourcePaths.contains(target.path)
          else { throw Problem("Invalid preview destination.") }
          if !verified.contains(digest) {
            if digest != old || !validPreview(target) {
              guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.source }
              let (_, jpeg) = try renderPreview(src)
              try jpeg.write(to: target, options: .atomic)
              if digest == old { repaired += 1 }
            }
            verified.insert(digest)
          }
          if digest != old {
            images[index]["sha256"] = digest
            images[index]["thumbnail"] = "thumbnails/\(digest).jpg"
            updates[id] = digest
            changes[old, default: []].insert(digest)
          }
          // Retire overrides from the previous editor only after successful refresh.
          if thumbnails[id] == editedPreview(id) { obsoleteFiles.append(editedPreview(id)) }
        }
      } catch {
        failures.append("\(url.path) — \(error.localizedDescription)")
      }
      progress(index + 1, images.count)
    }

    var warnings = [String]()
    if !changes.isEmpty {
      try cache.copyEntries(changes)
      document["images"] = images
      _ = try checkedPrior()
      _ = try persist(document, prior: prior)
      let referenced = Set(images.compactMap { $0["sha256"] as? String })
      let obsolete = Set(changes.keys).subtracting(referenced)
      do { try cache.removeEntries(obsolete) }
      catch { warnings.append(error.localizedDescription) }
      for hash in obsolete {
        obsoleteFiles += [sharedPreview(hash), cache.feature(hash)]
      }
    }
    for file in obsoleteFiles where !sourcePaths.contains(file.path) {
      if unlink(file.path) != 0 && errno != ENOENT { warnings.append("Could not remove \(file.path)") }
    }
    let updated = try Project(folder)
    return (updated, ["missing": updated.missing, "noPreview": updated.noPreview, "updates": updates,
                      "repaired": repaired, "failures": failures, "warnings": warnings])
  }

  func write(_ data: Object) throws {
    guard data["project_id"] as? String == projectID, let posts = data["posts"] as? [Object] else {
      throw Problem("Invalid project data.")
    }
    let lock = try acquireLock()
    defer { close(lock) }
    let prior = try checkedPrior()
    var output = try JSONSerialization.jsonObject(with: analysis) as! Object
    // Keep the original published records, including fields owned by the publisher.
    var published = [String: Object]()
    for post in output["posts"] as? [Object] ?? [] where post["posted"] as? Bool == true {
      guard let id = post["id"] as? String else { throw Problem("Missing posted post ID.") }
      published[id] = post
    }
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
      guard let id = post["id"] as? String, let ids = post["image_ids"] as? [String], !ids.isEmpty else {
        throw Problem("Empty post.")
      }
      let original = published.removeValue(forKey: id)
      guard (post["posted"] as? Bool ?? false) == (original != nil),
        original == nil || original?["image_ids"] as? [String] == ids
      else { throw Problem("Published posts are read-only.") }
      var files = [Object]()
      for (n, key) in ids.enumerated() {
        guard used.insert(key).inserted, let (url, _) = originals[key] else {
          throw Problem("Unknown or repeated image.")
        }
        files.append(["path": url.path, "order": n + 1])
      }
      post["images"] = files
      post["posted"] = false
      final.append(original ?? post)
    }
    guard published.isEmpty else { throw Problem("Published posts cannot be deleted.") }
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
    summary["pending_captions"] = final.filter { $0["caption_pending"] as? Bool == true }.count
    output["summary"] = summary
    analysis = try persist(output, prior: prior)
    legacy = false
    legacyDraft = nil
  }

  private func persist(_ output: Object, prior: Data?) throws -> Data {
    let name = "project.json"
    let bytes = try JSONSerialization.data(
      withJSONObject: output, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    if let prior {
      try prior.write(to: folder.appendingPathComponent(name + ".bak"), options: .atomic)
    }
    try bytes.write(to: folder.appendingPathComponent(name), options: .atomic)
    return bytes
  }
}
