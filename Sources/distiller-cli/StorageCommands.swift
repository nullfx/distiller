import ArgumentParser
import Foundation
import DistillerCore

// MARK: - storage

struct StorageCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "storage",
        abstract: "Show or change where Wine builds and bottles are kept.",
        discussion: "The library, logs and settings always stay in the support folder. A drive's root gets a Distiller folder.",
        subcommands: [Show.self, Move.self],
        defaultSubcommand: Show.self
    )

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show storage locations and their drives.")

        func run() throws {
            let paths = DistillerPaths()
            print("Support folder:  \(paths.root.path)")
            for kind in StorageKind.allCases {
                let location = paths.location(of: kind)
                let detail: String
                if let missing = paths.unavailable.first(where: { $0.kind == kind }) {
                    detail = "NOT AVAILABLE: \(missing.message)"
                } else if let volume = StorageVolume(containing: location) {
                    detail = "\(volume.format), \(volume.availableDescription)"
                } else {
                    detail = "unknown drive"
                }
                print("\(kind.displayName.padding(toLength: 16, withPad: " ", startingAt: 0)) \(location.path)  (\(detail))")
            }
        }
    }

    struct Move: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Move Wine builds or bottles to another folder or drive.",
            discussion: "Copies across drives, then removes the originals. Quit the app and stop any games first."
        )

        @Argument(help: "What to move: wine or bottles.")
        var kind: StorageKind

        @Argument(help: "The destination folder. A drive's root gets a Distiller folder.")
        var folder: String

        func run() async throws {
            let destination = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
            let settings = try await DistillerEngine.moveStorage(kind, to: destination, paths: DistillerPaths()) { step in
                print(step.message)
            }
            let paths = DistillerPaths(storage: settings)
            print("\(kind.displayName) are now in \(paths.location(of: kind).path)")
        }
    }
}

extension StorageKind: ExpressibleByArgument {}

// MARK: - bottles drives

struct BottleDrives: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "drives",
        abstract: "List a bottle's drive letters, or map a Mac folder's drive to the next free letter."
    )

    @Argument(help: "The bottle ID, from 'distiller bottles'.")
    var bottle: String

    @Option(help: "Map the drive that holds this folder (D:, then E:, …).")
    var map: String?

    func run() throws {
        let engine = try makeEngine()
        let prefix = engine.bottles.prefix(of: try engine.bottles.bottle(id: bottle))
        if let map {
            let folder = URL(fileURLWithPath: (map as NSString).expandingTildeInPath, isDirectory: true)
            if let path = try DriveMapper.mapVolume(of: folder, in: prefix) {
                print("\(folder.path) is \(path)")
            } else {
                print("\(folder.path) is on the startup disk, which Wine reaches through Z:.")
            }
        }
        for mapping in DriveMapper.mappings(in: prefix) {
            print("\(mapping.letter.uppercased()):  \(mapping.target)\(mapping.isDynamic ? "  (added by Wine for a removable drive)" : "")")
        }
    }
}

// MARK: - games link-folder

