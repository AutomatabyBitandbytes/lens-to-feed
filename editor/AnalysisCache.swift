import Foundation
import SQLite3

// Only per-image keys end in a file digest. Geocoding and whole-post results
// are independent of this migration.
struct AnalysisCache {
  let folder: URL

  private func sql(_ statements: String) throws {
    let file = folder.appendingPathComponent("analysis.sqlite")
    guard FileManager.default.fileExists(atPath: file.path) else { return }
    guard file.resolvingSymlinksInPath().path == file.path else {
      throw Problem("Invalid analysis cache path.")
    }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
      sqlite3_exec(db, "BEGIN IMMEDIATE; " + statements + " COMMIT;", nil, nil, nil) == SQLITE_OK
    else { throw Problem("Could not update the analysis cache.") }
  }

  func feature(_ hash: String) -> URL { folder.appendingPathComponent(hash + ".fp") }

  // Digests are validated 64-character hexadecimal strings. Populate new
  // entries first so the old project is still usable if its save fails.
  func copyEntries(_ changes: [String: Set<String>]) throws {
    guard !changes.isEmpty else { return }
    guard folder.resolvingSymlinksInPath().path == folder.path else {
      throw Problem("Invalid cache folder.")
    }
    let fm = FileManager.default
    var rows = [String]()
    for (old, targets) in changes {
      let source = feature(old)
      for new in targets {
        rows.append("('\(old)','\(new)')")
        let target = feature(new)
        if fm.fileExists(atPath: source.path) && !fm.fileExists(atPath: target.path) {
          guard source.resolvingSymlinksInPath().path == source.path,
            target.resolvingSymlinksInPath().path == target.path else { throw Problem("Invalid feature path.") }
          try Data(contentsOf: source).write(to: target, options: .atomic)
        }
      }
    }
    try sql("""
      WITH changes(old,new) AS (VALUES \(rows.joined(separator: ",")))
      INSERT OR IGNORE INTO cache(key,value)
      SELECT substr(key,1,length(key)-64) || new, value FROM cache
      JOIN changes ON substr(key,-65) = ':' || old;
      """)
  }

  func removeEntries(_ obsolete: Set<String>) throws {
    guard !obsolete.isEmpty else { return }
    let suffixes = obsolete.map { "':\($0)'" }.joined(separator: ",")
    try sql("DELETE FROM cache WHERE substr(key,-65) IN (\(suffixes));")
  }
}
