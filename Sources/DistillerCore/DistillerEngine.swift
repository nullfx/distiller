import Foundation

/// The one entry point the app and the CLI use. Everything Wine-related goes through here.
public final class DistillerEngine: @unchecked Sendable {
    public let paths: DistillerPaths
    public let components: ComponentStore
    public let bottles: BottleStore
    public let library: LibraryStore
    public let runner: WineRunner
    public let installer: RecipeInstaller
    private let hardwareLock = NSLock()
    private var probedHardware: HardwareProfile
    /// Probed once at start; `refreshHardware()` probes again, for example after Rosetta is installed.
    public var hardware: HardwareProfile {
        hardwareLock.lock()
        defer { hardwareLock.unlock() }
        return probedHardware
    }

    public init(paths: DistillerPaths = DistillerPaths(), hardware: HardwareProfile? = nil) throws {
        try paths.ensureDirectories()
        self.paths = paths
        self.components = ComponentStore(paths: paths)
        self.bottles = BottleStore(paths: paths)
        self.library = LibraryStore(paths: paths)
        self.runner = WineRunner(paths: paths)
        self.installer = RecipeInstaller(runner: runner, bottles: bottles, components: components)
        self.probedHardware = hardware ?? HardwareProbe.current()
    }

    public func refreshHardware() {
        let fresh = HardwareProbe.current()
        hardwareLock.lock()
        probedHardware = fresh
        hardwareLock.unlock()
    }

    public func resolve(_ recipe: Recipe, overrides: LocalOverrides? = nil) -> ResolvedRecipe {
        RecipeResolver.resolve(recipe, for: hardware, overrides: overrides)
    }

    /// Picks the newest Wine build that satisfies the recipe and the graphics layer it names,
    /// and composes them. Fails with a clear message when something is missing.
    /// Chooses the Wine build for `resolved`: the newest one that meets the recipe's runner
    /// requirement, that can run its graphics layer (D3DMetal and DXMT need `macdrv_*`
    /// exports), and, for an existing `bottle`, that won't harm it: the same build or family
    /// as the one that made the bottle, at the same or a newer version. Wine upgrades a
    /// bottle in place but can't safely go back, and other kinds of Wine may not read it.
    public func chooseWine(for resolved: ResolvedRecipe, bottle: Bottle? = nil) throws -> InstalledComponent {
        var candidates = components.wineCandidates(for: resolved.runner)
        if bottle == nil {
            // A new bottle: not a version its source says doesn't work, if there's another.
            let usable = usableWineCandidates(for: resolved.runner)
            if !usable.isEmpty { candidates = usable }
        }
        guard !candidates.isEmpty else {
            let minimum = resolved.runner.minVersion.map { " \($0) or later" } ?? ""
            let family = resolved.runner.family == "any" ? "" : "\(resolved.runner.family) "
            throw DistillerError.componentNotFound("a \(family)Wine build\(minimum)")
        }
        var allowed = candidates
        if let bottle, let kept = bottle.stayOn?.wine {
            // The player keeps this game on one build.
            guard let match = candidates.first(where: { $0.id == kept }) else {
                throw DistillerError.componentNotFound(
                    "\(kept.replacingOccurrences(of: "@", with: " ")), which \(bottle.name) stays on (choose Follow Updates in its Bottle settings to use another)"
                )
            }
            allowed = [match]
        } else if let bottle {
            let made = BottleWine(bottle.wine)
            let original = components.installed().first { $0.manifest.kind == .wine && $0.manifest.id == made.id }
            allowed = candidates.filter { Self.wine($0, canOpen: bottle, madeBy: original) }
            if allowed.isEmpty {
                let name = original.map { "\($0.manifest.displayName.components(separatedBy: " ").dropLast().joined(separator: " ")) \(made.version)" }
                    ?? "\(made.id) \(made.version)"
                throw DistillerError.bottleNeedsItsWine(
                    "\(bottle.name)'s bottle was made with \(name). Running it with an older or different kind of Wine build can damage it. Install \(name) or newer, or create a new bottle for the other Wine build."
                )
            }
        }
        // Fail clearly rather than let the game crash in a layer this Wine can't run.
        guard let wine = allowed.first(where: { WineCapabilities.canRun(resolved.graphics, on: $0) }) else {
            throw DistillerError.graphicsNeedsOtherWine(WineCapabilities.whyNot(resolved.graphics))
        }
        return wine
    }

