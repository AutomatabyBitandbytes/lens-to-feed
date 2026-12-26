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
    "aesthetics": ["score": 70 + i],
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
  requireThat(placeName(suggestedPlace([{location:{country:"Japan"}},{location:{landmark:"Mount Fuji"}}]))==="Mount Fuji","group preference");
  newer.field(newer.post("a"),"location","");
  requireThat(newer.data().posts[0].location===null,"clear location");
  requireThat(newer.posts.length===3&&newer.post("a").caption==="Edited"&&newer.dirty,"project data lost");
  """)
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
    db.history(true);
    requireThat(selected().location==="Mount Fuji","undo map selection");
    library();
    requireThat(modal.innerHTML.includes("1.jpeg"),"missing library photos");
    enlarge(["i1","i2"],true);
    requireThat(modal.innerHTML.includes("Compare"),"missing comparison");
  })();
  """)
print("Interface template checks passed")
