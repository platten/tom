import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController

    // Autosave before the first setFrame, so a saved frame from the previous
    // launch is restored instead of the xib's default rect being stamped in.
    self.setFrameAutosaveName("MainWindow")
    // The cards (item rows with four trailing buttons) stop being usable
    // below this size.
    self.contentMinSize = NSSize(width: 720, height: 560)
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // Neither panel justifies a plugin dependency, so the runner owns these
    // channels directly: Dart hands over text plus a suggested name, the
    // panel picks the path, and we write it ourselves — a user-selected URL is
    // precisely what the sandbox allows us to write to.
    let savePanelChannel = FlutterMethodChannel(
      name: "tom/save_panel",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    savePanelChannel.setMethodCallHandler { call, reply in
      guard call.method == "save" else {
        reply(FlutterError(code: "unknown_method", message: call.method, details: nil))
        return
      }
      let args = call.arguments as? [String: Any] ?? [:]
      let text = args["text"] as? String ?? ""
      let panel = NSSavePanel()
      panel.nameFieldStringValue = args["suggestedName"] as? String ?? "tom-export.json"
      // begin (not runModal) so the platform thread stays responsive while
      // the sheet is up. Replies are tagged because a bare nil is what an
      // unimplemented channel also returns — and "the user cancelled" must
      // not be mistaken for "there is no panel here".
      panel.begin { response in
        guard response == .OK, let url = panel.url else {
          reply(["status": "cancelled"])
          return
        }
        do {
          try text.write(to: url, atomically: true, encoding: .utf8)
          reply(["status": "saved", "path": url.path])
        } catch {
          reply(FlutterError(code: "write_failed", message: error.localizedDescription, details: nil))
        }
      }
    }

    // The restore's counterpart: a backup starts as a file the user picks. Only
    // the path comes back — Dart reads it, so the same code path runs under a
    // test with a temp file and no panel at all. Restricting the content types
    // is what keeps a stray double-click on some other JSON from becoming a
    // database the app then refuses; a backup's `.json` passes either way.
    let openPanelChannel = FlutterMethodChannel(
      name: "tom/open_panel",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    openPanelChannel.setMethodCallHandler { call, reply in
      guard call.method == "open" else {
        reply(FlutterError(code: "unknown_method", message: call.method, details: nil))
        return
      }
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = false
      panel.allowedContentTypes = [.json]
      panel.prompt = "Restore from this file"
      // Tagged replies again: a nil reply is also what an unimplemented channel
      // gives back, and "cancelled" must not read as "there is no panel here".
      panel.begin { response in
        guard response == .OK, let url = panel.url else {
          reply(["status": "cancelled"])
          return
        }
        reply(["status": "opened", "path": url.path])
      }
    }

    super.awakeFromNib()
  }
}