    /// Whether `candidate` can run `bottle` without harming it: the same build, or the same
    /// family as `original` (the build that made it, if still installed), at the same or a
    /// newer version than the bottle last ran with.
    static func wine(_ candidate: InstalledComponent, canOpen bottle: Bottle, madeBy original: InstalledComponent?) -> Bool {
        let made = BottleWine(bottle.wine)
        let sameKind = candidate.manifest.id == made.id
            || (original?.manifest.family != nil && candidate.manifest.family == original?.manifest.family)
        return sameKind && VersionNumber(candidate.manifest.version) >= VersionNumber(made.version)
    }

    /// The Wine build (with its graphics layer merged in, when needed) to run `resolved` with.
    /// Pass the bottle for anything that runs in an existing one.
    public func selectStack(for resolved: ResolvedRecipe, bottle: Bottle? = nil) throws -> (wine: InstalledComponent, graphics: InstalledComponent?) {
        let wine = try chooseWine(for: resolved, bottle: bottle)
        if wine.requiresRosetta && !hardware.rosetta {
            throw DistillerError.rosettaUnavailable(wine.manifest.displayName)
        }
        var graphics: InstalledComponent?
        if resolved.graphics != .wined3d {
            graphics = try graphicsLayer(resolved.graphics, version: resolved.graphicsVersion, build: resolved.graphicsBuild,
                                         wine: wine, for: bottle)
        }
        // A Wine build's own layer is already in it: nothing to merge.
        if let graphics, BundledGraphics.isBundled(graphics) { return (wine, graphics) }
        let composed = try StackComposer.compose(wine: wine, graphics: graphics, store: components)
        return (composed, graphics)
    }

    /// The graphics layer for a game: the build the player chose on this Mac
    /// (`LocalOverrides.graphicsBuild`: a version, or the one included with `wine`), else
    /// `graphicsLayer(_:version:for:)`.
    func graphicsLayer(_ backend: GraphicsBackend, version: String?, build: String?, wine: InstalledComponent,
                       for bottle: Bottle?) throws -> InstalledComponent {
        switch build {
        case nil:
            return try graphicsLayer(backend, version: version, for: bottle)
        case BundledGraphics.build?:
            guard let layer = BundledGraphics.layer(backend, in: wine) else {
                throw DistillerError.componentNotFound("\(backend.displayName) included with \(wine.manifest.displayName) (it doesn't include one; choose another build in the game's Versions)")
            }
            return layer
        case let chosen?:
            guard let layer = components.graphicsLayer(backend, version: chosen) else {
                throw DistillerError.componentNotFound("\(backend.displayName) \(chosen), chosen for this game")
            }
            return layer
        }
    }

    /// The graphics layer for `backend`: the version `bottle` stays on, if it stays on one of
    /// this layer, otherwise the active version.
    /// The graphics layer for a bottle: the version it stays on (the player's choice on this
    /// Mac), else the version the recipe pins, else the active one.
    func graphicsLayer(_ backend: GraphicsBackend, version: String? = nil, for bottle: Bottle?) throws -> InstalledComponent {
        if let kept = bottle?.stayOn?.graphics {
            let installed = components.installed()
            if let match = installed.first(where: { $0.id == kept }) {
                if match.manifest.provides == backend { return match }
            } else if let id = kept.split(separator: "@").first,
                      installed.contains(where: { $0.manifest.id == id && $0.manifest.provides == backend }) {
                throw DistillerError.componentNotFound(
                    "\(kept.replacingOccurrences(of: "@", with: " ")), which \(bottle?.name ?? "this game") stays on (choose Follow Updates in its Bottle settings to use another)"
                )
            }
        }
        if let version {
            guard let pinned = components.graphicsLayer(backend, version: version) else {
                throw DistillerError.componentNotFound("\(backend.displayName) \(version), which the recipe pins")
            }
            return pinned
        }
        guard let layer = components.graphicsLayer(backend) else {
            throw DistillerError.componentNotFound(backend.displayName)
        }
        return layer
    }

