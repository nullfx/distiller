import ArgumentParser
import Foundation
import DistillerCommunity
import DistillerCore

@main
struct Distiller: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "distiller",
        abstract: "Install and run Windows games on macOS with Wine.",
        discussion: "Set DISTILLER_HOME to keep test data away from your real library.",
        version: DistillerVersion.current,
        subcommands: [
            HardwareCommand.self,
            SetupCommand.self,
            ComponentsCommand.self,
            BottlesCommand.self,
            RunCommand.self,
            RecipeCommand.self,
            InstallCommand.self,
            GamesCommand.self,
            LaunchCommand.self,
            CommunityCommand.self,
            CaptureCommand.self,
            GitHubCommand.self,
            StorageCommand.self,
            McpCommand.self,
            AssistantCommand.self,
            LogsCommand.self,
            PerformanceCommand.self,
            SourcesCommand.self,
            ReviewCommand.self,
            AppCommand.self,
        ]
    )
}

extension ComponentKind: ExpressibleByArgument {}
extension CPUArch: ExpressibleByArgument {}
extension GraphicsBackend: ExpressibleByArgument {}
extension GraphicsPlacement: ExpressibleByArgument {}

func makeEngine() throws -> DistillerEngine {
    try DistillerEngine()
}

/// A game in the library by its ID, with a hint about where IDs come from when there's none.
func findGame(_ id: String, in engine: DistillerEngine) throws -> Game {
    do {
        return try engine.library.game(id: id)
    } catch DistillerError.gameNotFound {
        throw ValidationError("There's no game in the library with the ID \(id). Run `distiller games` to list the games and their IDs.")
    }
}

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

/// Waits for a launched process, so the CLI stays alive while a game or program runs.
func waitForExit(_ start: (@escaping @Sendable (Int32) -> Void) throws -> Process) async throws -> Int32 {
    try await withCheckedThrowingContinuation { continuation in
        do {
            _ = try start { status in continuation.resume(returning: status) }
        } catch {
            continuation.resume(throwing: error)
        }
    }
}

// MARK: - hw

struct HardwareCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "hw", abstract: "Show this Mac's hardware fingerprint.")

    @Flag(help: "Print JSON instead of text.")
    var json = false

    func run() throws {
        let hardware = HardwareProbe.current()
        if json {
            try printJSON(hardware)
            return
        }
        print("""
        Chip:       \(hardware.chip) (\(hardware.chipFamily), \(hardware.chipTier))
        CPU cores:  \(hardware.performanceCores) performance + \(hardware.efficiencyCores) efficiency
        GPU cores:  \(hardware.gpuCores.map(String.init) ?? "unknown")
        Memory:     \(hardware.memoryGB) GB
        macOS:      \(hardware.macOS)
        Rosetta:    \(hardware.rosetta ? "available" : "not available (install with: softwareupdate --install-rosetta)")
        Report key: \(hardware.hardwareKey)
        """)
    }
}

// MARK: - components

struct ComponentsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "components",
        abstract: "Manage Wine builds, graphics layers and winetricks.",
        subcommands: [List.self, Check.self, Update.self, Use.self, Keep.self, Skip.self, Clean.self, Updates.self, Import.self, ImportGPTK.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List installed components.")

        func run() throws {
            let engine = try makeEngine()
            let components = engine.components.installed()
            let active = Set(engine.components.activeComponents().map(\.id))
            let kept = engine.components.keptVersions()
            if components.isEmpty {
                print("No components yet. Import a Wine build with: distiller components import <folder> --kind wine …")
                return
            }
            for component in components {
                let extra = component.manifest.family ?? component.manifest.provides?.rawValue ?? ""
                let state = [active.contains(component.id) ? "active" : nil, kept.contains(component.id) ? "kept" : nil]
                    .compactMap { $0 }.joined(separator: ", ")
                print("\(component.manifest.kind.rawValue)\t\(component.id)\t\(component.manifest.arch.rawValue)\t\(extra)\t\(component.manifest.displayName)\t\(state)")
            }
        }
    }

    struct Import: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Import a folder or archive as a component.",
            discussion: """
            Examples:
              distiller components import ~/Downloads/wine-11.0 --kind wine --id winehq --family winehq --version 11.0
              distiller components import ~/Downloads/winetricks --kind winetricks --id winetricks --version 20260125 --arch universal
              distiller components import ~/Downloads/dxmt --kind graphics --id dxmt --version 0.70 --provides dxmt --placement wine_lib
            """
        )

        @Argument(help: "A folder, or a .tar.xz, .tar.gz or .zip archive.")
        var source: String

        @Option(help: "wine, graphics or winetricks.")
        var kind: ComponentKind

        @Option(help: "A short identifier, such as winehq or dxmt.")
        var id: String

        @Option(help: "The component's version.")
        var version: String

        @Option(help: "x86_64, arm64 or universal.")
        var arch: CPUArch = .x86_64

        @Option(help: "For Wine builds: crossover, winehq or gptk.")
        var family: String?

        @Option(help: "For graphics layers: d3dmetal, dxmt, dxvk or wined3d.")
        var provides: GraphicsBackend?

        @Option(help: "For graphics layers: wine_lib or prefix_dlls.")
        var placement: GraphicsPlacement?

        @Option(help: "Path of the main executable inside the component, if not standard.")
        var executable: String?

        @Option(help: "Expected SHA-256 of an archive.")
        var sha256: String?

        @Option(help: "Display name.")
        var name: String?

        func run() async throws {
            let engine = try makeEngine()
            let manifest = ComponentManifest(
                id: id,
                kind: kind,
                version: version,
                displayName: name ?? "\(id) \(version)",
                arch: arch,
                family: family,
                provides: provides,
                placement: placement,
                executable: executable ?? (kind == .winetricks ? "winetricks" : nil),
                sha256: sha256
            )
            let url = URL(fileURLWithPath: (source as NSString).expandingTildeInPath)
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            let installed: InstalledComponent
            if isDirectory.boolValue {
                installed = try engine.components.importDirectory(url, manifest: manifest)
            } else {
                installed = try await engine.components.installArchive(url, manifest: manifest)
            }
            print("Imported \(installed.id) to \(installed.directory.path)")
        }
    }

    struct ImportGPTK: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "import-gptk",
            abstract: "Import D3DMetal from your Game Porting Toolkit download."
        )

        @Argument(help: "The GPTK .dmg, its mounted volume, or a folder copied from it.")
        var path: String

        func run() async throws {
            print(GPTKImporter.licenseNotice)
            let engine = try makeEngine()
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let component = try await GPTKImporter.importGPTK(from: url, into: engine.components)
            print("Imported \(component.id).")
        }
    }
}

