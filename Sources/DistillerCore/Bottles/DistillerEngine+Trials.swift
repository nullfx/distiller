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
    /// Which build of the graphics layer: a version its source lists, `BundledGraphics.build`
    /// for the one included with the Wine build, or nil for the game's usual one.
    public var graphicsBuild: String?
    /// The Direct3D wrapper, "tag@version" (installed for the trial), or nil for none.
    public var wrapper: String?
    /// The Vulkan driver, "tag@version", or nil for the Wine build's own.
    public var vulkanDriver: String?
    public var method: Method
    public var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, wine, family, graphics, method, wrapper
        case bottleID = "bottle_id"
        case graphicsBuild = "graphics_build"
        case vulkanDriver = "vulkan_driver"
        case createdAt = "created_at"
    }

    public init(id: String, bottleID: String, wine: String, family: String, graphics: GraphicsBackend, graphicsBuild: String? = nil,
                wrapper: String? = nil, vulkanDriver: String? = nil, method: Method, createdAt: Date = Date()) {
        self.id = id
        self.bottleID = bottleID
        self.wine = wine
        self.family = family
        self.graphics = graphics
        self.graphicsBuild = graphicsBuild
        self.wrapper = wrapper
        self.vulkanDriver = vulkanDriver
        self.method = method
        self.createdAt = createdAt
    }

    /// "wine-staging 11.23 + DXMT 0.74" style, from the build's id.
    public var label: String {
        let layer: String
        // DXVK's name says "+ MoltenVK"; with another Vulkan driver chosen, that's named instead.
        let base = vulkanDriver != nil && graphics == .dxvk ? "DXVK" : graphics.displayName
        switch graphicsBuild {
        case nil: layer = base
        case BundledGraphics.build?: layer = "\(base) (included with the Wine)"
        case let version?: layer = "\(base) \(version)"
        }
        let extras = [wrapper, vulkanDriver].compactMap { $0.map(GameTrial.extraName) }
        return ([wine.replacingOccurrences(of: "@", with: " "), layer] + extras).joined(separator: " + ")
    }

    /// "moltenvk@1.4.2" as "MoltenVK 1.4.2", for the known ones; others as written.
    public static func extraName(_ id: String) -> String {
        let parts = splitExtra(id)
        let names = ["dgvoodoo2": "dgVoodoo2", "moltenvk": "MoltenVK"]
        return [names[parts.tag] ?? parts.tag, parts.version].compactMap { $0 }.joined(separator: " ")
    }

    /// "tag@version" or "tag" as its parts.
    public static func splitExtra(_ id: String) -> (tag: String, version: String?) {
        let parts = id.split(separator: "@", maxSplits: 1).map(String.init)
        return (parts.first ?? id, parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil)
    }
}

/// A build of a graphics layer a trial can use: the game's usual one, an installed or listed
/// version, or the one included with the Wine build.
public struct TrialGraphicsBuild: Identifiable, Equatable, Hashable, Sendable {
    /// `GameTrial.graphicsBuild`: nil, a version, or `BundledGraphics.build`.
    public var build: String?
    public var displayName: String
    public var isInstalled: Bool
    /// The source lists a problem with this version.
    public var problem: String?

    public var id: String { build ?? "" }
}

/// Whether a trial's Wine build ships its own build of a graphics layer.
public enum TrialIncludedLayer: Equatable, Sendable {
    /// It does: offered as "Included with <wine>".
    case included(wine: String)
    /// It doesn't: only separate builds can be used.
    case none(wine: String)
    /// It isn't installed yet, so its files can't be checked.
    case unknown(wine: String)
}