    /// `selectStack` for a game in its own bottle. When it picks a newer Wine than the bottle
    /// last ran with, the bottle records it: Wine upgrades the bottle on that run, so older
    /// builds are no longer safe for it.
    public func selectStack(for game: Game, recordUpgrade: Bool = false) throws -> (wine: InstalledComponent, graphics: InstalledComponent?) {
        var bottle = try bottles.bottle(id: game.bottleID)
        let stack = try selectStack(for: resolve(game.recipe, overrides: game.overrides), bottle: bottle)
        if recordUpgrade {
            let base = stack.wine.manifest.composedFrom?.first.flatMap(components.component(withID:)) ?? stack.wine
            let made = BottleWine(bottle.wine)
            var changed = bottle
            if VersionNumber(base.manifest.version) > VersionNumber(made.version) || base.manifest.id != made.id {
                changed.wine = base.id
            }
            if let graphics = stack.graphics { changed.graphics = graphics.id }
            if changed != bottle {
                bottle = changed
                try bottles.save(bottle)
            }
        }
        return stack
    }

    /// Creates a bottle, runs the recipe's install, and adds the game to the library.
    /// On failure the bottle is kept so its logs and files can be inspected.
    public func install(
        recipe: Recipe,
        supplied: UserSupplied = UserSupplied(),
        authored: Bool = false,
        cancellation: InstallCancellation? = nil,
        progress: @escaping @Sendable (InstallProgress) -> Void = { _ in }
    ) async throws -> Game {
        try RecipeLoader.validate(recipe)
        if recipe.isStaged {
            throw DistillerError.invalidRecipe("\(recipe.game.title) runs through its launcher: the launcher installs it next to itself (installStagedRecipe), not in a bottle of its own.")
        }
        if SteamLibrary.gameAppID(in: recipe) != nil {
            throw DistillerError.invalidRecipe("\(recipe.game.title) is a Steam game: Steam installs it next to itself (installSteamGame), not in a bottle of its own.")
        }
        try paths.requireAvailable(.wine)
        let resolved = resolve(recipe)
        let stack = try selectStack(for: resolved)
        let plan = InstallPlan.tasks(for: resolved)
        try cancellation?.check()
        progress(InstallProgress(step: 1, total: plan.count, message: plan[0].title))
        let bottle = try await bottles.makeBottle(name: recipe.game.title, wine: stack.wine, runner: runner)
        // Add the game before running steps, so a failed install still shows up and can be fixed.
        var game = Game(id: bottle.id, title: recipe.game.title, bottleID: bottle.id, recipe: recipe, authored: authored ? true : nil)
        if authored {
            try library.upsert(game)
            try writeRecipeFile(for: game)
        }
        // Cancelling stops every program in the new bottle, which ends the running step.
        let environment = WineEnvironment.build(prefix: bottles.prefix(of: bottle), wine: stack.wine, graphics: stack.graphics, resolved: resolved)
        let runner = self.runner
        cancellation?.onCancel {
            Task { try? await runner.killAll(wine: stack.wine, environment: environment) }
        }
        do {
            let notes = try await installer.install(
                resolved, in: bottle, wine: stack.wine, graphics: stack.graphics, supplied: supplied,
                cancellation: cancellation, progress: progress
            )
            if !notes.changedInstallers.isEmpty { game.installerChanged = true }
            try cancellation?.check()
        } catch {
            guard cancellation?.isCancelled == true else { throw error }
            // The player stopped it: nothing of theirs is in the new bottle, so it goes.
            try? await runner.killAll(wine: stack.wine, environment: environment)
            if authored { try? library.remove(id: game.id) }
            try? bottles.delete(bottle)
            throw CancellationError()
        }
        game.log(InstallLog.Event(action: .installed, setup: InstallLog.setupFingerprint(recipe), publicInstaller: InstallLog.isPublic(recipe)))
        try library.upsert(game)
        // An installer that was cancelled or failed often exits normally, so check its result.
        // The game stays in the library (marked as missing its program), where it can be
        // removed with its bottle.
        if let missing = Self.missingLaunchProgram(resolved, root: bottles.root(of: bottle)) {
            throw DistillerError.setupFailed(
                "The installer closed, but \(missing) isn't in the bottle, so \(recipe.game.title) didn't install. "
                + "If the installer was cancelled or showed an error, remove the game from your library (that removes its bottle too) and install it again.")
        }
        return game
    }