// MARK: - bottles

struct BottlesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bottles",
        abstract: "List and create bottles.",
        subcommands: [List.self, Create.self, BottleDrives.self, BottlesRunning.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List bottles.")

        func run() throws {
            let engine = try makeEngine()
            let bottles = engine.bottles.list()
            if bottles.isEmpty { print("No bottles yet. Create one with: distiller bottles create <name>") }
            for bottle in bottles {
                print("\(bottle.id)\t\(bottle.wine)\t\(bottle.name)")
            }
        }
    }

    struct Create: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Create an empty bottle.")

        @Argument(help: "A name for the bottle.")
        var name: String

        @Option(help: "Wine build to use, as id or id@version. Defaults to the first installed.")
        var wine: String?

        func run() async throws {
            let engine = try makeEngine()
            print("Creating \(name). The first bottle for a Wine build takes a minute while Wine sets up a template.")
            let bottle = try await engine.createBottle(name: name, wineID: wine)
            print("Created \(bottle.id) at \(engine.bottles.root(of: bottle).path)")
        }
    }
}

// MARK: - run

struct RunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a program in a bottle and wait for it to exit.",
        discussion: "Phase 0 test: distiller run <bottle-id> notepad"
    )

    @Argument(help: "The bottle ID, from 'distiller bottles'.")
    var bottle: String

    @Argument(help: "A program: a name Wine knows (notepad, winecfg, regedit) or a path.")
    var program: String

    @Argument(parsing: .captureForPassthrough, help: "Arguments passed to the program.")
    var arguments: [String] = []

    func run() async throws {
        let engine = try makeEngine()
        let status = try await waitForExit { onExit in
            try engine.run(program: program, arguments: arguments, inBottle: bottle, onExit: onExit)
        }
        print("\(program) exited with status \(status). Log: \(engine.runner.latestLog(named: "run-\(bottle)")?.path ?? "none")")
    }
}

// MARK: - recipe

struct RecipeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "recipe",
        abstract: "Create, check and submit recipes.",
        subcommands: [
            Validate.self, Resolve.self, RecipeInspect.self, RecipeCreate.self, RecipePrograms.self,
            RecipeSetLaunch.self, RecipeEdit.self, RecipeReload.self, RecipeRunInstaller.self, RecipeCheckLink.self, RecipeCheckSignature.self, RecipeCommunityCheck.self, RecipeSubmit.self,
        ]
    )

    struct Validate: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Check that recipe files are valid and safe.")

        @Argument(help: "One or more recipe .yaml files.")
        var files: [String]

        func run() throws {
            var failures = 0
            for file in files {
                do {
                    let recipe = try RecipeLoader.load(from: URL(fileURLWithPath: file))
                    print("ok      \(file)  (\(recipe.game.slug)/\(recipe.id))")
                } catch {
                    failures += 1
                    print("invalid \(file): \(error.localizedDescription)")
                }
            }
            if failures > 0 { throw ExitCode(1) }
        }
    }

    struct Resolve: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show the settings a recipe resolves to on this Mac.")

        @Argument(help: "A recipe .yaml file.")
        var file: String

        func run() throws {
            let recipe = try RecipeLoader.load(from: URL(fileURLWithPath: file))
            let hardware = HardwareProbe.current()
            let resolved = RecipeResolver.resolve(recipe, for: hardware)
            print("Resolved for \(hardware.hardwareKey):")
            try printJSON(resolved)
        }
    }
}

// MARK: - install, games, launch

