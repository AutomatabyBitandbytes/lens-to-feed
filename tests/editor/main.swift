import SQLite3
import ImageIO
import CryptoKit
import Foundation
import JavaScriptCore

func check(_ value: Bool, _ message: String) throws { if !value { throw Problem(message) } }
let context = JSContext()!
var failure: String?
context.exceptionHandler = { _, error in failure = error?.toString() }
func evaluate(_ code: String) throws -> JSValue {
  let v = context.evaluateScript(code)
  if let failure { throw Problem(failure) }
  return v!
}
let model = try String(contentsOfFile: "editor/model.js", encoding: .utf8)
let app = try String(contentsOfFile: "editor/app.js", encoding: .utf8)
try check(
  JSCheckScriptSyntax(context.jsGlobalContextRef, JSStringCreateWithUTF8CString(app), nil, 1, nil),
  "Invalid JavaScript syntax")
_ = try evaluate(model + "\nlet counter=0; const crypto={getRandomValues:a=>a.fill(++counter)};")
let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }
let input = dir.appendingPathComponent("analysis.json")
if CommandLine.arguments.count > 1 {
  let source = URL(fileURLWithPath: CommandLine.arguments[1])
  let realDir = dir.appendingPathComponent("real", isDirectory: true)
  try fm.createDirectory(at: realDir, withIntermediateDirectories: true)
  let realFile = realDir.appendingPathComponent(source.lastPathComponent)
  try fm.copyItem(at: source, to: realFile)
  let legacyDraft = source.deletingLastPathComponent().appendingPathComponent("draft.json")
  if fm.fileExists(atPath: legacyDraft.path) {
    try fm.copyItem(at: legacyDraft, to: realDir.appendingPathComponent("draft.json"))
  }
  let project = try Project(realFile)
  context.setObject(try project.payload(), forKeyedSubscript: "real" as NSString)
  print(
    try evaluate(
      "const actual=new Collection(real); [actual.posts.length,actual.state.known.length,actual.state.excluded.length]"
    ).toString()!)
  let native = try evaluate("actual.data()").toObject() as! Object
  try project.write(native)
  let reload = try Project(realFile)
  context.setObject(try reload.payload(), forKeyedSubscript: "reopened" as NSString)
  _ = try evaluate(
    """
    const after=new Collection(reopened);
    requireThat(!after.dirty,"Real project mismatch");
    if(real.draft) requireThat(real.draft.posts.every(p=>after.post(p.id).caption===p.caption),"Legacy edits lost")
    """)
  let roundTrip = try evaluate("after.data()").toObject() as! Object
  try check(NSDictionary(dictionary:native).isEqual(to:roundTrip),"Project fields changed on save")
}
var images = [Object]()
for i in 1...4 {
  let data = Data("photo \(i)".utf8)
  let filename = "\(i).jpeg"
  try data.write(to: dir.appendingPathComponent(filename))
  let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  images.append([
    "id": "i\(i)", "sha256": hash, "filename": filename, "flags": [],
    "aesthetics": ["score": 70 + i], "location": ["city": "Paris"],
  ])
}
let suggestion: Object = [
  "id": "a", "image_ids": ["i1", "i2"], "caption": "A", "hashtags": ["Paris"],
]
let other: Object = ["id": "b", "image_ids": ["i3"], "caption": "B", "hashtags": []]
let doc: Object = [
  "schema_version": "1.0", "project_id": "test", "images": Array(images.prefix(3)),
  "source_directory": dir.path, "suggested_posts": [suggestion, other],
]
try JSONSerialization.data(withJSONObject: doc).write(to: input)
try? fm.removeItem(at: dir.appendingPathComponent("draft.json"))
let project = try Project(dir)
let parallel = try Project(dir)
context.setObject(try project.payload(), forKeyedSubscript: "input" as NSString)
_ = try evaluate(
  """
  const db=new Collection(input);
  requireThat(db.post("a").location==="","missing post location inferred on load");

  db.move(["i2"],"a",0);
  requireThat(db.score(db.post("a"))===71.5,"reorder");
  db.field(db.post("a"),"caption","Edited");
  db.field(db.post("a"),"location","Mount Fuji");
  db.field(db.post("a"),"hashtags","#Paris #Paris Trip");
  db.move(["i3"],"a");
  requireThat(db.posts.length===1,"merge");
  db.history(true);
  db.history(false);
  let split=db.move(["i3"],"new");
  requireThat(db.post(split).location==="","new post inherited an image location");
  db.move(["i3"],null,undefined,true);
  requireThat(db.state.excluded.includes("i3"),"exclude");
  db.move(["i3"],null);
  requireThat(db.unassigned.includes("i3"),"unassign");
  db.move(["i3"],"new");

  """)