    /// The recipe's launch program (as the recipe names it) when the bottle doesn't have it.
    static func missingLaunchProgram(_ resolved: ResolvedRecipe, root: URL) -> String? {
        guard let exe = resolved.launch?.exe, let program = try? BottlePath.resolve(exe, in: root) else { return nil }
        return FileManager.default.fileExists(atPath: program.followingSymlinks.path) ? nil : exe
    }

    /// The pre-authoring form, kept for callers that only supply files.
    public func install(
        recipe: Recipe,
        userFiles: [String: URL],
        progress: @escaping @Sendable (InstallProgress) -> Void = { _ in }
    ) async throws -> Game {
        try await install(recipe: recipe, supplied: UserSupplied(files: userFiles), progress: progress)
    }

    /// Starts a game from the library. `measured` turns on frame timing for this launch only
    /// (`MeasuredLaunch`); `onOutput` gets the game's output as it arrives (feed it to a
    /// `PerformanceRecorder`'s stream). Both callbacks run on a background thread.
    public func launch(
        _ game: Game,
        measured: Bool = false,
        startingLauncher: Bool = false,
        onOutput: (@Sendable (Data) -> Void)? = nil,
        onExit: (@Sendable (Int32) -> Void)? = nil
    ) throws -> Process {
        var game = game
        // The Metal HUD as the player chose (and frame logging for a measured launch), for this
        // launch only: over the recipe's and the player's environment.
        let hud = (game.metalHUD ?? .off).environment(measured: measured)
        if !hud.isEmpty {
            var overrides = game.overrides ?? LocalOverrides()
            overrides.env = (overrides.env ?? [:]).merging(hud) { _, launch in launch }
            game.overrides = overrides
        }
        try paths.requireAvailable(.bottles)
        try paths.requireAvailable(.wine)
        let bottle = try bottles.bottle(id: game.bottleID)
        let resolved = resolve(game.recipe, overrides: game.overrides)
        guard let launch = resolved.launch else {
            throw DistillerError.invalidRecipe("it has no launch section, so Distiller doesn't know which program to start.")
        }
        let stack = try selectStack(for: game, recordUpgrade: true)
        let root = bottles.root(of: bottle)
        let prefix = bottles.prefix(of: bottle)
        if let graphics = stack.graphics {
            try GraphicsPlacer.installPrefixDLLs(graphics, prefix: prefix)
        }
        var env = WineEnvironment.build(prefix: prefix, wine: stack.wine, graphics: stack.graphics, resolved: resolved)
        // A Direct3D wrapper and a Vulkan driver: their files in the bottle, their overrides and
        // driver in this launch's environment. A launcher starts its games with its own
        // environment, so a launcher's games can't use them yet.
        var stackSpec = game.recipe.stack
        stackSpec.graphics = resolved.graphics
        if stackSpec.hasExtras {
            guard game.launchedBy == nil else {
                throw DistillerError.invalidRecipe("\(game.title) starts through its launcher, which doesn't pass a Direct3D wrapper or Vulkan driver on to it yet. Remove them from its setup.")
            }
            let extras = try stackExtras(for: stackSpec)
            try extras.place(in: prefix, user: env["USER"] ?? NSUserName())
            extras.apply(to: &env)
        }
        applyKeyboardSettings(to: prefix)
        applyDPI(of: bottle, to: prefix)
        // Following links matters for games used in place from another drive: Wine names a
        // file by the drive whose folder is nearest above it, so the real path runs the game
        // from D: (or E:, …) instead of from a link on C:.
        // A game used in place writes to its own folder (for example a large data file it
        // updates at start), so it must never run against a missing drive.
        if case .unavailable(let reason) = availability(of: game) {
            throw DistillerError.storageUnavailable(reason)
        }
        let program = try BottlePath.resolve(launch.exe, in: root).followingSymlinks
        let workingDirectory = try launch.workingDir.map { try BottlePath.resolve($0, in: root).followingSymlinks }
            ?? program.deletingLastPathComponent()
        let prefixPath = prefix.followingSymlinks.path + "/"
        if !workingDirectory.path.hasPrefix(prefixPath) {
            try DriveMapper.mapVolume(of: workingDirectory, in: prefix)
        }
        // A launcher's game always starts through its launcher (for Steam, the player's
        // arguments follow; Steam passes them on to the game).
        var arguments = game.launchedBy.map { Self.launchArguments(kind: $0.kind, gameID: $0.gameID, recipeArgs: launch.args) } ?? (launch.args ?? [])
        // Starting Steam (for itself or a game): the player's view comes first.
        if startingLauncher, let launcher = launcherEntry(for: game), launcherKind(of: launcher) == .steam {
            arguments = (launcher.launcherOptions?.steamStartArguments ?? []) + arguments
            applySteamFriendsStatus(for: launcher)
        }
        return try runner.launch(
            program: program.path,
            arguments: arguments,
            wine: stack.wine,
            environment: env,
            workingDirectory: workingDirectory,
            logName: game.id,
            onOutput: onOutput,
            onExit: onExit
        )
    }