struct InstallCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install a game from a recipe file.",
        discussion: """
            First, everything the recipe needs that isn't on this Mac (its Wine build, graphics layer and \
            winetricks) is downloaded from the versions its sources list and checked against their SHA-256. \
            A source labelled as including Apple's D3DMetal is downloaded only after you confirm (or with --yes). \
            Supply files and folders the recipe asks for with --file <id>=<path> and --folder <id>=<path>, \
            for example --file installer=~/Downloads/setup.exe. A file the recipe has you download from \
            its publisher's page (user_download) is asked for if you don't give it: download it in your \
            browser, then enter its path. Distiller checks it's the file the recipe expects.
            """
    )

    @Argument(help: "A recipe .yaml file.")
    var recipe: String

    @Option(name: .customLong("file"), help: "A file for a user_file or user_download step, as id=path.")
    var files: [String] = []

    @Option(name: .customLong("folder"), help: "A folder for a user_folder step, as id=path.")
    var folderArguments: [String] = []

    @Flag(help: "Link user_folder folders instead of copying them.")
    var link = false

    @Flag(help: "Don't ask before downloading a source labelled as including Apple's D3DMetal.")
    var yes = false

    /// A game a launcher installs: through the launcher its bottle stage describes. Stages
    /// come from the library's store, else from the community repository.
    func installStaged(_ loaded: Recipe, engine: DistillerEngine) async throws {
        let community = CommunityClient(paths: engine.paths)
        let stages = try await community.stages(for: loaded, store: engine.stageStore)
        switch try engine.installStagedRecipe(loaded, stages: stages) {
        case .alreadyInstalled(let game):
            print("\(game.title) is already installed; its entry (\(game.id)) now has this recipe's options. Start it with: distiller launch \(game.id)")
        case .requested(let launcher):
            print("Asked \(launcher.title) to install \(loaded.game.title). Confirm in its window; once it has finished, it's in your library under \(launcher.title) (distiller games).")
        case .installInLauncher(let launcher):
            print("Install \(loaded.game.title) in \(launcher.title); it appears under it (distiller games) with this recipe's options.")
        case .needsLauncher(let bottle):
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(bottle.launcher.slug)-\(bottle.id).yaml")
            try RecipeLoader.encode(bottle.launcherRecipe()).write(to: file, atomically: true, encoding: .utf8)
            print("""
                \(loaded.game.title) runs in a \(bottle.launcher.title) set up as stage \(bottle.ref), which isn't in your library.
                Set it up first, sign in, then run this again:
                  distiller install \(file.path)
                """)
            throw ExitCode.failure
        }
    }

    func run() async throws {
        let engine = try makeEngine()
        let loaded = try RecipeLoader.load(from: URL(fileURLWithPath: recipe))
        if loaded.isStaged {
            try await installStaged(loaded, engine: engine)
            return
        }
        if SteamLibrary.gameAppID(in: loaded) == nil {
            try await prepareComponents(for: loaded, engine: engine, confirmed: yes)
        }
        if SteamLibrary.gameAppID(in: loaded) != nil {
            switch try engine.installSteamGame(loaded) {
            case .alreadyInstalled(let game):
                print("Steam already has \(game.title); its entry (\(game.id)) now has this recipe's options. Start it with: distiller launch \(game.id)")
            case .requested(let appID, let launcher):
                print("Asked Steam (\(launcher.title)) to install \(loaded.game.title) (app \(appID)). Confirm in Steam's window; once Steam has finished, it's in your library under Steam (distiller games) with this recipe's options.")
            }
            return
        }
        var userFiles: [String: URL] = [:]
        for entry in files {
            let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw ValidationError("--file takes id=path, but got \(entry).") }
            userFiles[parts[0]] = URL(fileURLWithPath: (parts[1] as NSString).expandingTildeInPath)
        }
        var folders: [String: UserFolderSource] = [:]
        for entry in folderArguments {
            let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw ValidationError("--folder takes id=path, but got \(entry).") }
            folders[parts[0]] = UserFolderSource(url: URL(fileURLWithPath: (parts[1] as NSString).expandingTildeInPath), linkInPlace: link)
        }
        for (download, request) in RecipeInstaller.pageDownloads(in: loaded) {
            if let given = userFiles[download.id] {
                try RecipeInstaller.checkPageDownload(given, for: download)
                continue
            }
            guard let file = askForPageDownload(request, check: { try RecipeInstaller.checkPageDownload($0, for: download) }) else {
                throw DistillerError.setupFailed("Cancelled. Download it from \(request.page.absoluteString), then pass --file \(download.id)=<path>.")
            }
            userFiles[download.id] = file
        }
        printInstallPlan(InstallPlan.tasks(for: engine.resolve(loaded)))
        let game = try await engine.install(recipe: loaded, supplied: UserSupplied(files: userFiles, folders: folders), progress: printInstallProgress)
        print("Installed \(game.title). Start it with: distiller launch \(game.id)")
    }
}

/// Prints what `recipe` needs and downloads what's missing (asking first for sources labelled
/// as including D3DMetal). Throws with the reasons when something can't be had.
func prepareComponents(for recipe: Recipe, engine: DistillerEngine, confirmed: Bool) async throws {
    let plan = engine.componentPlan(for: recipe)
    print("Needs:")
    for need in plan.needs {
        switch need.state {
        case .installed(let name): print("  \(need.title): \(name), installed")
        case .download(let source, let version): print("  \(need.title): \(source.name) \(version.version), to download")
        case .describe(let missing): print("  \(need.title): no source provides the \(missing.tag) family")
        case .unavailable(let reason): print("  \(need.title): \(reason)")
        }
    }
    if let missing = plan.toDescribe.first {
        throw ValidationError("Distiller doesn't know where \(missing.tag) Wine builds come from. Add its source (a components/wine/<tag>.yaml file) with: distiller sources add <file>, or install the recipe in the app, which helps you describe it.")
    }
    guard plan.problems.isEmpty else { throw ExitCode.failure }
    let labelled = plan.includesD3DMetal
    if !labelled.isEmpty, !confirmed {
        print("\(labelled.map(\.name).joined(separator: ", ")) includes Apple's D3DMetal. Its publisher answers for distributing it under Apple's terms; Distiller doesn't host or provide it. Download it? [y/N] ", terminator: "")
        guard let answer = readLine()?.lowercased(), answer == "y" || answer == "yes" else {
            throw ValidationError("Cancelled. Nothing was downloaded.")
        }
    }
    if !plan.downloads.isEmpty {
        try await EnvironmentSetup(engine: engine).installDownloads(of: plan) { print("  \($0)") }
    }
}

