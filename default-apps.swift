// Sets default apps by file extension.
// Run by macos-defaults.sh; needs only the Command Line Tools.

import AppKit
import UniformTypeIdentifiers

let defaults: [(bundleID: String, extensions: [String])] = [
  // No ogg/opus: QuickTime Player can't play them.
  ("com.apple.QuickTimePlayerX", ["wav", "mp3", "m4a", "aac", "flac", "aiff"]),
  ("com.apple.garageband10", ["mid"]),
  ("com.apple.TextEdit", ["json", "txt", "md", "css", "js", "xml", "plist"]),
]

func fail(_ message: String) {
  FileHandle.standardError.write(Data("\(message)\n".utf8))
}

let workspace = NSWorkspace.shared
var failed = false
for (bundleID, extensions) in defaults {
  guard let app = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
    fail("App not found (not installed?): \(bundleID)")
    failed = true
    continue
  }
  for ext in extensions {
    guard let type = UTType(filenameExtension: ext) else {
      fail(".\(ext): unknown file type")
      failed = true
      continue
    }
    if workspace.urlForApplication(toOpen: type) == app { continue }
    print(".\(ext): confirm the change in the macOS dialog...")

    // Pass the completion handler explicitly: at top level, `try await` resolves
    // to the overload that returns at once, so the script exits before the
    // change lands and errors are lost.
    var done = false
    var failure: Error?
    workspace.setDefaultApplication(at: app, toOpen: type) { error in
      DispatchQueue.main.async {
        failure = error
        done = true
      }
    }
    // macOS holds the callback until someone answers its confirmation dialog.
    let deadline = Date().addingTimeInterval(60)
    while !done && Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    if !done {
      // The request can't be cancelled, so going on would stack dialogs.
      fail(".\(ext): timed out waiting for the macOS dialog; stopping")
      exit(1)
    }
    if let failure {
      // Declining the dialog arrives here as "The file couldn't be opened".
      fail(".\(ext): not changed (declined?): \(failure.localizedDescription)")
      failed = true
    } else {
      print(".\(ext) -> \(app.deletingPathExtension().lastPathComponent)")
    }
  }
}
exit(failed ? 1 : 0)