    /// The player's keyboard settings for Windows programs (Settings ▸ Games): Wine's macOS
    /// driver reads them from the bottle's registry when it starts, so they're written before
    /// every launch (`UserRegistryFile`); a bottle that's running picks them up next start.
    public func applyKeyboardSettings(to prefix: URL) {
        let settings = StorageSettings.load(fromSupportFolder: paths.root)
        let ctrl = settings.isCommandCtrl ? "y" : "n"
        let alt = settings.isOptionAlt ? "y" : "n"
        _ = try? UserRegistryFile.set(
            [("LeftCommandIsCtrl", ctrl), ("RightCommandIsCtrl", ctrl), ("LeftOptionIsAlt", alt), ("RightOptionIsAlt", alt)],
            key: #"Software\Wine\Mac Driver"#, in: prefix.appendingPathComponent("user.reg")
        )
    }

    /// The bottle's DPI (`Bottle.dpi`), written into its user.reg before every launch and run
    /// (`HKEY_CURRENT_USER\Control Panel\Desktop`, `LogPixels`), like the keyboard settings; a
    /// bottle that's running picks it up at its next start. A bottle without one is left alone,
    /// so Wine's default (96), or a value set with Wine's own tools, stays as it is.
    public func applyDPI(of bottle: Bottle, to prefix: URL) {
        guard let dpi = bottle.dpi else { return }
        writeDPI(.dword(UInt32(clamping: dpi)), to: prefix)
    }

    func writeDPI(_ value: UserRegistryFile.Value, to prefix: URL) {
        _ = try? UserRegistryFile.set([("LogPixels", value)], key: #"Control Panel\Desktop"#,
                                      in: prefix.appendingPathComponent("user.reg"))
    }