struct GamesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "games",
        abstract: "List the games in your library.",
        subcommands: [List.self, GameLinkFolder.self, GameIconCommand.self, GameVersionsCommand.self, GameDPICommand.self, GameHUDCommand.self, GameRestoreCommand.self, GameRebuildCommand.self, SteamOptionsCommand.self, ShortcutCommand.self, GameRepairCommand.self, GameSetupsCommand.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the games in your library.")

        func run() throws {
            let engine = try makeEngine()
            let sync = engine.syncLauncherGames()
            for game in sync.added { print("Added \(game.title), which \(game.launchedBy?.kind.displayName ?? "its launcher") installed.") }
            for game in sync.removed { print("Removed \(game.title), which \(game.launchedBy?.kind.displayName ?? "its launcher") uninstalled.") }
            if !sync.duplicates.isEmpty { print("Removed \(sync.duplicates.count) duplicate entries listed under launchers' games (games and bottles unchanged).") }
            let games = engine.library.load()
            if games.isEmpty { print("Your library is empty. Add a game with: distiller install <recipe.yaml>") }
            for game in games {
                let note = engine.availability(of: game).reason.map { "\t(can't play: \($0))" } ?? ""
                let kind = engine.launcherKind(of: game).map { "\t(\($0.displayName))" }
                    ?? game.launchedBy.map { "\t(through \($0.kind.displayName), \($0.kind == .steam ? "app " : "")\($0.gameID))" } ?? ""
                print("\(game.id)\t\(game.recipe.game.slug)/\(game.recipe.id)\t\(game.title)\(kind)\(note)")
            }
        }
    }
}

