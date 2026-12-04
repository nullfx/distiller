import Foundation

/// Putting the `distiller` command on the player's PATH: a symbolic link in `/usr/local/bin`
/// (on PATH in new Terminal windows by default; the player's shell files are never edited) to
/// the tool inside Distiller (`Distiller.app/Contents/Helpers/distiller`), so it's always the
/// same version as the app, and updates (which replace the app in place) keep it working.
/// `/usr/local/bin` belongs to the system, so the link is made with the player's password
/// (`AdministratorCommand`), running only this fixed command.
public enum CommandLineTool {
    public static let defaultLink = URL(fileURLWithPath: "/usr/local/bin/distiller")

    public enum Status: Equatable, Sendable {
        /// The link runs this copy of Distiller's tool.
        case installed
        /// Nothing at the link's place.
        case notInstalled
        /// A link to a Distiller's tool that isn't there any more (the app moved or was removed).
        case broken(target: String)
        /// A link to another copy of Distiller (another build or location).
        case otherDistiller(target: String)
        /// Something else is called `distiller` there: never replaced without asking.
        case other(description: String)

        /// Whether Distiller may replace what's there without asking (it's its own link).
        public var isDistillersOwn: Bool {
            switch self {
            case .installed, .notInstalled, .broken, .otherDistiller: return true
            case .other: return false
            }
        }
    }

    /// Where the tool is inside the running app (nil when not running from an app bundle,
    /// such as `swift run`).
    public static func bundledTool(in app: URL) -> URL? {
        let tool = app.appendingPathComponent("Contents/Helpers/distiller")
        return FileManager.default.isExecutableFile(atPath: tool.path) ? tool : nil
    }

    /// What's at `link` now, compared with `tool`. Reads only; needs no password.
    public static func status(tool: URL, link: URL = defaultLink) -> Status {
        let fileManager = FileManager.default
        guard let attributes = try? fileManager.attributesOfItem(atPath: link.path) else { return .notInstalled }
        guard attributes[.type] as? FileAttributeType == .typeSymbolicLink,
              let destination = try? fileManager.destinationOfSymbolicLink(atPath: link.path) else {
            return .other(description: "a file that isn't Distiller's")
        }
        let target = URL(fileURLWithPath: destination, relativeTo: link.deletingLastPathComponent()).standardizedFileURL
        if target.path == tool.standardizedFileURL.path || target.resolvingSymlinksInPath().path == tool.resolvingSymlinksInPath().path {
            return .installed
        }
        guard target.path.hasSuffix(".app/Contents/Helpers/distiller") else {
            return .other(description: "a link to \(target.path)")
        }
        return fileManager.fileExists(atPath: target.path) ? .otherDistiller(target: target.path) : .broken(target: target.path)
    }

    /// The shell command that makes the link (the folder too, if it doesn't exist yet).
    public static func installCommand(tool: URL, link: URL = defaultLink) -> String {
        "/bin/mkdir -p \(quoted(link.deletingLastPathComponent().path)) && /bin/ln -sfn \(quoted(tool.path)) \(quoted(link.path))"
    }

    /// The same, for the player to paste into Terminal themselves.
    public static func manualCommand(tool: URL, link: URL = defaultLink) -> String {
        "sudo /bin/mkdir -p \(quoted(link.deletingLastPathComponent().path)) && sudo /bin/ln -sfn \(quoted(tool.path)) \(quoted(link.path))"
    }

    /// The shell command that removes the link (only ever run for Distiller's own link).
    public static func uninstallCommand(link: URL = defaultLink) -> String {
        "/bin/rm -f \(quoted(link.path))"
    }

    /// A shell word: single-quoted, with any single quote closed, escaped and reopened.
    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// Whether new Terminal windows have `folder` on their PATH: what `path_helper` (which
    /// login shells run) builds from `/etc/paths` and `/etc/paths.d`.
    public static func isOnShellPath(_ folder: URL = defaultLink.deletingLastPathComponent()) async -> Bool {
        guard let result = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/libexec/path_helper"), arguments: ["-s"],
                                                        environment: ["PATH": ""]) else { return true }
        return pathEntries(fromPathHelper: result.output).contains(folder.path)
    }

    /// The folders in `path_helper -s` output: `PATH="a:b:c"; export PATH;`.
    static func pathEntries(fromPathHelper output: String) -> [String] {
        guard let start = output.range(of: "PATH=\""), let end = output[start.upperBound...].firstIndex(of: "\"") else { return [] }
        return output[start.upperBound..<end].split(separator: ":").map(String.init)
    }

    /// Makes the link: directly when the folder is writable, otherwise with the player's
    /// password (macOS asks). Throws `CancellationError` if they cancel the password prompt.
    public static func install(tool: URL, link: URL = defaultLink) async throws {
        let folder = link.deletingLastPathComponent()
        if FileManager.default.isWritableFile(atPath: folder.path) {
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)
            return
        }
        try await AdministratorCommand.run(installCommand(tool: tool, link: link))
    }

    /// Removes Distiller's link (never anything else there).
    public static func uninstall(tool: URL, link: URL = defaultLink) async throws {
        guard status(tool: tool, link: link).isDistillersOwn else {
            throw DistillerError.setupFailed("\(link.path) isn't Distiller's, so Distiller leaves it alone.")
        }
        guard FileManager.default.fileExists(atPath: link.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil else { return }
        if FileManager.default.isWritableFile(atPath: link.deletingLastPathComponent().path) {
            try FileManager.default.removeItem(at: link)
            return
        }
        try await AdministratorCommand.run(uninstallCommand(link: link))
    }
}

/// Runs one fixed shell command with the player's administrator password, through macOS's own
/// prompt (`osascript … with administrator privileges`).
public enum AdministratorCommand {
    public static func run(_ command: String) async throws {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/osascript"), arguments: ["-e", script])
        guard result.status == 0 else {
            // -128: the player cancelled the password prompt.
            if result.output.contains("-128") { throw CancellationError() }
            throw DistillerError.setupFailed("macOS didn't run it: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}
