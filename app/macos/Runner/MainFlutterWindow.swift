import Cocoa
import FlutterMacOS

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

    // One NSSavePanel does not justify a plugin dependency, so the runner owns
    // this channel directly: Dart hands over text plus a suggested name, the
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

    super.awakeFromNib()
  }
}