struct LaunchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "launch", abstract: "Start a game and wait for it to exit.")

    @Argument(help: "The game ID, from 'distiller games'.")
    var game: String

    @Flag(help: "For this launch only: log DLL loads, exceptions and Wine errors, and show Apple's Metal HUD while the game draws with Metal. Nothing is saved to the recipe.")
    var diagnose = false

    @Flag(help: .hidden)
    var fromShortcut = false

    @Flag(help: "For this launch only: record the frame rate (Apple's Metal performance HUD, kept invisible, logs every frame to the game's launch log). Works when the game draws with Metal (D3DMetal, DXMT, DXVK). Nothing is saved to the recipe.")
    var measure = false

    @Option(name: .customLong("dll"), help: "For this launch only, override a DLL, such as nvapi64=disabled or d3dcompiler_47=native. Repeat for more.")
    var dlls: [String] = []

    // .unconditional: game arguments start with "-", which would otherwise read as an option.
    @Option(parsing: .unconditional, help: "For this launch only, use these program arguments instead of the recipe's (one string; \"\" for none).")
    var args: String?

    @Option(help: "For this launch only, use this graphics layer: d3dmetal, dxmt, dxvk or wined3d.")
    var graphics: GraphicsBackend?

    static func describe(_ summary: PerformanceSummary) -> String {
        var lines = [
            "Recorded \(summary.frames) frames over \(Int(summary.seconds.rounded())) s:",
            "  average \(summary.fpsAverage) fps, 1% low \(summary.fps1PercentLow), 0.1% low \(summary.fps01PercentLow)",
            "  frame time median \(summary.frameMsMedian) ms, 95th percentile \(summary.frameMsP95) ms"
                + (summary.gpuMsMedian.map { "; GPU time median \($0) ms" } ?? ""),
        ]
        if !summary.timelineFPS.isEmpty {
            lines.append("  per minute: " + summary.timelineFPS.map { String($0) }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    func run() async throws {
        let engine = try makeEngine()
        let entry = try findGame(game, in: engine)
        // Opened from the game's shortcut app while it's already running: nothing to do.
        if fromShortcut, engine.isGameRunning(entry, processes: await engine.bottleProcesses()) {
            print("\(entry.title) is already running.")
            return
        }
        var launched = entry
        if let graphics {
            var overrides = launched.overrides ?? LocalOverrides()
            overrides.graphics = graphics
            launched.overrides = overrides
            print("For this launch only, graphics: \(graphics.displayName)")
        }
        if let args {
            var overrides = launched.overrides ?? LocalOverrides()
            overrides.args = args.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            launched.overrides = overrides
            print("For this launch only, arguments: \(overrides.args!.isEmpty ? "(none)" : overrides.args!.joined(separator: " "))")
        }
        if !dlls.isEmpty {
            var extra: [String: String] = [:]
            for item in dlls {
                let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { throw ValidationError("Use --dll name=value, such as nvapi64=disabled.") }
                extra[parts[0]] = parts[1]
            }
            try RecipePolicy.checkDLLOverrides(extra)
            var overrides = launched.overrides ?? LocalOverrides()
            overrides.dllOverrides = (overrides.dllOverrides ?? [:]).merging(extra) { _, new in new }
            launched.overrides = overrides
            print("For this launch only: \(extra.keys.sorted().map { "\($0)=\(extra[$0]!)" }.joined(separator: ", "))")
        }
        if diagnose {
            var overrides = launched.overrides ?? LocalOverrides()
            overrides.env = (overrides.env ?? [:]).merging(DiagnosticLaunch.environment) { _, diagnostic in diagnostic }
            launched.overrides = overrides
            print("Diagnostic launch: Wine logs DLL loads, exceptions and errors; the Metal HUD appears if the game draws with Metal.")
        }
        let recorder = measure ? PerformanceRecorder() : nil
        if let recorder {
            recorder.start()
            print("Measured launch: every frame's timing is recorded until the game exits (when it draws with Metal).")
        }
        if let point = try await engine.prepareWineMove(for: launched, progress: { print($0) }) {
            print("Saved a restore point (\(RestorePoint.describe(point.fromWine))). If the game doesn't work: distiller games restore \(entry.id) --rollback")
        }
        let resolved = engine.resolve(launched.recipe, overrides: launched.overrides)
        print("Starting \(entry.title) with \(resolved.graphics.displayName).")
        for note in resolved.appliedOverlayNotes { print("  Tuned for this Mac: \(note)") }
        let started = Date()
        let stream = recorder?.stream()
        // Starting a launcher that isn't running (for itself or a game): the player's start options apply.
        let active = await engine.activeBottlePrefixes()
        let startingLauncher = engine.launcherEntry(for: launched) != nil && !engine.isBottleActive(launched, active: active)
        let status = try await waitForExit { onExit in
            try engine.launch(launched, measured: measure, startingLauncher: startingLauncher,
                              onOutput: stream.map { stream in { stream.append($0) } }, onExit: onExit)
        }
        if let recorder {
            if let summary = recorder.stop() {
                print(Self.describe(summary))
            } else {
                print("No frame timings arrived: the game didn't draw with Metal (WineD3D draws with OpenGL), or it never showed a frame.")
            }
        }
        // Read again: the app may have changed the entry during a long session.
        var updated = (try? engine.library.game(id: entry.id)) ?? entry
        updated.lastPlayedAt = Date()
        updated.secondsPlayed += Date().timeIntervalSince(started)
        try engine.library.upsert(updated)
        print("\(entry.title) exited with status \(status). Log: \(engine.runner.latestLog(named: entry.id)?.path ?? "none")")
    }
}

// MARK: - community

struct CommunityCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "community",
        abstract: "Browse shared recipes and report results.",
        subcommands: [Refresh.self, Search.self, CommunityReportCommand.self, ReportLink.self]
    )

    struct Refresh: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Download the latest recipe index.")

        func run() async throws {
            let engine = try makeEngine()
            let index = try await CommunityClient(paths: engine.paths).refreshIndex()
            print("\(index.games.count) games, \(index.games.reduce(0) { $0 + $1.recipes.count }) recipes (generated \(index.generatedAt)).")
        }
    }

    struct Search: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Search the downloaded index, ranked for this Mac.")

        @Argument(help: "Words in the game's title.")
        var query: String

        func run() throws {
            let engine = try makeEngine()
            guard let index = CommunityClient(paths: engine.paths).cachedIndex() else {
                print("No index downloaded yet. Run: distiller community refresh")
                return
            }
            let matches = index.games.filter { $0.title.localizedCaseInsensitiveContains(query) }
            if matches.isEmpty { print("No games match \"\(query)\".") }
            for game in matches {
                print(game.title)
                for ranked in RecipeRanker.rank(game.recipes, for: engine.hardware) {
                    let score = ranked.rating.map { "score \(Int($0.rounded()))" } ?? "not rated"
                    let stars = ranked.recipe.summary.stars.map { String(format: ", %.1f stars", $0) } ?? ""
                    print("  \(ranked.recipe.id)\t\(score)\(stars)\t\(ranked.evidence)\t\(ranked.recipe.path)")
                }
            }
        }
    }

    struct ReportLink: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "report-link",
            abstract: "Print a pre-filled GitHub link for reporting how a game ran, without signing in (not measured)."
        )

        @Argument(help: "The game ID, from 'distiller games'.")
        var game: String

        @Option(help: "Your rating of how it was to play, 0 (unplayable) to 5 stars.")
        var stars: Int

        @Flag(help: "The game crashed or had to be quit.")
        var crashed = false

        @Option(help: "Anything others should know.")
        var notes: String = ""

        func run() async throws {
            let engine = try makeEngine()
            let entry = try findGame(game, in: engine)
            let recipe = try await publishedRecipe(for: entry, engine: engine)
            let stack = try? engine.selectStack(for: entry)
            let url = CommunityClient(paths: engine.paths).reportURL(
                gameSlug: entry.recipe.game.slug,
                recipeID: recipe.id,
                hardware: engine.hardware,
                stars: min(max(stars, 0), 5),
                crashed: crashed,
                wineVersion: stack.map { $0.wine.manifest.composedFrom?.first ?? $0.wine.id },
                graphicsVersion: stack?.graphics?.id,
                notes: notes
            )
            print(url.absoluteString)
        }
    }
}

struct CommunityReportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "report",
        abstract: "Report how a game ran: your rating, whether it crashed, and its latest recorded session (measured), filed with your GitHub sign-in.",
        discussion: "Record a session first with Record Performance in the app, or: distiller launch <game> --measure. Not signed in? Use: distiller community report-link"
    )

    @Argument(help: "The game ID, from 'distiller games'.")
    var game: String

    @Option(help: "Your rating of how it was to play, 0 (unplayable) to 5 stars.")
    var stars: Int

    @Flag(help: "The game crashed or had to be quit.")
    var crashed = false

    @Flag(help: "Leave out the recorded session (the report isn't measured).")
    var unmeasured = false

    @Option(help: "Anything others should know.")
    var notes: String = ""

    @Flag(help: "File it without asking.")
    var yes = false

    func run() async throws {
        guard (0...5).contains(stars) else { throw ValidationError("--stars is 0 to 5.") }
        let engine = try makeEngine()
        let entry = try findGame(game, in: engine)
        guard let token = KeychainTokenStore().load() else {
            throw ValidationError("Sign in first (distiller github login), or report without measurements: distiller community report-link \(game) --stars \(stars)")
        }
        let recipe = try await publishedRecipe(for: entry, engine: engine)
        var draft = reportDraft(for: entry, engine: engine, stars: stars, crashed: crashed, notes: notes, measured: !unmeasured)
        draft.revision = recipe.revision
        let issue = try RecipeSubmitter.reportIssue(draft, gameSlug: entry.recipe.game.slug, recipeID: recipe.id,
                                                    gameTitle: entry.title, hardware: engine.hardware)
        print(issue.title + "\n\n" + issue.body)
        if !yes {
            print("File this on GitHub? [y/N] ", terminator: "")
            guard let answer = readLine()?.lowercased(), answer == "y" || answer == "yes" else { throw ValidationError("Not filed.") }
        }
        let url = try await RecipeSubmitter(repository: .default, token: token)
            .fileReport(draft, gameSlug: entry.recipe.game.slug, recipeID: recipe.id, gameTitle: entry.title, hardware: engine.hardware)
        print("Filed: \(url.absoluteString)")
    }
}