struct GameLinkFolder: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "link-folder",
        abstract: "Use a game's original folder instead of the copy in its bottle.",
        discussion: """
            Compares the copy with the original first. Without --apply it only reports. With \
            --apply it deletes the copy, links the original into the bottle and maps its drive. \
            Files that exist only in the copy (often saves or settings) block --apply unless you \
            also pass --discard-copy-changes.
            """
    )

    @Argument(help: "The game ID, from 'distiller games'.")
    var game: String

    @Argument(help: "The original game folder.")
    var folder: String

    @Option(help: "The user_folder step ID, when the recipe has more than one.")
    var step: String?

    @Flag(help: "Delete the copy and link the original.")
    var apply = false

    @Flag(help: "Apply even though the copy has files the original doesn't.")
    var discardCopyChanges = false

    func run() throws {
        let engine = try makeEngine()
        let entry = try findGame(game, in: engine)
        let original = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
        let (_, copy) = try engine.userFolderLocation(of: entry, stepID: step)
        if APFSClone.isSymlink(copy) {
            print("The bottle already links to \((try? FileManager.default.destinationOfSymbolicLink(atPath: copy.path)) ?? "a folder").")
        } else {
            let comparison = try engine.compareFolderCopy(of: entry, with: original, stepID: step)
            print("Copy in the bottle: \(copy.path) (\(ByteCountFormatter.string(fromByteCount: comparison.copyBytes, countStyle: .file)))")
            print("Files only in the copy, or a different size there: \(comparison.onlyInCopy.count)")
            for path in comparison.onlyInCopy.prefix(20) { print("  \(path)") }
            print("Files only in the original: \(comparison.onlyInOriginal.count)")
            for path in comparison.onlyInOriginal.prefix(20) { print("  \(path)") }
            guard apply else {
                print("Nothing changed. Run again with --apply to delete the copy and link the original.")
                return
            }
            if !comparison.matches && !discardCopyChanges {
                throw ValidationError("The copy has changes the original doesn't. Copy anything you need, or pass --discard-copy-changes.")
            }
        }
        guard apply else { return }
        let path = try engine.useFolderInPlace(for: entry, original: original, stepID: step)
        print("\(entry.title) now uses \(original.path), which the game sees as \(path).")
    }
}

// MARK: - games icon

struct GameIconCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "icon",
        abstract: "Show, read, or set a game's icon.",
        discussion: "Without options, reads the icon from the game's program again and prints where it's saved."
    )

    @Argument(help: "The game ID, from 'distiller games'.")
    var game: String

    @Option(help: "Use this image, .icns, .ico, or another program's (.exe) icon instead.")
    var set: String?

    @Flag(help: "Go back to the icon read from the game's program.")
    var reset = false

    func run() throws {
        let engine = try makeEngine()
        let entry = try findGame(game, in: engine)
        if let set {
            try engine.setCustomIcon(for: entry, from: URL(fileURLWithPath: (set as NSString).expandingTildeInPath))
        } else if reset {
            try engine.removeCustomIcon(for: entry)
            engine.refreshIcon(for: entry)
        } else if !engine.hasCustomIcon(entry), engine.refreshIcon(for: entry) == nil {
            print(engine.availability(of: entry).reason ?? "The program has no icon.")
        }
        print(engine.iconURL(for: entry).map { "Icon: \($0.path)\(engine.hasCustomIcon(entry) ? " (chosen by you)" : "")" } ?? "No icon.")
    }
}

// MARK: - mcp

struct McpCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run a Model Context Protocol server so an assistant can help troubleshoot games.",
        discussion: """
            Speaks MCP over standard input and output; an MCP client starts it. The tools only read: \
            games, recipes, launch logs, the game's own logs, program inspection and this Mac's setup. \
            The assistant is off until you turn it on (distiller assistant on); \
            `distiller assistant setup` shows how to connect other clients.

            Claude Code:     claude mcp add distiller -- <path to distiller> mcp
            Claude Desktop:  add to claude_desktop_config.json under "mcpServers":
                             "distiller": { "command": "<path to distiller>", "args": ["mcp"] }
            """
    )

    func run() async throws {
        // Standard output carries protocol messages only; anything else goes to standard error.
        let engine = try makeEngine()
        let root = engine.paths.root
        let server = MCPServer(tools: AssistantTools(engine: engine), version: DistillerVersion.current) {
            StorageSettings.load(fromSupportFolder: root).isAssistantEnabled
        }
        let state = StorageSettings.load(fromSupportFolder: root).isAssistantEnabled ? "on" : "turned off in Settings"
        FileHandle.standardError.write(Data("Distiller MCP server ready (library: \(root.path); assistant \(state)).\n".utf8))
        for try await line in FileHandle.standardInput.bytes.lines {
            guard let response = server.handle(line) else { continue }
            FileHandle.standardOutput.write(Data((response + "\n").utf8))
        }
    }
}

// MARK: - assistant