/// A Direct3D wrapper or Vulkan driver a trial can use: a component's newest version
/// (`id` is its tag), or one version ("tag@version"), installed or to download.
public struct TrialExtra: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var displayName: String
    public var isInstalled: Bool
    public var problem: String?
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

    /// The builds of `backend` a trial with `wine` can use: the usual one (the active version),
    /// every installed version, each version its source lists, and the one included with `wine`
    /// when it's installed and has one. Empty for WineD3D, which is part of Wine.
    public func trialGraphicsBuilds(_ backend: GraphicsBackend, wine: TrialWine?) -> [TrialGraphicsBuild] {
        guard backend != .wined3d else { return [] }
        let active = components.graphicsLayer(backend)
        var builds = [TrialGraphicsBuild(build: nil, displayName: "Latest version (\(active?.manifest.displayName ?? "to download"))",
                                         isInstalled: active != nil)]
        var versions: [String: TrialGraphicsBuild] = [:]
        for layer in components.installed() where layer.manifest.kind == .graphics && layer.manifest.provides == backend {
            versions[layer.manifest.version] = TrialGraphicsBuild(build: layer.manifest.version, displayName: "Stay on \(layer.manifest.displayName)", isInstalled: true)
        }
        if let source = componentSources.graphicsSource(backend) {
            for listed in source.versions where versions[listed.version] == nil {
                versions[listed.version] = TrialGraphicsBuild(build: listed.version, displayName: "Stay on \(source.name) \(listed.version) (to download)",
                                                              isInstalled: false, problem: listed.problem)
            }
        }
        builds += versions.values.sorted { VersionNumber($0.build ?? "") > VersionNumber($1.build ?? "") }
        if let wine, wine.isInstalled,
           let installed = components.installed().first(where: { $0.manifest.kind == .wine && $0.manifest.composedFrom == nil && $0.id == wine.id }),
           BundledGraphics.layer(backend, in: installed) != nil {
            builds.append(TrialGraphicsBuild(build: BundledGraphics.build, displayName: "Included with \(installed.manifest.displayName)", isInstalled: true))
        }
        return builds
    }

    /// Whether `wine` ships its own build of `backend` (offered as `BundledGraphics.build`), so the
    /// trial sheet can say so either way; nil for WineD3D or no Wine chosen.
    public func trialIncludedLayer(_ backend: GraphicsBackend, wine: TrialWine?) -> TrialIncludedLayer? {
        guard backend != .wined3d, let wine else { return nil }
        guard wine.isInstalled,
              let installed = components.installed().first(where: { $0.manifest.kind == .wine && $0.manifest.composedFrom == nil && $0.id == wine.id })
        else { return .unknown(wine: wine.displayName) }
        return BundledGraphics.layer(backend, in: installed) != nil
            ? .included(wine: installed.manifest.displayName) : .none(wine: installed.manifest.displayName)
    }

    /// The wrappers (or Vulkan drivers) a trial can use: each one's newest version, then every
    /// version installed or listed, newest first. Skipped versions aren't offered.
    public func trialExtras(_ kind: ComponentKind) -> [TrialExtra] {
        var extras: [TrialExtra] = []
        for listing in componentListings() where listing.kind == kind {
            let usable = listing.versions.filter { !$0.isSkipped }
            guard !usable.isEmpty else { continue }
            let newest = usable.first { $0.problem == nil && ($0.isInstalled || $0.listed != nil) }
            if let newest {
                extras.append(TrialExtra(id: listing.id, displayName: "\(listing.name) (newest: \(newest.version)\(newest.isInstalled ? "" : ", to download"))",
                                         isInstalled: newest.isInstalled))
            }
            for version in usable {
                extras.append(TrialExtra(id: "\(listing.id)@\(version.version)",
                                         displayName: "\(listing.name) \(version.version)\(version.isInstalled ? "" : ", to download")",
                                         isInstalled: version.isInstalled, problem: version.problem))
            }
        }
        return extras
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
        // A trial says exactly which wrapper and Vulkan driver it plays with (none is none).
        let wrapper = trial.wrapper.map(GameTrial.splitExtra)
        let vulkan = trial.vulkanDriver.map(GameTrial.splitExtra)
        copy.recipe.stack.wrapper = wrapper?.tag
        copy.recipe.stack.wrapperVersion = wrapper?.version
        copy.recipe.stack.vulkanDriver = vulkan?.tag
        copy.recipe.stack.vulkanDriverVersion = vulkan?.version
        copy.recipe.schema = max(copy.recipe.schema, copy.recipe.requiredSchema)
        var overrides = copy.overrides ?? LocalOverrides()
        overrides.graphics = trial.graphics
        overrides.graphicsBuild = trial.graphicsBuild
        copy.overrides = overrides
        copy.trials = nil
        copy.rebuild = nil
        return copy
    }

    /// Makes a trial of `game` with `wine` and `graphics` (a particular build of it with
    /// `graphicsBuild`: a version, or the one included with the Wine): the game's own bottle when the Wine
    /// is the one it already uses; otherwise a clone of its bottle opened with the other Wine
    /// (updated with `wineboot -u`), or, with `reinstall`, the recipe installed again into a
    /// fresh bottle (`supplied`, as for a rebuild). Missing components are downloaded first.
    /// A clone the other Wine can't open throws `TrialCloneFailed` and is removed.
    @discardableResult
    public func createTrial(
        for game: Game, wine choice: TrialWine, graphics: GraphicsBackend, graphicsBuild: String? = nil,
        wrapper: String? = nil, vulkanDriver: String? = nil, reinstall: Bool = false,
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
        let graphicsBuild = graphics == .wined3d ? nil : graphicsBuild
        if graphicsBuild == BundledGraphics.build {
            guard BundledGraphics.layer(graphics, in: wine) != nil else {
                throw DistillerError.setupFailed("\(wine.manifest.displayName) doesn't include \(graphics.displayName). Choose another build of it.")
            }
        } else if let version = graphicsBuild {
            if components.graphicsLayer(graphics, version: version) == nil {
                guard let source = componentSources.graphicsSource(graphics), let listed = source.listedVersion(version) else {
                    throw DistillerError.componentNotFound("\(graphics.displayName) \(version)")
                }
                try await setup.install(source, version: listed, progress: progress)
            }
        } else if graphics != .wined3d, components.graphicsLayer(graphics) == nil {
            guard graphics != .d3dmetal, let need = graphicsNeed(graphics, sources: componentSources), let (source, version) = need.download else {
                throw DistillerError.componentNotFound("\(graphics.displayName) (import D3DMetal from your Game Porting Toolkit download)")
            }
            try await setup.install(source, version: version, progress: progress)
        }
        if graphics == .d3dmetal || graphics == .dxmt, WineCapabilities.exportsMacDriverFunctions(wine) == false {
            throw DistillerError.setupFailed("\(wine.manifest.displayName) can't run \(graphics.displayName): its macOS driver doesn't export the functions it needs. Choose another graphics layer, or a CrossOver-based Wine such as Sikarugir's.")
        }

        // The wrapper and Vulkan driver, installed now if they aren't ("tag" takes the newest).
        var extras: [String?] = []
        for (kind, choice) in [(ComponentKind.wrapper, wrapper), (.vulkan, vulkanDriver)] {
            guard let choice else { extras.append(nil); continue }
            guard game.launchedBy == nil, !isLauncher(game) else {
                throw DistillerError.setupFailed("\(game.title) starts its games itself, so it can't pass a Direct3D wrapper or Vulkan driver on to them yet.")
            }
            let (tag, pinned) = GameTrial.splitExtra(choice)
            var installed = try? installedExtra(kind, tag: tag, version: pinned)
            if installed == nil {
                let need = extraNeed(kind, tag: tag, version: pinned, sources: componentSources)
                guard let (source, version) = need.download else {
                    if case .unavailable(let reason) = need.state { throw DistillerError.setupFailed(reason) }
                    throw DistillerError.componentNotFound(need.title)
                }
                installed = try await setup.install(source, version: version, progress: progress).component
            }
            guard let installed else { throw DistillerError.componentNotFound(choice) }
            if kind == .wrapper, let outputs = installed.manifest.outputs, !graphics.provides(outputs) {
                throw DistillerError.setupFailed("\(installed.manifest.displayName) draws with \(outputs.uppercased().replacingOccurrences(of: "D3D", with: "Direct3D ")), which \(graphics.displayName) doesn't provide. Choose D3DMetal, or another wrapper.")
            }
            extras.append(installed.id)
        }

        let current = try bottles.bottle(id: game.bottleID)
        let family = wine.manifest.family ?? choice.family
        let trialID = "\(game.id)-trial-\(UUID().uuidString.prefix(6).lowercased())"
        var trial = GameTrial(id: trialID, bottleID: current.id, wine: wine.id, family: family, graphics: graphics,
                              graphicsBuild: graphicsBuild, wrapper: extras[0], vulkanDriver: extras[1], method: .sameBottle)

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
            var rebuild = Game.Rebuild(previousBottleID: updated.bottleID, rebuiltAt: Date(),
                                       previousStack: updated.recipe.stack, previousGraphicsOverride: updated.overrides?.graphics)
            rebuild.previousGraphicsBuild = updated.overrides?.graphicsBuild
            updated.rebuild = rebuild
            updated.bottleID = trial.bottleID
        }
        updated.recipe.stack = played.recipe.stack
        updated.recipe.schema = max(updated.recipe.schema, updated.recipe.requiredSchema)
        var overrides = updated.overrides ?? LocalOverrides()
        overrides.graphics = nil
        // The trial's build stays the game's choice on this Mac, like its Versions.
        overrides.graphicsBuild = trial.graphicsBuild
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
    var isEmpty: Bool { graphics == nil && (env ?? [:]).isEmpty && (dllOverrides ?? [:]).isEmpty && args == nil && graphicsBuild == nil }
}