    /// Sets the DPI of `game`'s bottle (a launcher's game: the launcher's, which they share), or
    /// nil for Wine's default. Applies from the bottle's next start.
    @discardableResult
    public func setDPI(_ dpi: Int?, for game: Game) throws -> Bottle {
        if let dpi, !Bottle.dpiRange.contains(dpi) {
            throw DistillerError.invalidRecipe("\(dpi) DPI is outside what Windows offers (\(Bottle.dpiRange.lowerBound)–\(Bottle.dpiRange.upperBound)).")
        }
        var bottle = try bottles.bottle(id: game.bottleID)
        bottle.dpi = dpi == 96 ? nil : dpi
        try bottles.save(bottle)
        // Back to the default: the value goes now, when the player asks; launches leave it alone.
        writeDPI(bottle.dpi.map { .dword(UInt32(clamping: $0)) } ?? .delete, to: bottles.prefix(of: bottle))
        return bottle
    }

    /// Sets the Metal HUD for `game`'s launches (off clears it).
    @discardableResult
    public func setMetalHUD(_ mode: MetalHUD, for game: Game) throws -> Game {
        var updated = try library.game(id: game.id)
        updated.metalHUD = mode == .off ? nil : mode
        try library.upsert(updated)
        return updated
    }

    public func stop(_ game: Game) async throws {
        let bottle = try bottles.bottle(id: game.bottleID)
        let resolved = resolve(game.recipe, overrides: game.overrides)
        let stack = try selectStack(for: game)
        let env = WineEnvironment.build(prefix: bottles.prefix(of: bottle), wine: stack.wine, graphics: stack.graphics, resolved: resolved)
        try await runner.killAll(wine: stack.wine, environment: env)
    }

    /// Creates an empty bottle with a given Wine build (phase 0: no recipe needed).
    public func createBottle(name: String, wineID: String?) async throws -> Bottle {
        let wine: InstalledComponent?
        if let wineID {
            wine = components.component(withID: wineID)
        } else {
            wine = components.installed().first { $0.manifest.kind == .wine }
        }
        guard let wine, wine.manifest.kind == .wine else {
            throw DistillerError.componentNotFound(wineID.map { "Wine build \($0)" } ?? "a Wine build")
        }
        if wine.requiresRosetta && !hardware.rosetta {
            throw DistillerError.rosettaUnavailable(wine.manifest.displayName)
        }
        return try await bottles.makeBottle(name: name, wine: wine, runner: runner)
    }

    /// Runs any program in an existing bottle, such as "notepad". This is the phase 0 test.
    /// Runs a program in a bottle. Unless `logged` is false (Distiller asking a launcher to
    /// install a game), it goes in the install log of every entry in the bottle: anything may
    /// have changed there (`InstallLog`).
    public func run(program: String, arguments: [String], inBottle bottleID: String, logged: Bool = true, onExit: (@Sendable (Int32) -> Void)? = nil) throws -> Process {
        if logged {
            for var game in library.load() where game.bottleID == bottleID {
                game.log(InstallLog.Event(action: .ranProgram, program: program))
                try? library.upsert(game)
            }
        }
        try paths.requireAvailable(.bottles)
        try paths.requireAvailable(.wine)
        let bottle = try bottles.bottle(id: bottleID)
        guard let wine = components.component(withID: bottle.wine) else {
            throw DistillerError.componentNotFound("the Wine build \(bottle.wine) this bottle was made with")
        }
        let env = WineEnvironment.build(prefix: bottles.prefix(of: bottle), wine: wine, graphics: nil, resolved: nil)
        applyKeyboardSettings(to: bottles.prefix(of: bottle))
        applyDPI(of: bottle, to: bottles.prefix(of: bottle))
        return try runner.launch(
            program: program, arguments: arguments, wine: wine, environment: env,
            workingDirectory: nil, logName: "run-\(bottle.id)", onExit: onExit
        )
    }
}


/// The Wine build recorded in `Bottle.wine`: "wine-staging@11.21", or a composed build such
/// as "wine-staging+dxvk-macos@11.21" (the version is the Wine build's).
struct BottleWine {
    let id: String
    let version: String

    init(_ text: String) {
        let parts = text.split(separator: "@", maxSplits: 1).map(String.init)
        id = String((parts.first ?? text).split(separator: "+").first ?? "")
        version = parts.count > 1 ? parts[1] : "0"
    }
}