struct AssistantCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "assistant",
        abstract: "Turn the AI troubleshooting assistant (distiller mcp) on or off, or show how to connect an AI app.",
        discussion: """
            on / off take effect at once, even for an assistant that's already connected.
            The assistant is off until you turn it on.
            Distiller doesn't change other apps' settings: add `<path to distiller> mcp` to your AI
            app's MCP servers and it starts Distiller's server when it needs it.
            setup [client] prints how, with this command's path:
            \(MCPClient.allCases.map(\.rawValue).joined(separator: ", ")).
            """
    )

    @Argument(help: "status, on, off or setup.")
    var action: String = "status"

    @Argument(help: "For setup: the client to explain (default: all of them).")
    var client: String?

    func run() throws {
        let root = DistillerPaths().root
        var settings = StorageSettings.load(fromSupportFolder: root)
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath()
        switch action {
        case "on", "off":
            settings.assistantEnabled = action == "on"
            try settings.save(toSupportFolder: root)
        case "status":
            break
        case "setup":
            try printSetup(MCPClientSetup(serverPath: executable.path), enabled: settings.isAssistantEnabled)
            return
        default:
            throw ValidationError("Choose status, on, off or setup.")
        }
        print("Assistant: \(settings.isAssistantEnabled ? "on" : "off")")
        print("Server: \(executable.path) mcp (see: distiller assistant setup)")
    }

    private func printSetup(_ setup: MCPClientSetup, enabled: Bool) throws {
        let clients: [MCPClient]
        if let client {
            guard let match = MCPClient(rawValue: client) else {
                throw ValidationError("Choose one of: \(MCPClient.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            clients = [match]
        } else {
            clients = MCPClient.allCases
        }
        if !enabled { print("The assistant is off; turn it on first with: distiller assistant on\n") }
        for client in clients {
            print("== \(client.name) ==")
            for (index, step) in setup.steps(for: client).enumerated() { print("\(index + 1). \(step)") }
            for snippet in setup.snippets(for: client) { print("\n\(snippet.label) (\(snippet.language)):\n\(snippet.text)") }
            print()
        }
    }
}

// MARK: - recipe community-check

struct RecipeCommunityCheck: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "community-check",
        abstract: "Prove a recipe works for other players before submitting it.",
        discussion: """
            In a new bottle: downloads the game's official installer (game.installer.url; with only a \
            download page, game.installer.page, you download it in your browser and give its path), applies the \
            recipe's settings and starts the installer. Follow its steps; when the game is running \
            (started by the installer, or by you from the list of installed programs) and has \
            reached its login or menu, answer y and choose its program. \
            A pass is saved with the game; `distiller recipe submit` then submits that checked recipe.

            A game Steam or Battle.net installed passes from its install log when Distiller set the \
            launcher up from its installer, the launcher installed the game, nothing else ran in that \
            bottle and the game has been played. Otherwise the launcher is set up from its stage in a \
            new bottle and started to install the game: sign in there, let it download, start the game, \
            then answer y.
            """
    )

    @Argument(help: "The game ID, from 'distiller games'.")
    var game: String

    @Flag(help: "Keep the test bottle afterwards (it's removed by default).")
    var keepBottle = false

    func run() async throws {
        let engine = try makeEngine()
        let entry = try findGame(game, in: engine)
        let prompts = CommunityCheckPrompts(obtainInstaller: { request in
            askForPageDownload(request, check: nil)
        }, session: { session in
            print("The installer is running in the test bottle: follow its steps. Some installers start a launcher or the game themselves.")
            print("Play until \(session.title) reaches its login screen or menu, then come back here and answer y.")
            print("Screenshots: this command can't capture windows (the app's check panel can). Screenshots the game saves with its own screenshot key during the check are collected.")
            while true {
                let running = await session.runningPrograms()
                print("")
                if running.isEmpty {
                    print("Running now: nothing besides Wine itself\(session.installerIsRunning ? ", and the installer" : "").")
                } else {
                    print("Running now:")
                    for program in running { print("  • \(program.windowsPath)") }
                }
                print("[y] it works · [n] it doesn't work · [s] start an installed program · [Enter] refresh · [q] cancel: ", terminator: "")
                guard let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() else { return .cancelled }
                switch answer {
                case "": continue
                case "q": return .cancelled
                case "n": return .doesNotWork
                case "y":
                    // The game's program: one that's running, or, if the game has been closed
                    // already, one that's installed.
                    let current = await session.runningPrograms()
                    let installed = session.installedPrograms()
                    let choices = current.isEmpty ? installed.programs : current
                    let suggested = choices.first { $0.program.name.lowercased() == session.suggestedProgramName?.lowercased() }
                        ?? (current.isEmpty ? installed.suggested : current.first)
                    if let program = choose(from: choices, suggested: suggested, title: "Which program is the game?") {
                        return .works(program: program, screenshots: [])
                    }
                case "s":
                    let installed = session.installedPrograms()
                    if let program = choose(from: installed.programs, suggested: installed.suggested, title: "Program to start") {
                        do { try session.start(program); print("Started \(program.windowsPath).") } catch { print(error.localizedDescription) }
                    }
                default:
                    print("Type y, n, s or q, or press Enter.")
                }
            }
        })
        // A launcher's game: from its install logs when they vouch for it, else in a new bottle
        // with the launcher set up from its stage.
        if entry.launchedBy != nil {
            let staged = try engine.stagedCheck(for: entry)
            if staged.passes {
                let passed = try engine.passCheckFromInstallLog(for: entry)
                print("Community check passed from the install log: \(entry.launchedBy!.kind.displayName) was set up from its installer, it installed \(entry.title), and the game has run. Configuration \(passed.communityCheck?.recipe.id ?? "?").")
                return
            }
            for problem in staged.problems { print(problem) }
            print("Checking in a new bottle instead: sign in to the launcher there and let it install the game.")
            let updated = try await engine.runStagedCommunityCheck(for: entry, prompts: prompts, keepBottle: keepBottle) { print($0) }
            print("Community check passed. Configuration \(updated.communityCheck?.recipe.id ?? "?").")
            return
        }
        let updated = try await engine.runCommunityCheck(for: entry, prompts: prompts, keepBottle: keepBottle) { print($0) }
        if let check = updated.communityCheck {
            print("Community check passed. Installer \(check.installerSigner.map { "signed by \($0)" } ?? "SHA-256: \(check.installerSHA256)"). Launches \(check.recipe.launch?.exe ?? "?").")
        }
    }
}