let data = try evaluate("db.data()").toObject() as! Object
try project.write(data)
var blocked = false
do { try parallel.write(data) } catch { blocked = true }
try check(blocked, "stale project overwrite")
try project.write(data)
let saved =
  try JSONSerialization.jsonObject(
    with: Data(contentsOf: dir.appendingPathComponent("project.json"))) as! Object
let posts = saved["posts"] as! [Object]
try check(posts.allSatisfy { $0["posted"] as? Bool == false }, "Default publication status")
let files = posts[0]["images"] as! [Object]
try check(
  posts.count == 2 && files[0]["path"] as? String == dir.appendingPathComponent("2.jpeg").path
    && posts[0]["hashtags"] as? [String] == ["Paris", "Trip"] && posts[0]["status"] == nil,
  "post count, order or tags")
try check(
  !fm.fileExists(atPath: dir.appendingPathComponent("draft.json").path)
    && !fm.fileExists(atPath: dir.appendingPathComponent("posts.json").path),
  "Unexpected secondary file")
let reopened = try Project(input)
context.setObject(try reopened.payload(), forKeyedSubscript: "next" as NSString)
context.setObject(images[3], forKeyedSubscript: "addition" as NSString)
_ = try evaluate(
  """
  next.analysis.images.push(addition);
  next.analysis.posts.push({id:"c",image_ids:["i4"],hashtags:[]});
  const newer=new Collection(next);
  requireThat(newer.post("a").location==="Mount Fuji","landmark round trip");
  requireThat(placeName({landmark:"Mount Fuji",city:"Fuji",country:"Japan"})==="Mount Fuji","landmark preference");
  requireThat(placeName({region:"Bavaria",country:"Germany"})==="Bavaria","region fallback");
  newer.field(newer.post("a"),"location","");
  requireThat(newer.data().posts[0].location===null,"clear location");
  requireThat(newer.posts.length===3&&newer.post("a").caption==="Edited"&&newer.dirty,"project data lost");
  """)
// An external tool publishes while the editor still has the old snapshot.
var publishedDoc = saved
var publishedPosts = posts
publishedPosts[0]["posted"] = true
publishedPosts[0]["publisher_id"] = "remote-123"
publishedDoc["posts"] = publishedPosts
let currentFile = dir.appendingPathComponent("project.json")
try JSONSerialization.data(withJSONObject: publishedDoc).write(to: currentFile, options: .atomic)
blocked = false
do { try reopened.write(data) } catch { blocked = true }
try check(blocked, "external status change overwritten")
let mixed = try Project(currentFile)
context.setObject(try mixed.payload(), forKeyedSubscript: "mixed" as NSString)
_ = try evaluate(
  """
  const protectedDB=new Collection(mixed);
  const published=protectedDB.post("a"), editable=protectedDB.posts[1];
  const before=JSON.stringify(protectedDB.data());
  for(const mutation of [
    ()=>protectedDB.field(published,"caption","overwrite"),
    ()=>protectedDB.field(editable,"posted",true),
    ()=>protectedDB.move(["i1"],"a",0),
    ()=>protectedDB.move(["i3"],"a"),
    ()=>protectedDB.move(["i1"],editable.id),
    ()=>protectedDB.move(["i1","i3"],"new"),
    ()=>protectedDB.move(["i1"],null,undefined,true),
    ()=>protectedDB.move(published.ids,null)
  ]){
    let rejected=false;
    try{mutation()}catch(e){rejected=true}
    requireThat(rejected&&JSON.stringify(protectedDB.data())===before,"posted mutation");
  }
  protectedDB.field(editable,"title","Still editable");
  """)
try mixed.write(try evaluate("protectedDB.data()").toObject() as! Object)
let roundTrip = try JSONSerialization.jsonObject(with: Data(contentsOf: currentFile)) as! Object
let result = roundTrip["posts"] as! [Object]
try check(NSDictionary(dictionary: publishedPosts[0]).isEqual(to: result[0]), "published record changed")
try check(result[1]["title"] as? String == "Still editable", "unposted edit lost")
print("Editor checks passed")

