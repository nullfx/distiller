import Foundation

/// Another setup being tried for a game: a Wine build and a graphics layer, played (and
/// recorded) side by side with the game's own setup before choosing one.
public struct GameTrial: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Method: String, Codable, Sendable {
        /// Only the graphics layer differs: the game's own bottle.
        case sameBottle = "same_bottle"
        /// A clone of the game's bottle, opened with the other Wine.
        case clone
        /// The recipe installed again into a fresh bottle with the other Wine.
        case reinstall
    }

    public var id: String
    public var bottleID: String
    /// The Wine build, "id@version".
    public var wine: String
    /// Its family, which the trial's recipe asks for.
    public var family: String
    public var graphics: GraphicsBackend
    public var method: Method
    public var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, wine, family, graphics, method
        case bottleID = "bottle_id"
        case createdAt = "created_at"
    }

    public init(id: String, bottleID: String, wine: String, family: String, graphics: GraphicsBackend, method: Method, createdAt: Date = Date()) {
        self.id = id
        self.bottleID = bottleID
        self.wine = wine
        self.family = family
        self.graphics = graphics
        self.method = method
        self.createdAt = createdAt
    }

    /// "Sikarugir 10.0_8 + DXMT" style, from the build's id.
    public var label: String { "\(wine.replacingOccurrences(of: "@", with: " ")) + \(graphics.displayName)" }
}

/// A Wine build a trial can use: installed, or a version a source lists (downloaded when the
/// trial is made).
public struct TrialWine: Identifiable, Equatable, Hashable, Sendable {
    public var componentID: String
    public var version: String
    public var family: String
    public var displayName: String
    public var isInstalled: Bool
    public var sourceTag: String?

    /// "id@version".
    public var id: String { "\(componentID)@\(version)" }
}

/// Why a trial couldn't be made by cloning the game's bottle (the app offers to reinstall).
public struct TrialCloneFailed: LocalizedError {
    public var wine: String
    public var reason: String
    public var errorDescription: String? {
        "\(wine) couldn't open a copy of the game's bottle (\(reason)). Installing the recipe again into a fresh bottle with it may work."
    }
}

extension DistillerEngine {
    /// The Wine builds a game's trial can use: every installed build, plus the version each
    /// published Wine source would install (newest without a known problem).
    public func trialWines() -> [TrialWine] {
        var wines: [TrialWine] = components.installed()
            .filter { $0.manifest.kind == .wine && $0.manifest.composedFrom == nil }
            .map { TrialWine(componentID: $0.manifest.id, version: $0.manifest.version, family: $0.manifest.family ?? $0.manifest.id,
                             displayName: $0.manifest.displayName, isInstalled: true, sourceTag: $0.manifest.id) }
        for source in componentSources.all where source.kind == .wine {
            guard let version = EnvironmentSetup.versionToInstall(of: source),
                  !wines.contains(where: { $0.componentID == source.tag && $0.version == version.version }) else { continue }
            wines.append(TrialWine(componentID: source.tag, version: version.version, family: source.family,
                                   displayName: "\(source.name) \(version.version)", isInstalled: false, sourceTag: source.tag))
        }
        return wines.sorted { ($0.family, $0.displayName) < ($1.family, $1.displayName) }
    }

    /// Whose setups a game's are: a launcher's game shares the launcher's bottle, so its setups
    /// are the launcher's (and change every game in that bottle).
    public func trialOwner(for game: Game) -> Game {
        guard let launcherID = game.launchedBy?.launcherID,
              let launcher = library.load().first(where: { $0.id == launcherID }) else { return game }
        return launcher
    }

    /// The other entries a change to `game`'s setup affects: for a launcher (or one of its
    /// games), the launcher and every game it installed in the bottle, except `game` itself.
    public func gamesSharingSetup(with game: Game) -> [Game] {
        let owner = trialOwner(for: game)
        guard owner.launchedBy == nil, isLauncher(owner) else { return [] }
        return ([owner] + library.load().filter { $0.launchedBy?.launcherID == owner.id }).filter { $0.id != game.id }
    }

    /// Puts a launcher's games in its bottle with its bottle settings again, after its bottle or
    /// recipe changed (a setup used, a rebuild, switching back).
    func alignLauncherGames(of launcher: Game) {
        guard isLauncher(launcher) else { return }
        for game in library.load() where game.launchedBy?.launcherID == launcher.id {
            var updated = game
            updated.bottleID = launcher.bottleID
            updated.recipe = Self.aligned(game.recipe, with: launcher.recipe)
            if updated != game { try? library.upsert(updated) }
        }
    }

