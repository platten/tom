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

    super.awakeFromNib()
  }
}