/// The published recipe a report on `game` is about. A report has to name the recipe it ran,
/// so a game whose recipe isn't in the catalogue as it is now is submitted instead (with the report).
func publishedRecipe(for game: Game, engine: DistillerEngine) async throws -> IndexRecipe {
    let client = CommunityClient(paths: engine.paths)
    let index: CommunityIndex?
    do { index = try await client.refreshIndex() } catch { index = client.cachedIndex() }
    var published: Recipe?
    if let index, let entry = CommunityMatch.indexRecipe(for: game, in: index) {
        published = try? await client.fetchRecipe(entry)
    }
    switch CommunityMatch.reportTarget(for: game, in: index, published: published) {
    case .published(let recipe):
        return recipe
    case .notPublished:
        throw ValidationError("\(game.title)'s recipe isn't in the community catalogue as it is now (it's new, or its settings differ). A report has to name the recipe it ran, so submit yours with the report instead: distiller recipe submit \(game.id) --stars <0-5>")
    case .unknown:
        throw ValidationError("Couldn't download the community catalogue to tell which recipe \(game.title) runs. Try again when you're online.")
    }
}

/// Asks for a file the player downloads from a publisher's page in their own browser, until
/// they give one that passes `check` (when given) or cancel (an empty answer, or no terminal).
func askForPageDownload(_ request: PageDownloadRequest, check: ((URL) throws -> Void)?) -> URL? {
    print(request.prompt)
    print("Open the publisher's download page in your browser and download it for Windows:")
    print("  \(request.page.absoluteString)")
    while true {
        print("Path of the downloaded file (drag it here), or Enter to cancel: ", terminator: "")
        guard let line = readLine() else { return nil }
        var path = line.trimmingCharacters(in: .whitespaces)
        if path.isEmpty { return nil }
        // Paths dragged into Terminal are quoted or have escaped spaces.
        if path.count > 1, let first = path.first, (first == "'" || first == "\""), path.last == first {
            path = String(path.dropFirst().dropLast())
        }
        path = path.replacingOccurrences(of: "\\ ", with: " ")
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else {
            print("There's no file at \(url.path).")
            continue
        }
        do {
            try check?(url)
            return url
        } catch {
            print("\(url.lastPathComponent) isn't the file the recipe expects: \(error.localizedDescription)")
        }
    }
}

/// Lists an install's steps before it starts, with a note on the slow ones.
func printInstallPlan(_ tasks: [InstallTask]) {
    print("Installing in \(tasks.count) steps:")
    for task in tasks {
        print("  \(task.id). \(task.title)\(task.note.map { _ in " (can take a long time)" } ?? "")")
    }
}

/// Prints each step as it starts, and anything it adds while running.
@Sendable func printInstallProgress(_ progress: InstallProgress) {
    print("[\(progress.step)/\(progress.total)] \(progress.message)")
}

extension LauncherOptions.StartView: ExpressibleByArgument {}
extension LauncherOptions.FriendsStatus: ExpressibleByArgument {}

/// How Steam starts on this Mac: its view and Friends status (not part of any recipe).
struct SteamOptionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "steam-options",
        abstract: "Show or set how Distiller starts Steam: its view and your Friends status."
    )

    @Argument(help: "Steam's entry, from 'distiller games'.")
    var steam: String

    @Option(help: "normal or big_picture.")
    var start: LauncherOptions.StartView?

    @Option(help: "online, away, invisible or offline (signed out of Friends).")
    var friends: LauncherOptions.FriendsStatus?

    @Flag(help: "Back to how Steam leaves things (no view or Friends status set).")
    var reset = false

    func run() throws {
        let engine = try makeEngine()
        let entry = try findGame(steam, in: engine)
        guard engine.launcherKind(of: entry) == .steam else { throw ValidationError("\(entry.title) isn't Steam's entry.") }
        var options = reset ? LauncherOptions() : (entry.launcherOptions ?? LauncherOptions())
        if let start { options.startView = start }
        if let friends { options.friends = friends }
        if reset || start != nil || friends != nil { try engine.setLauncherOptions(options, for: entry.id) }
        print("When Distiller starts \(entry.title): \(options.startView?.displayName ?? "as Steam left it"); Friends: \(options.friends?.displayName ?? "left as is").")
    }
}

/// What's running in each bottle: Wine's processes and the Windows programs they started.
struct BottlesRunning: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "running", abstract: "List the Windows programs running in each bottle.")

    func run() async throws {
        let engine = try makeEngine()
        let processes = await engine.bottleProcesses()
        let bottles = engine.bottles.list()
        if processes.commands.isEmpty { print("Nothing is running in any bottle.") }
        for (prefix, commands) in processes.commands.sorted(by: { $0.key < $1.key }) {
            let name = bottles.first { engine.bottles.prefix(of: $0).path == prefix }?.name ?? prefix
            let windows = DistillerEngine.windowSizes(ownedBy: Set(processes.pids[prefix] ?? []))
                .map { "\(Int($0.width))×\(Int($0.height))" }
            print("\(name)\(processes.active.contains(prefix) ? "" : " (Wine not running)")\(windows.isEmpty ? "" : ", windows: " + windows.joined(separator: ", ")):")
            for command in commands.sorted() {
                print("  " + String(command.prefix(150)))
            }
        }
    }
}