/// Lists programs by number and reads a choice; Enter takes the suggestion. Nil if there's
/// nothing to choose or the answer isn't on the list.
private func choose(from programs: [ProgramInBottle], suggested: ProgramInBottle?, title: String) -> ProgramInBottle? {
    let shown = Array(programs.prefix(20))
    guard !shown.isEmpty else {
        print("No Windows programs are installed in the test bottle yet.")
        return nil
    }
    print("\(title):")
    for (index, program) in shown.enumerated() {
        print("  \(index + 1). \(program.windowsPath)\(program == suggested ? "   ← suggested" : "")")
    }
    print("Number [Enter for the suggestion]: ", terminator: "")
    let answer = readLine()?.trimmingCharacters(in: .whitespaces) ?? ""
    if answer.isEmpty { return suggested }
    guard let number = Int(answer), (1...shown.count).contains(number) else {
        print("That isn't on the list.")
        return nil
    }
    return shown[number - 1]
}

// MARK: - logs

struct LogsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "logs",
        abstract: "Show how much the logs take, clean them up, or change how long and how much to keep.",
        discussion: "Distiller's app cleans up when it starts and once a day: logs older than the retention period, then the oldest over the size limit. Logs written in the last hour are always kept.",
        subcommands: [Show.self, Clean.self, Configure.self],
        defaultSubcommand: Show.self
    )

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show the logs' size and the cleanup settings.")

        func run() throws {
            let engine = try makeEngine()
            let usage = engine.logUsage()
            let settings = StorageSettings.load(fromSupportFolder: engine.paths.root)
            print("Logs: \(usage.files) in \(engine.paths.logs.path), \(ByteCountFormatter.string(fromByteCount: usage.bytes, countStyle: .file))")
            print("Keep for: \(settings.effectiveLogRetentionDays == 0 ? "until the size limit" : "\(settings.effectiveLogRetentionDays) days")")
            print("Keep at most: \(settings.effectiveLogLimitMB == 0 ? "no limit" : "\(settings.effectiveLogLimitMB) MB")")
        }
    }

    struct Clean: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove old logs now, then the oldest over the size limit.")

        func run() throws {
            let engine = try makeEngine()
            let result = engine.cleanLogs()
            print(result.removed == 0
                  ? "Nothing to remove."
                  : "Removed \(result.removed) log\(result.removed == 1 ? "" : "s"), \(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)).")
        }
    }

    struct Configure: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Change how long and how much to keep (0 turns either off).")

        @Option(help: "Remove logs older than this many days (0 keeps them).")
        var keepDays: Int?

        @Option(help: "Keep at most this many megabytes of logs, removing the oldest first (0 means no limit).")
        var limitMb: Int?

        func validate() throws {
            guard keepDays != nil || limitMb != nil else { throw ValidationError("Give --keep-days, --limit-mb or both.") }
            if let keepDays, keepDays < 0 { throw ValidationError("--keep-days can't be negative.") }
            if let limitMb, limitMb < 0 { throw ValidationError("--limit-mb can't be negative.") }
        }

        func run() throws {
            let root = DistillerPaths().root
            var settings = StorageSettings.load(fromSupportFolder: root)
            if let keepDays { settings.logRetentionDays = keepDays }
            if let limitMb { settings.logLimitMB = limitMb }
            try settings.save(toSupportFolder: root)
            try Show().run()
        }
    }
}