// Exercise HTML generation without AppKit or a window server.
_ = try evaluate(
  """
  (function(){
    const nodes=new Map();
    const document={
      body:{append(){}},addEventListener(){},
      querySelector(key){
        if(!nodes.has(key))nodes.set(key,{scrollIntoView(){},append(){},showModal(){this.open=true},close(){this.open=false}});
        return nodes.get(key);
      }
    };
    const window={webkit:{messageHandlers:{editor:{postMessage(){return Promise.resolve(null)}}}}};
    \(app)
    db=new Collection(next);
    current="a";
    render();
    requireThat($("article").innerHTML.includes("Edited"),"missing caption");
    requireThat($("section").innerHTML.includes("Carousel"),"missing carousel");
    requireThat($("#foot").innerHTML.includes("posts"),"missing totals");
    const markup=$("article").innerHTML;
    requireThat(markup.includes("Search Maps")&&markup.includes("Mount Fuji")&&!markup.includes("Location evidence")&&!markup.includes('id="city"'),"location controls");
    act("usePlace","Kyoto");
    requireThat(db.data().posts[0].location.name==="Kyoto","map selection");
    index=1;sorting="score";postFilter="all";
    const version=previewVersion,historySize=db.past.length;
    refreshProgress(1,4);
    requireThat($("#refresh").textContent.includes("1 / 4"),"missing refresh progress");
    applyRefresh({missing:["i4"],noPreview:[],updates:{i1:"abc"},failures:["<missing>"]});
    requireThat(db.image("i1").thumbnail==="thumbnails/abc.jpg"&&photo("i1").includes("preview/abc"),"stale checksum");
    requireThat(db.dirty&&db.past.length===historySize&&current==="a"&&index===1,"refresh lost edits or selection");
    requireThat(postFilter==="all"&&sorting==="score"&&db.missing.has("i4"),"refresh changed filters or missed files");
    requireThat(photo("i1").includes("v="+(version+1))&&modal.innerHTML.includes("&lt;missing&gt;"),"stale preview or unsafe failure message");
    sorting="original";postFilter="unposted";modal.close();
    db.history(true);
    requireThat(selected().location==="Mount Fuji","undo map selection");
    library();
    requireThat(modal.innerHTML.includes("1.jpeg"),"missing library photos");
    enlarge(["i1","i2"],true);
    requireThat(modal.innerHTML.includes("Compare"),"missing comparison");
    act("filter","posted");
    requireThat(!selected()&&$("section").innerHTML.includes("Nothing posted"),"empty filter");
    db=new Collection(mixed);
    act("filter","unposted");
    requireThat(db.data().posts.length===2&&db.data().posts[0].posted,"hidden post lost on save");
    requireThat(list().length===1&&!selected().posted&&mergeOptions(selected()).length===0,"default filter");
    requireThat($("#main").innerHTML.includes("Not posted (1)")&&$("#main").innerHTML.includes("Posted (1)"),"counts");
    act("filter","posted");
    requireThat(selected().posted&&list().length===1,"posted filter");
    requireThat($("article").innerHTML.includes("readonly")&&!$("article").innerHTML.includes("Merge"),"posted form");
    requireThat(!$("section").innerHTML.includes("data-target")&&!$("section").innerHTML.includes("Split out"),"posted stage");
    picked.add("i1");library();
    requireThat(modal.innerHTML.includes("Posted photos are read-only"),"posted library selection");
    act("filter","all");act("sort");
    requireThat(list().length===2&&list()[0].ids[0]==="i3"&&current==="a","all sorted filter");
    requireThat(db.data().posts.length===2&&!db.dirty,"filter changed saved data");
  })();
  """)
print("Interface template checks passed")

