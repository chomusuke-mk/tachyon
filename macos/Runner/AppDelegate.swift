import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  var isHiddenToTray: Bool = false
  var pendingExternalFiles: [String] = []

  override func applicationShouldTerminateAfterLastWindowClosed(
    _ sender: NSApplication
  ) -> Bool {
    return !isHiddenToTray
  }

  override func applicationSupportsSecureRestorableState(
    _ app: NSApplication
  ) -> Bool {
    return true
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    let paths = urls.map { $0.isFileURL ? $0.path : $0.absoluteString }
    routeExternalPaths(paths)
  }

  override func application(
    _ sender: NSApplication,
    openFiles filenames: [String]
  ) {
    routeExternalPaths(filenames)
    NSApp.reply(toOpenOrPrint: .success)
  }

  private func routeExternalPaths(_ paths: [String]) {
    let cleanPaths = paths.filter { !$0.isEmpty }
    guard !cleanPaths.isEmpty else { return }
    if let window = mainFlutterWindow as? MainFlutterWindow {
      window.handleExternalOpen(paths: cleanPaths)
    } else {
      pendingExternalFiles.append(contentsOf: cleanPaths)
    }
  }
}