    /// The game as its trial plays it: the trial's bottle, Wine and graphics layer.
    public func trialGame(_ game: Game, _ trial: GameTrial) -> Game {
        var copy = game
        copy.bottleID = trial.bottleID
        let wine = BottleWine(trial.wine)
        copy.recipe.stack.runner = RunnerRequirement(family: trial.family, arch: game.recipe.stack.runner.arch,
                                                     source: wine.id, version: wine.version)
        copy.recipe.stack.graphics = trial.graphics
        var overrides = copy.overrides ?? LocalOverrides()
        overrides.graphics = trial.graphics
        copy.overrides = overrides
        copy.trials = nil
        copy.rebuild = nil
        return copy
    }

    /// Makes a trial of `game` with `wine` and `graphics`: the game's own bottle when the Wine
    /// is the one it already uses; otherwise a clone of its bottle opened with the other Wine
    /// (updated with `wineboot -u`), or, with `reinstall`, the recipe installed again into a
    /// fresh bottle (`supplied`, as for a rebuild). Missing components are downloaded first.
    /// A clone the other Wine can't open throws `TrialCloneFailed` and is removed.
    @discardableResult
    public func createTrial(
        for game: Game, wine choice: TrialWine, graphics: GraphicsBackend, reinstall: Bool = false,
        supplied: UserSupplied = UserSupplied(), cancellation: InstallCancellation? = nil,
        progress: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> GameTrial {
        // A launcher's games share its bottle: their setups are the launcher's.
        let game = trialOwner(for: game)
        try paths.requireAvailable(.wine)
        try paths.requireAvailable(.bottles)
        let setup = EnvironmentSetup(engine: self)

        // The Wine build.
        var wine = components.installed().first { $0.manifest.kind == .wine && $0.manifest.composedFrom == nil && $0.id == choice.id }
        if wine == nil {
            guard let tag = choice.sourceTag, let source = componentSources.source(tag: tag), let version = source.listedVersion(choice.version) else {
                throw DistillerError.componentNotFound(choice.displayName)
            }
            wine = try await setup.install(source, version: version, progress: progress).component
        }
        guard let wine else { throw DistillerError.componentNotFound(choice.displayName) }

        // The graphics layer, and whether this Wine can run it.
        if graphics != .wined3d, components.graphicsLayer(graphics) == nil {
            guard graphics != .d3dmetal, let need = graphicsNeed(graphics, sources: componentSources), let (source, version) = need.download else {
                throw DistillerError.componentNotFound("\(graphics.displayName) (import D3DMetal from your Game Porting Toolkit download)")
            }
            try await setup.install(source, version: version, progress: progress)
        }
        if graphics == .d3dmetal || graphics == .dxmt, WineCapabilities.exportsMacDriverFunctions(wine) == false {
            throw DistillerError.setupFailed("\(wine.manifest.displayName) can't run \(graphics.displayName): its macOS driver doesn't export the functions it needs. Choose another graphics layer, or a CrossOver-based Wine such as Sikarugir's.")
        }

        let current = try bottles.bottle(id: game.bottleID)
        let family = wine.manifest.family ?? choice.family
        let trialID = "\(game.id)-trial-\(UUID().uuidString.prefix(6).lowercased())"
        var trial = GameTrial(id: trialID, bottleID: current.id, wine: wine.id, family: family, graphics: graphics, method: .sameBottle)

        if BottleWine(current.wine).id == wine.manifest.id, BottleWine(current.wine).version == wine.manifest.version, !reinstall {
            // Only the graphics layer changes.
        } else if reinstall {
            trial.method = .reinstall
            trial.bottleID = try await reinstallForTrial(game, trial: trial, supplied: supplied, cancellation: cancellation, progress: progress)
        } else {
            trial.method = .clone
            trial.bottleID = try await cloneForTrial(game, from: current, wine: wine, progress: progress)
        }

        var updated = (try? library.game(id: game.id)) ?? game
        updated.trials = (updated.trials ?? []) + [trial]
        try library.upsert(updated)
        return trial
    }

    func cloneForTrial(_ game: Game, from current: Bottle, wine: InstalledComponent,
                       progress: @escaping @Sendable (String) -> Void) async throws -> String {
        progress("Copying \(game.title)'s bottle")
        var bottle = Bottle(id: BottleStore.makeID(for: "\(game.title) trial"), name: "\(game.title) (\(wine.manifest.displayName))",
                            wine: wine.id, createdAt: Date())
        bottle.stayOn = Bottle.StayOn(wine: wine.id)
        let target = bottles.root(of: bottle)
        try APFSClone.cloneItem(at: bottles.root(of: current), to: target)
        do {
            try bottles.save(bottle)
            progress("Opening the copy with \(wine.manifest.displayName)")
            let env = WineEnvironment.build(prefix: bottles.prefix(of: bottle), wine: wine, graphics: nil, resolved: nil)
            try await runner.wineCommand(["wineboot", "-u"], wine: wine, environment: env, logName: "wineboot-trial")
            try await runner.waitForServer(wine: wine, environment: env)
            return bottle.id
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw TrialCloneFailed(wine: wine.manifest.displayName, reason: error.localizedDescription)
        }
    }

    func reinstallForTrial(_ game: Game, trial: GameTrial, supplied: UserSupplied, cancellation: InstallCancellation?,
                           progress: @escaping @Sendable (String) -> Void) async throws -> String {
        let trialGame = trialGame(game, trial)
        let resolved = resolve(trialGame.recipe, overrides: trialGame.overrides)
        let stack = try selectStack(for: resolved)
        progress("Creating a bottle with \(stack.wine.manifest.displayName)")
        var fresh = try await bottles.makeBottle(name: "\(game.title) (\(stack.wine.manifest.displayName))", wine: stack.wine, runner: runner)
        fresh.stayOn = Bottle.StayOn(wine: stack.wine.id)
        try bottles.save(fresh)
        let environment = WineEnvironment.build(prefix: bottles.prefix(of: fresh), wine: stack.wine, graphics: stack.graphics, resolved: resolved)
        do {
            try await installer.install(resolved, in: fresh, wine: stack.wine, graphics: stack.graphics, supplied: supplied,
                                        cancellation: cancellation) { step in progress(step.message) }
            if let missing = Self.missingLaunchProgram(resolved, root: bottles.root(of: fresh)) {
                throw DistillerError.setupFailed("The install finished, but \(missing) isn't in the new bottle.")
            }
            return fresh.id
        } catch {
            try? await runner.killAll(wine: stack.wine, environment: environment)
            try? FileManager.default.removeItem(at: bottles.root(of: fresh))
            throw cancellation?.isCancelled == true ? CancellationError() : error
        }
    }

    /// The game switches to the trial's setup: its bottle, and its recipe's Wine and graphics
    /// layer. A trial in its own bottle keeps the game's old bottle until the player keeps the
    /// new setup (`keepRebuild`) or switches back (`switchBack`, which also restores the recipe).
    @discardableResult
    public func useTrial(_ game: Game, _ trial: GameTrial) throws -> Game {
        let game = trialOwner(for: game)
        var updated = (try? library.game(id: game.id)) ?? game
        guard updated.rebuild == nil else {
            throw DistillerError.setupFailed("\(game.title) is still deciding about an earlier change. Keep it or switch back first.")
        }
        let played = trialGame(updated, trial)
        if trial.bottleID != updated.bottleID {
            updated.rebuild = Game.Rebuild(previousBottleID: updated.bottleID, rebuiltAt: Date(),
                                           previousStack: updated.recipe.stack, previousGraphicsOverride: updated.overrides?.graphics)
            updated.bottleID = trial.bottleID
        }
        updated.recipe.stack = played.recipe.stack
        var overrides = updated.overrides ?? LocalOverrides()
        overrides.graphics = nil
        updated.overrides = overrides.isEmpty ? nil : overrides
        updated.trials = updated.trials?.filter { $0.id != trial.id }
        if updated.trials?.isEmpty == true { updated.trials = nil }
        try library.upsert(updated)
        _ = try? writeRecipeFile(for: updated)
        alignLauncherGames(of: updated)
        return updated
    }

    /// Removes a trial, with its bottle when it has one of its own.
    @discardableResult
    public func discardTrial(_ game: Game, _ trial: GameTrial) throws -> Game {
        let game = trialOwner(for: game)
        var updated = (try? library.game(id: game.id)) ?? game
        if trial.bottleID != updated.bottleID, trial.bottleID != updated.rebuild?.previousBottleID,
           let bottle = try? bottles.bottle(id: trial.bottleID) {
            try bottles.delete(bottle)
        }
        updated.trials = updated.trials?.filter { $0.id != trial.id }
        if updated.trials?.isEmpty == true { updated.trials = nil }
        try library.upsert(updated)
        return updated
    }
}

extension LocalOverrides {
    var isEmpty: Bool { graphics == nil && (env ?? [:]).isEmpty && (dllOverrides ?? [:]).isEmpty && args == nil }
}
