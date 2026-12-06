import AppKit
import CoreGraphics

/// Screen Recording permission, which capturing the game's window needs.
enum ScreenRecordingAccess {
    /// Whether this copy of Distiller may capture windows now. macOS ties the permission to the
    /// app's signature, so it can be off for a rebuilt copy even when the list shows Distiller.
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    /// Adds Distiller to the Screen Recording list (macOS asks the first time) and opens it.
    static func openSettings() {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Clears Distiller's Screen Recording entry (`tccutil reset ScreenCapture`), for when the
    /// list shows it switched on but it doesn't apply: macOS keeps one entry per app ID, tied to
    /// the signature of the copy that was allowed, so another copy (a release and a local
    /// build, or an update signed differently) isn't covered. macOS then asks again; the answer
    /// applies once Distiller is reopened, which this offers to do.
    @MainActor
    static func reset() {
        let identifier = Bundle.main.bundleIdentifier ?? "com.nullfx.distiller"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "ScreenCapture", identifier]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let alert = NSAlert()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        } catch {
            alert.messageText = "Distiller couldn't reset its Screen Recording permission"
            alert.informativeText = "Open Privacy Settings, select Distiller in Screen & System Audio Recording and remove it with −, then add it again with + and reopen Distiller."
            alert.addButton(withTitle: "Open Privacy Settings")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { openSettings() }
            return
        }
        // macOS asks again now; the answer applies to this copy once it's reopened.
        _ = CGRequestScreenCaptureAccess()
        alert.messageText = "Screen Recording permission reset"
        alert.informativeText = "Allow Distiller when macOS asks (or switch it on in Privacy Settings), then quit and reopen Distiller so the permission applies to this copy."
        alert.addButton(withTitle: "Quit Distiller")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { NSApp.terminate(nil) }
    }
}