// Refresh duplicate occurrences independently and migrate only file-dependent records.
func checkPreviews() throws {
  let folder = dir.appendingPathComponent("previews", isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  let original = try Data(contentsOf: URL(fileURLWithPath: "assets/logo.png"))
  let hash = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
  let cache = folder.appendingPathComponent("cache", isDirectory:true)
  try fm.createDirectory(at:cache,withIntermediateDirectories:true)
  let feature = cache.appendingPathComponent(hash+".fp")
  try Data("feature".utf8).write(to:feature)
  var sql: OpaquePointer?
  try check(sqlite3_open(cache.appendingPathComponent("analysis.sqlite").path,&sql)==SQLITE_OK,"test database")
  defer { sqlite3_close(sql) }
  func count(_ suffix:String) -> Int32 {
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    sqlite3_prepare_v2(sql,"SELECT count(*) FROM cache WHERE key LIKE '%"+suffix+"'",-1,&statement,nil)
    sqlite3_step(statement)
    return sqlite3_column_int(statement,0)
  }
  let setup = "CREATE TABLE cache(key TEXT PRIMARY KEY,value TEXT); INSERT INTO cache VALUES " +
    "('native1:\(hash)','a'),('place4:local:\(hash)','b'),('codex-place3:\(hash)','c'),('post:opaque','d');"
  try check(sqlite3_exec(sql,setup,nil,nil,nil)==SQLITE_OK,"cache fixture")
  let first = folder.appendingPathComponent("first.png")
  let second = folder.appendingPathComponent("copy.png")
  try original.write(to: first)
  let file = folder.appendingPathComponent("project.json")
  let records: [Object] = [
    ["id":"first", "filename":"first.png", "sha256":hash],
    ["id":"copy", "filename":"copy.png", "sha256":hash, "excluded":true, "duplicate_of":"first"]
  ]
  let doc: Object = ["schema_version":"1.0", "project_id":"refresh", "source_directory":folder.path,
    "images":records, "posts":[["id":"published","image_ids":["first"],"posted":true] as Object]]
  let bytes = try JSONSerialization.data(withJSONObject: doc)
  try bytes.write(to: file)
  let project = try Project(folder)
  let lock = open(folder.appendingPathComponent(".lock").path,O_CREAT | O_RDWR,0o600)
  try check(flock(lock,LOCK_EX | LOCK_NB)==0,"test lock")
  var blocked = false
  do { _ = try project.refreshPreviews { _,_ in } } catch { blocked = true }
  close(lock)
  try check(blocked,"refresh bypassed lock")
  var progress = [Int]()
  let (initial,failed) = try project.refreshPreviews { done,_ in progress.append(done) }
  try check(progress == [1,2] && (failed["failures"] as! [String]).count == 1 && initial.missing == ["copy"],"missing original")
  let shared = initial.thumbnails["first"]!
  let jpeg = try Data(contentsOf: shared)
  try check(jpeg.starts(with:[0xff,0xd8]) && initial.thumbnails["copy"] == shared,"shared JPEG")
  let source = CGImageSourceCreateWithData(original as CFData,nil)!
  let (_, edited) = try renderPreview(source,caption:true)
  try edited.write(to: second)
  let (updated,errors) = try initial.refreshPreviews { _,_ in }
  let separate = updated.thumbnails["copy"]!
  try check((errors["failures"] as! [String]).isEmpty && updated.missing.isEmpty && separate != shared,"edited duplicate")
  let newHash = SHA256.hash(data:edited).map { String(format:"%02x",$0) }.joined()
  let newFeature = cache.appendingPathComponent(newHash+".fp")
  let copied = try Data(contentsOf:newFeature)
  try check(copied == Data("feature".utf8) && count(hash)==3 && count(newHash)==3,"shared cache split")
  let backup = folder.appendingPathComponent("project.json.bak")
  let backupData = try Data(contentsOf:backup)
  let saved = try JSONSerialization.jsonObject(with:updated.analysis) as! Object
  let recordsAfter = saved["images"] as! [Object]
  try check(backupData == bytes && recordsAfter[1]["sha256"] as? String == newHash &&
    recordsAfter[1]["thumbnail"] as? String == "thumbnails/"+newHash+".jpg" &&
    recordsAfter[1]["duplicate_of"] as? String == "first","checksum update")
  let changed = try Data(contentsOf: separate)
  let stamp = Date(timeIntervalSince1970:1000000000)
  try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:separate.path)
  let (_,unchanged) = try updated.refreshPreviews { _,_ in }
  let timestamp = try fm.attributesOfItem(atPath:separate.path)[.modificationDate] as? Date
  let stillBackedUp = try Data(contentsOf:backup)
  try check(timestamp == stamp && stillBackedUp == bytes && (unchanged["repaired"] as? Int)==0,"redundant write")
  try Data("corrupt preview".utf8).write(to:separate)
  let (_,repair) = try updated.refreshPreviews { _,_ in }
  let repaired = try Data(contentsOf:separate)
  try check(repaired == changed && repair["repaired"] as? Int == 1,"preview repair")
  let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(changed as CFData,nil)!,0,nil)!
  try check(image.width == 768 && image.height == 768 && changed != jpeg,"edited preview dimensions")
  try Data("corrupt".utf8).write(to: second)
  let (_, bad) = try updated.refreshPreviews { _,_ in }
  let retained = try Data(contentsOf: separate)
  try check((bad["failures"] as! [String]).count == 1 && retained == changed,"lost last good preview")
  try original.write(to: second)
  let (reverted,_) = try updated.refreshPreviews { _,_ in }
  let after = try Data(contentsOf: file)
  let sharedAfter = try Data(contentsOf: shared)
  try check(reverted.thumbnails["copy"] == shared && sharedAfter == jpeg && after == reverted.analysis,"revert")
  try check(!fm.fileExists(atPath:separate.path) && !fm.fileExists(atPath:newFeature.path)
    && count(newHash)==0 && count(hash)==3 && count("opaque")==1,"obsolete cache cleanup")
  try check(fm.fileExists(atPath:feature.path),"remaining feature lost")
  var stale = false
  do { _ = try updated.refreshPreviews { _,_ in } } catch { stale = true }
  try check(stale,"stale refresh overwrote changes")
}
try checkPreviews()
print("Preview refresh checks passed")
