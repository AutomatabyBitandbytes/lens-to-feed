import AppKit
import MapKit
import UniformTypeIdentifiers
import WebKit

final class PlaceSearch: NSObject, MKLocalSearchCompleterDelegate {
  private let completer = MKLocalSearchCompleter()
  private var callback: ((Any?, String?) -> Void)?

  func start(_ query: String, reply: @escaping (Any?, String?) -> Void) {
    callback = reply
    completer.delegate = self
    completer.resultTypes = [.pointOfInterest, .address, .physicalFeature]
    completer.queryFragment = query
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.cancel() }
  }

  func cancel() {
    finish(nil, "Maps unavailable. You can enter a location manually.")
  }

  private func finish(_ results: Any?, _ error: String?) {
    guard let reply = callback else { return }
    callback = nil
    completer.delegate = nil
    completer.cancel()
    reply(results, error)
  }

  func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
    let places = completer.results.prefix(6).map { ["name": $0.title, "detail": $0.subtitle] }
    finish(places, nil)
  }

  func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
    cancel()
  }
}

final class Editor: NSObject, NSWindowDelegate, WKScriptMessageHandlerWithReply, WKURLSchemeHandler,
  NSApplicationDelegate
{
  var placeSearch: PlaceSearch?
  var project: Project?
  var pending: Project?
  var dirty = false
  var busy = false
  var window: NSWindow!
  var web: WKWebView!
  let args = CommandLine.arguments
  var editorDirectory: URL { URL(fileURLWithPath: args[1], isDirectory: true) }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    NSApp.mainMenu = menu
    let appMenu = NSMenu()
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
    appMenu.addItem(
      withTitle: "Quit Photo Editor", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    let edit = NSMenu(title: "Edit")
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
    for (name, key, selector) in [
      ("Cut", "x", "cut:"), ("Copy", "c", "copy:"), ("Paste", "v", "paste:"),
      ("Select All", "a", "selectAll:"),
    ] {
      edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
    }
    let config = WKWebViewConfiguration()
    config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "editor")
    config.setURLSchemeHandler(self, forURLScheme: "photo")
    web = WKWebView(frame: .zero, configuration: config)
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1320, height: 840),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    window.contentMinSize = NSSize(width: 980, height: 600)
    window.title = "Photo Curator"
    window.delegate = self
    window.contentView = web
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    let dir = editorDirectory
    web.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
  }
  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    let file: URL
    let mimeType: String
    guard let url = task.request.url else {
      task.didFailWithError(URLError(.badURL))
      return
    }
    if url.absoluteString == "photo://asset/logo.png" {
      file = editorDirectory.deletingLastPathComponent().appendingPathComponent("assets/logo.png")
      mimeType = "image/png"
    } else if url.host == "preview",
      let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value,
      let thumbnail = project?.thumbnails[id] {
      file = thumbnail
      mimeType = "image/jpeg"
    } else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    guard let data = try? Data(contentsOf: file) else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    task.didReceive(
      URLResponse(
        url: url, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: nil))
    task.didReceive(data)
    task.didFinish()
  }
  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
  func canLeave() -> Bool {
    if busy { return false }
    if !dirty { return true }
    let alert = NSAlert()
    alert.messageText = "Discard unsaved edits?"
    alert.addButton(withTitle: "Keep editing")
    alert.addButton(withTitle: "Discard")
    return alert.runModal() == .alertSecondButtonReturn
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool { canLeave() }
  func windowWillClose(_ notification: Notification) {
    dirty = false
    NSApp.terminate(nil)
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    canLeave() ? .terminateNow : .terminateCancel
  }
  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage,
    replyHandler reply: @escaping (Any?, String?) -> Void
  ) {
    guard message.frameInfo.isMainFrame, let body = message.body as? Object,
      let action = body["action"] as? String
    else {
      reply(nil, "Invalid request")
      return
    }
    do {
      switch action {
      case "places":
        guard let query = body["query"] as? String, !query.isEmpty else {
          reply([], nil)
          return
        }
        placeSearch?.cancel()
        let search = PlaceSearch()
        placeSearch = search
        search.start(query, reply: reply)
        return
      case "dirty": dirty = body["value"] as? Bool ?? true
      case "ready", "open":
        var url: URL
        if action == "ready" {
          guard args.count > 2 else {
            reply(nil, nil)
            return
          }
          url = URL(fileURLWithPath: args[2])
        } else {
          guard canLeave() else {
            reply(nil, nil)
            return
          }
          let panel = NSOpenPanel()
          panel.allowedContentTypes = [.json]
          panel.message = "Choose project.json or an older analysis.json"
          guard panel.runModal() == .OK, let chosen = panel.url else {
            reply(nil, nil)
            return
          }
          url = chosen
        }
        let next = try Project(url)
        let payload = try next.payload()
        pending = next
        reply(payload, nil)
        return
      case "accept":
        guard let pending else { throw Problem("Open a project first.") }
        project = pending
        self.pending = nil
        dirty = false
      case "refresh":
        guard let project, !busy else { throw Problem("Project unavailable or busy.") }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            let (updated, result) = try project.refreshPreviews { done, total in
              DispatchQueue.main.async {
                self.web.evaluateJavaScript("refreshProgress(\(done),\(total))")
              }
            }
            DispatchQueue.main.async {
              self.project = updated
              self.busy = false
              reply(result, nil)
            }
          } catch {
            DispatchQueue.main.async {
              self.busy = false
              reply(nil, error.localizedDescription)
            }
          }
        }
        return
      case "save":
        guard let project, let data = body["data"] as? Object, !busy else {
          throw Problem("Project unavailable or busy.")
        }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            try project.write(data)
            DispatchQueue.main.async {
              self.busy = false
              reply(true, nil)
            }
          } catch {
            DispatchQueue.main.async {
              self.busy = false
              reply(nil, error.localizedDescription)
            }
          }
        }
        return
      default: throw Problem("Unknown action")
      }
      reply(true, nil)
    } catch { reply(nil, error.localizedDescription) }
  }
}
let app = NSApplication.shared
let editor = Editor()
app.delegate = editor
app.setActivationPolicy(.regular)
app.run()