// MARK: - recipe check-link

struct RecipeCheckLink: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check-link",
        abstract: "Check which installer links a player's Distiller can download directly.",
        discussion: """
            Asks each link the way Distiller downloads installers, with no cookies and no referrer \
            (HEAD, or a 1-byte GET), in order, and reports the first that works. Give the link you \
            clicked first, then any it redirects to. Signed or expiring links are skipped. The app's \
            Get from Download Page… finds the links for you.
            """
    )

    @Argument(help: "Installer links, the one you clicked first.")
    var links: [String]

    @Option(help: "The installer's size in bytes, if you know it: links that serve a different size are rejected.")
    var size: Int64 = 0

    func run() async throws {
        let urls = try links.map { text -> URL in
            guard let url = URL(string: text) else { throw ValidationError("\(text) isn't a link.") }
            return url
        }
        let capture = CapturedDownload(page: nil, links: urls, fileName: urls.last?.lastPathComponent ?? "", size: size)
        let result = await InstallerLinkTest.test(capture)
        for attempt in result.tried {
            print("\(Self.describe(attempt.outcome))\t\(attempt.url.absoluteString)")
        }
        if let url = result.url {
            print("Use: \(url.absoluteString)")
        } else {
            fflush(stdout)
            throw ValidationError("None of these links can be downloaded directly.")
        }
    }

    static func describe(_ outcome: InstallerLinkOutcome) -> String {
        switch outcome {
        case .works: return "works"
        case .shortLived: return "expires"
        case .notHTTPS: return "not-https"
        case .refused(let status): return "refused (\(status))"
        case .differentFile(let size): return "different file (\(size) bytes)"
        case .failed(let reason): return "failed (\(reason))"
        }
    }
}

// MARK: - recipe check-signature

struct RecipeCheckSignature: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check-signature",
        abstract: "Check a Windows installer's publisher signature (Authenticode).",
        discussion: """
            Verifies that the program is signed, unchanged since signing, by a code-signing \
            certificate macOS trusts, and prints the signer. Installers that change with every \
            update can be checked this way instead of with a fixed checksum.
            """
    )

    @Argument(help: "The installer (.exe or .msi).")
    var file: String

    @Option(help: "The signer it must be, such as \"Example Publisher, Inc.\".")
    var signer: String?

    func run() throws {
        let signature = try Authenticode.verify(URL(fileURLWithPath: file), expectedSigner: signer)
        let when = signature.signedAt.map { "; timestamped \($0.formatted(date: .abbreviated, time: .shortened)), so its certificate was checked as of then" } ?? ""
        print("Signed by \(signature.signer) (\(signature.digestAlgorithm)); unchanged since signing; certificate trusted for code signing\(when).")
    }
}
