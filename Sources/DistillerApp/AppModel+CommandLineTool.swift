import AppKit
import Foundation
import DistillerCore

/// Distiller ▸ Install Command-Line Tool… and Settings ▸ General: the `distiller` command on the
/// player's PATH (`CommandLineTool`), with its state read from the link itself.
extension AppModel {
    /// The tool inside this copy of Distiller (nil when it isn't running from an app bundle).
    var bundledCommandLineTool: URL? { CommandLineTool.bundledTool(in: Bundle.main.bundleURL) }

    func refreshCommandLineTool() {
        guard let tool = bundledCommandLineTool else {
            commandLineToolStatus = nil
            return
        }
        commandLineToolStatus = CommandLineTool.status(tool: tool)
        Task { commandLineToolOnPath = await CommandLineTool.isOnShellPath() }
    }

    /// The menu item's name for the current state.
    var commandLineToolMenuTitle: String {
        switch commandLineToolStatus {
        case .installed?: return "Uninstall Command-Line Tool…"
        case .broken?, .otherDistiller?: return "Repair Command-Line Tool…"
        default: return "Install Command-Line Tool…"
        }
    }

    func commandLineToolMenuAction() {
        refreshCommandLineTool()
        if commandLineToolStatus == .installed { uninstallCommandLineTool() } else { installCommandLineTool() }
    }

    func installCommandLineTool() {
        guard let tool = bundledCommandLineTool else { return }
        let status = CommandLineTool.status(tool: tool)
        let link = CommandLineTool.defaultLink.path
        switch status {
        case .other(let description):
            guard confirm("Replace \(link)?", "\(link) is \(description). Installing Distiller's command-line tool replaces it, and Distiller can't put it back.", "Replace") else { return }
        case .otherDistiller(let target):
            guard confirm("Use this copy of Distiller?", "`distiller` runs the copy of Distiller at \(target.replacingOccurrences(of: "/Contents/Helpers/distiller", with: "")). Installing points it at this copy, at \(Bundle.main.bundleURL.path).", "Use This Copy") else { return }
        default:
            break
        }
        perform("Installing the command-line tool…") {
            defer { self.refreshCommandLineTool() }
            try await CommandLineTool.install(tool: tool)
            self.showLibraryNotice("Installed: open a new Terminal window and run distiller --help.")
        }
    }

    func uninstallCommandLineTool() {
        guard let tool = bundledCommandLineTool else { return }
        guard confirm("Uninstall the command-line tool?", "\(CommandLineTool.defaultLink.path) is removed. Distiller itself, and its tool inside the app, stay.", "Uninstall") else { return }
        perform("Uninstalling the command-line tool…") {
            defer { self.refreshCommandLineTool() }
            try await CommandLineTool.uninstall(tool: tool)
        }
    }

    /// Copies the command that installs the tool, for Terminal (no password asked by Distiller).
    func copyCommandLineToolCommand() {
        guard let tool = bundledCommandLineTool else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(CommandLineTool.manualCommand(tool: tool), forType: .string)
    }

    private func confirm(_ message: String, _ detail: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
