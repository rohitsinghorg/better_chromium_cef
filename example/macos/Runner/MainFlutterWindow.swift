import Cocoa
import FlutterMacOS
import desktop_multi_window

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(NSRect(x: windowFrame.origin.x, y: windowFrame.origin.y, width: 1440, height: 900), display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // Every extra browser window (⌘N) is its own Flutter engine; give it the
    // same plugins, including better_chromium_cef.
    FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
      RegisterGeneratedPlugins(registry: controller)
      if let window = controller.view.window {
        window.setContentSize(NSSize(width: 1280, height: 820))
      }
    }

    super.awakeFromNib()
  }
}