/// A game's shortcut app: opens the game like a Mac app of its own.
struct ShortcutCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "shortcut",
        abstract: "Make a Mac app that starts a game (with its icon), such as /Applications/Guild Wars 2.app."
    )

    @Argument(help: "The game ID, from 'distiller games'.")
    var game: String

    @Option(help: "The folder to put it in.")
    var to: String = "/Applications"

    func run() async throws {
        let engine = try makeEngine()
        let entry = try findGame(game, in: engine)
        // The shortcut program ships next to this command (inside Distiller.app, or a build folder).
        let here = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        let program = here.appendingPathComponent(ShortcutApp.programName)
        let name = entry.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let destination = URL(fileURLWithPath: (to as NSString).expandingTildeInPath, isDirectory: true).appendingPathComponent("\(name).app")
        // Inside Distiller.app (Contents/Helpers): remember which copy made it.
        let app = here.deletingLastPathComponent().deletingLastPathComponent()
        let made = try await engine.createShortcut(for: entry, program: program, at: destination,
                                                   distillerApp: app.pathExtension == "app" ? app : nil)
        print("Made \(made.path). Open it to start \(entry.title).")
    }
}

/// Gets what games in the library need that isn't installed, such as the Wine family a game's
/// bottle was made with after it was removed.
struct GameRepairCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "repair",
        abstract: "Download what your games need that isn't installed (such as the Wine their bottles were made with)."
    )

    @Argument(help: "A game ID (default: every game).")
    var game: String?

    @Flag(help: "Don't ask before downloading a source labelled as including Apple's D3DMetal.")
    var yes = false

    func run() async throws {
        let engine = try makeEngine()
        var needs = engine.libraryNeeds()
        if let game {
            guard let found = engine.library.load().first(where: { $0.id == game }) else {
                throw ValidationError("No game \(game). See: distiller games")
            }
            let owner = found.launchedBy?.launcherID ?? found.id
            needs = needs.filter { $0.games.contains { $0.id == owner } }
        }
        if needs.isEmpty {
            print(game == nil ? "Your games have everything they need." : "\(game!) has everything it needs.")
            return
        }
        for need in needs {
            switch need.need.state {
            case .download(let source, let version): print("\(need.gameNames): \(source.name) \(version.version), to download")
            case .unavailable(let reason): print("\(need.gameNames): \(reason)")
            case .describe(let missing): print("\(need.gameNames): no source provides the \(missing.tag) family")
            case .installed: break
            }
        }
        let downloads = needs.filter { $0.need.download != nil }
        guard !downloads.isEmpty else { throw ExitCode.failure }
        let labelled = downloads.compactMap { $0.need.download?.source }.filter { $0.containsD3DMetal == true }
        if !labelled.isEmpty, !yes {
            print("\(labelled.map(\.name).joined(separator: ", ")) includes Apple's D3DMetal. Its publisher answers for distributing it under Apple's terms; Distiller doesn't host or provide it. Download it? [y/N] ", terminator: "")
            guard let answer = readLine()?.lowercased(), answer == "y" || answer == "yes" else { throw ValidationError("Cancelled. Nothing was downloaded.") }
        }
        try await EnvironmentSetup(engine: engine).installLibraryNeeds(downloads) { print("  \($0)") }
        print("Done.")
    }
}

/// Trying other setups for a game (another Wine, another graphics layer), as in the app's
/// Bottle ▸ Setups.
struct GameSetupsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "setups",
        abstract: "Try a game with another Wine or graphics layer, play it, then use a setup or discard it.",
        subcommands: [List.self, Try.self, Play.self, Use.self, Discard.self, Wines.self, Builds.self]
    )

    static func game(_ id: String, engine: DistillerEngine) throws -> Game {
        guard let game = engine.library.load().first(where: { $0.id == id }) else { throw ValidationError("No game \(id). See: distiller games") }
        return game
    }

    static func trial(_ id: String, of game: Game) throws -> GameTrial {
        // A launcher's game: its setups are the launcher's.
        let owner = (try? makeEngine())?.trialOwner(for: game) ?? game
        guard let trial = owner.trials?.first(where: { $0.id == id }) else {
            throw ValidationError("\(game.title) has no setup \(id). See: distiller games setups list \(game.id)")
        }
        return trial
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List a game's setups, with their best recordings.")
        @Argument(help: "The game ID.") var game: String

        func run() throws {
            let engine = try makeEngine()
            let game = try GameSetupsCommand.game(game, engine: engine)
            let records = engine.performanceRecords(for: game.id)
            func best(_ wine: String, _ layer: String?, _ extras: [String]?) -> String {
                guard let top = records.filter({ $0.wine == wine && $0.graphics == layer && ($0.extras ?? []) == (extras ?? []) }).map(\.summary).max(by: { $0.fpsAverage < $1.fpsAverage }) else {
                    return "not recorded"
                }
                return "best \(Int(top.fpsAverage.rounded())) FPS, 1% low \(Int(top.fps1PercentLow.rounded()))"
            }
            if let stack = try? engine.selectStack(for: game) {
                let wine = stack.wine.manifest.composedFrom?.first ?? stack.wine.id
                let graphics = stack.graphics?.manifest.displayName ?? GraphicsBackend.wined3d.displayName
                let extras = engine.extraIDs(for: game)
                let names = ([wine, graphics] + (extras ?? []).map { $0.replacingOccurrences(of: "@", with: " ") }).joined(separator: " + ")
                print("(the game's)\t\(names)\t\(best(wine, stack.graphics?.id, extras))")
            }
            let sharing = engine.gamesSharingSetup(with: game)
            if !sharing.isEmpty {
                print("These are \(engine.trialOwner(for: game).title)'s setups; using one also changes: " + sharing.map(\.title).joined(separator: ", "))
            }
            for trial in engine.trialOwner(for: game).trials ?? [] {
                let played = engine.trialGame(game, trial)
                let layer = (try? engine.selectStack(for: played))?.graphics?.id
                print("\(trial.id)\t\(trial.label)\t\(best(trial.wine, layer, engine.extraIDs(for: played)))")
            }
        }
    }

    struct Wines: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the Wine builds a setup can use (installed, or to download).")
        func run() throws {
            for wine in try makeEngine().trialWines() {
                print("\(wine.id)\t\(wine.family)\t\(wine.displayName)\(wine.isInstalled ? "" : " (to download)")")
            }
        }
    }

    struct Builds: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the builds of a graphics layer a setup can use: versions, and the one a Wine build includes.")
        @Option(help: "dxvk, dxmt or d3dmetal.") var graphics: GraphicsBackend
        @Option(help: "The Wine build, id@version: also lists the layer it includes, if it has one.") var wine: String?

        func run() throws {
            let engine = try makeEngine()
            let choice = wine.flatMap { id in engine.trialWines().first { $0.id == id } }
            for build in engine.trialGraphicsBuilds(graphics, wine: choice) {
                print("\(build.build ?? "(latest)")\t\(build.displayName)\(build.problem.map { " (known problem: \($0))" } ?? "")")
            }
        }
    }

    struct Try: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Make a setup to try: a copy of the game's bottle with another Wine (or its own bottle, for another graphics layer).")
        @Argument(help: "The game ID.") var game: String
        @Option(help: "The Wine build, id@version (see: distiller games setups wines).") var wine: String
        @Option(help: "wined3d, dxvk, dxmt or d3dmetal.") var graphics: GraphicsBackend = .wined3d
        @Option(help: "Which build of the graphics layer: a version, or 'bundled' for the one the Wine build includes (see: distiller games setups builds).") var build: String?
        @Option(help: "A Direct3D wrapper for older games, tag or tag@version (see: distiller sources list).") var wrapper: String?
        @Option(help: "A Vulkan driver instead of the Wine build's, tag or tag@version, such as moltenvk@1.4.2.") var vulkanDriver: String?
        @Flag(help: "Install the recipe again into a fresh bottle instead of copying the game's bottle.") var reinstall = false

        func run() async throws {
            let engine = try makeEngine()
            let game = try GameSetupsCommand.game(game, engine: engine)
            guard let choice = engine.trialWines().first(where: { $0.id == wine }) else {
                throw ValidationError("\(wine) isn't a Wine build Distiller has or can download. See: distiller games setups wines")
            }
            var supplied = UserSupplied()
            if reinstall { supplied = (try? engine.rebuildItems(for: game)) ?? UserSupplied() }
            let trial = try await engine.createTrial(for: game, wine: choice, graphics: graphics, graphicsBuild: build,
                                                     wrapper: wrapper, vulkanDriver: vulkanDriver,
                                                     reinstall: reinstall, supplied: supplied) { print("  \($0)") }
            print("Made \(trial.label) (\(trial.id)). Play it with: distiller games setups play \(game.id) \(trial.id)")
        }
    }

    struct Play: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Play a setup and wait for the game to exit.")
        @Argument(help: "The game ID.") var game: String
        @Argument(help: "The setup's ID.") var setup: String
        @Flag(help: "Record the frame rate, as launch --measure does.") var measure = false

        func run() async throws {
            let engine = try makeEngine()
            let game = try GameSetupsCommand.game(game, engine: engine)
            let played = engine.trialGame(game, try GameSetupsCommand.trial(setup, of: game))
            let process = try engine.launch(played, measured: measure)
            process.waitUntilExit()
        }
    }

    struct Use: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Use a setup for the game (its own bottle is kept until you keep or switch back, as after a rebuild).")
        @Argument(help: "The game ID.") var game: String
        @Argument(help: "The setup's ID.") var setup: String

        func run() throws {
            let engine = try makeEngine()
            let game = try GameSetupsCommand.game(game, engine: engine)
            let sharing = engine.gamesSharingSetup(with: game)
            if !sharing.isEmpty {
                print("This also changes " + sharing.map(\.title).joined(separator: ", ") + " (they share one bottle).")
            }
            let updated = try engine.useTrial(game, try GameSetupsCommand.trial(setup, of: game))
            print("\(updated.title) now uses \(updated.recipe.stack.runner.source ?? updated.recipe.stack.runner.family) \(updated.recipe.stack.runner.version ?? "") with \(updated.recipe.stack.graphics.displayName).")
            if updated.rebuild != nil { print("Its previous bottle is kept: distiller games rebuild \(updated.id) --keep (or --switch-back)") }
        }
    }

    struct Discard: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Discard a setup (and its bottle, if it has one of its own).")
        @Argument(help: "The game ID.") var game: String
        @Argument(help: "The setup's ID.") var setup: String

        func run() throws {
            let engine = try makeEngine()
            let game = try GameSetupsCommand.game(game, engine: engine)
            try engine.discardTrial(game, try GameSetupsCommand.trial(setup, of: game))
            print("Discarded.")
        }
    }
}
