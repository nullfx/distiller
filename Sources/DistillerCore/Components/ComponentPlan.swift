import Foundation

/// One thing a recipe needs before its game can be installed: its Wine build, its graphics layer
/// or winetricks, and what Distiller will do about it.
public struct ComponentNeed: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case wine, graphics, winetricks, wrapper, vulkan
    }

    public enum State: Equatable, Sendable {
        /// Already on this Mac (its display name).
        case installed(String)
        /// A version a source lists, to download and check against its SHA-256.
        case download(ComponentSource, ComponentSource.Version)
        /// A Wine family no source with versions provides: the player describes its source (the
        /// app's Add a Source sheet) or adds one (`distiller sources add`).
        case describe(MissingComponent)
        /// Can't be had automatically, and why (what the player can do).
        case unavailable(String)
    }

    public var kind: Kind
    /// What the recipe asks for, in words ("Wine (sikarugir 10.0_8)", "DXVK", "winetricks").
    public var title: String
    public var state: State

    public var id: String { kind.rawValue }

    /// Something to download, with the source and version.
    public var download: (source: ComponentSource, version: ComponentSource.Version)? {
        if case .download(let source, let version) = state { return (source, version) }
        return nil
    }
}

/// Everything a recipe needs, in the order it's installed (Wine, graphics layer, winetricks).
public struct ComponentPlan: Equatable, Sendable {
    public var needs: [ComponentNeed]

    public var downloads: [ComponentNeed] { needs.filter { $0.download != nil } }
    /// Wine families the player has to describe a source for.
    public var toDescribe: [MissingComponent] {
        needs.compactMap { if case .describe(let missing) = $0.state { return missing } else { return nil } }
    }
    /// Why the recipe can't be installed yet, if anything stops it.
    public var problems: [String] {
        needs.compactMap { if case .unavailable(let reason) = $0.state { return reason } else { return nil } }
    }
    /// Sources to download that are labelled as including Apple's D3DMetal: the player is told
    /// before downloading them.
    public var includesD3DMetal: [ComponentSource] {
        downloads.compactMap { $0.download?.source }.filter { $0.containsD3DMetal == true }
    }
    public var isReady: Bool { downloads.isEmpty && toDescribe.isEmpty && problems.isEmpty }
}

extension DistillerEngine {
    /// What `recipe` needs on this Mac (after its hardware overlays and the player's overrides)
    /// and how each need is met: installed, a listed version to download (the version the recipe
    /// pins, else the newest the source lists without a problem, at or above its minimum), a
    /// source to describe, or unavailable with the reason. Reads only what's installed and the
    /// sources Distiller has; nothing is downloaded.
    public func componentPlan(for recipe: Recipe, overrides: LocalOverrides? = nil) -> ComponentPlan {
        plan(resolve(recipe, overrides: overrides), wine: nil)
    }

    /// What a game in the library needs to play: as for its recipe, but its Wine must also be one
    /// its bottle can use (`chooseWine(for:bottle:)`): the build it stays on, or the family the
    /// bottle was made with at that version or newer. A game whose Wine was removed gets the
    /// download that puts it back in order.
    public func componentPlan(for game: Game) -> ComponentPlan {
        let resolved = resolve(game.recipe, overrides: game.overrides)
        guard let bottle = try? bottles.bottle(id: game.bottleID) else { return plan(resolved, wine: nil) }
        if let wine = try? chooseWine(for: resolved, bottle: bottle) {
            return plan(resolved, wine: ComponentNeed(kind: .wine, title: "Wine", state: .installed(wine.manifest.displayName)))
        }
        var runner = resolved.runner
        if let kept = bottle.stayOn?.wine {
            let wine = BottleWine(kept)
            runner.source = wine.id
            runner.version = wine.version
        } else {
            let made = BottleWine(bottle.wine)
            let sources = componentSources
            let family = sources.source(tag: made.id)?.family
                ?? components.installed().first { $0.manifest.id == made.id }?.manifest.family
            if let family, runner.family == "any" || runner.family == family {
                runner.family = family
                if runner.source == nil, sources.source(tag: made.id) != nil { runner.source = made.id }
                if runner.version == nil, VersionNumber(made.version) > VersionNumber(runner.minVersion ?? "0") {
                    runner.minVersion = made.version
                }
            }
        }
        return plan(resolved, wine: wineNeed(runner, sources: componentSources))
    }

    func plan(_ resolved: ResolvedRecipe, wine: ComponentNeed?) -> ComponentPlan {
        let sources = componentSources
        var needs = [wine ?? wineNeed(resolved.runner, sources: sources)]
        if let graphics = graphicsNeed(resolved.graphics, version: resolved.graphicsVersion, sources: sources) { needs.append(graphics) }
        if let tag = resolved.wrapper { needs.append(extraNeed(.wrapper, tag: tag, version: resolved.wrapperVersion, sources: sources)) }
        if let tag = resolved.vulkanDriver { needs.append(extraNeed(.vulkan, tag: tag, version: resolved.vulkanDriverVersion, sources: sources)) }
        if !resolved.winetricks.isEmpty {
            if let installed = components.winetricks() {
                needs.append(ComponentNeed(kind: .winetricks, title: "winetricks", state: .installed(installed.manifest.displayName)))
            } else if let source = sources.winetricks, let version = EnvironmentSetup.versionToInstall(of: source) {
                needs.append(ComponentNeed(kind: .winetricks, title: "winetricks", state: .download(source, version)))
            } else {
                needs.append(ComponentNeed(kind: .winetricks, title: "winetricks",
                                           state: .unavailable("The recipe installs Windows components with winetricks, and Distiller has no version of it to download. Refresh the published sources (distiller sources refresh).")))
            }
        }
        return ComponentPlan(needs: needs)
    }

    func wineNeed(_ runner: RunnerRequirement, sources: ComponentSources) -> ComponentNeed {
        var title = runner.family == "any" ? "Wine" : "Wine (\(runner.source ?? runner.family)"
        if runner.family != "any" { title += (runner.version.map { " \($0)" } ?? runner.minVersion.map { " \($0) or newer" } ?? "") + ")" }
        if let installed = usableWineCandidates(for: runner).first {
            return ComponentNeed(kind: .wine, title: title, state: .installed(installed.manifest.displayName))
        }
        let family = runner.family == "any" ? "winehq" : runner.family
        let source: ComponentSource?
        if let tag = runner.source {
            guard let pinned = sources.source(tag: tag) else {
                return ComponentNeed(kind: .wine, title: title, state: .unavailable("The recipe asks for the Wine source \(tag), which Distiller doesn't know. Refresh the published sources (distiller sources refresh), or add it."))
            }
            guard pinned.kind == .wine, pinned.family == family else {
                return ComponentNeed(kind: .wine, title: title, state: .unavailable("The recipe asks for \(tag) as its \(family) Wine, but \(tag) is \(pinned.kind == .wine ? "a \(pinned.family) build" : "not a Wine build")."))
            }
            source = pinned
        } else {
            source = sources.wineSource(family: family)
        }
        guard let source, !source.versions.isEmpty else {
            return ComponentNeed(kind: .wine, title: title, state: .describe(
                MissingComponent(kind: .wine, tag: family, minVersion: runner.minVersion, source: source)))
        }
        if let pinned = runner.version {
            guard let version = source.listedVersion(pinned) else {
                return ComponentNeed(kind: .wine, title: title, state: .unavailable("The recipe asks for \(source.name) \(pinned), which its source doesn't list (it lists \(source.versions.map(\.version).joined(separator: ", ")))."))
            }
            return ComponentNeed(kind: .wine, title: title, state: .download(source, version))
        }
        guard let version = EnvironmentSetup.versionToInstall(of: source, minimum: runner.minVersion) else {
            return ComponentNeed(kind: .wine, title: title, state: .unavailable("\(source.name) lists no version \(runner.minVersion.map { "\($0) or newer " } ?? "")without a known problem."))
        }
        return ComponentNeed(kind: .wine, title: title, state: .download(source, version))
    }

    /// Installed Wine builds that meet `runner`, leaving out versions their source lists with a
    /// problem (unless the recipe pins that version): for new bottles, which then get a version
    /// that works. Existing bottles keep the build that made them.
    public func usableWineCandidates(for runner: RunnerRequirement) -> [InstalledComponent] {
        let sources = componentSources
        return components.wineCandidates(for: runner).filter { build in
            guard runner.version != build.manifest.version,
                  let listed = sources.source(tag: build.manifest.id)?.listedVersion(build.manifest.version) else { return true }
            return listed.problem == nil
        }
    }

    /// A Direct3D wrapper or Vulkan driver the recipe names: installed (the pinned version, or
    /// any), else the pinned or newest usable version its source lists.
    func extraNeed(_ kind: ComponentKind, tag: String, version pinned: String?, sources: ComponentSources) -> ComponentNeed {
        let needKind: ComponentNeed.Kind = kind == .wrapper ? .wrapper : .vulkan
        let source = sources.source(tag: tag)
        let title = [source?.name ?? tag, pinned].compactMap { $0 }.joined(separator: " ")
        if let installed = try? installedExtra(kind, tag: tag, version: pinned) {
            return ComponentNeed(kind: needKind, title: title, state: .installed(installed.manifest.displayName))
        }
        guard let source, source.kind.componentKind == kind else {
            return ComponentNeed(kind: needKind, title: title, state: .unavailable("The recipe uses \(tag), which no \(kind == .wrapper ? "Direct3D wrapper" : "Vulkan driver") source provides. Refresh the published sources (distiller sources refresh)."))
        }
        let version = pinned.map { source.listedVersion($0) } ?? EnvironmentSetup.versionToInstall(of: source)
        guard let version else {
            return ComponentNeed(kind: needKind, title: title, state: .unavailable("\(source.name) doesn't list \(pinned.map { "version \($0)" } ?? "a version to download"). Refresh the published sources (distiller sources refresh)."))
        }
        return ComponentNeed(kind: needKind, title: title, state: .download(source, version))
    }

    func graphicsNeed(_ backend: GraphicsBackend, version pinned: String? = nil, sources: ComponentSources) -> ComponentNeed? {
        guard backend != .wined3d else { return nil }
        let title = [backend.displayName, pinned].compactMap { $0 }.joined(separator: " ")
        if let installed = components.graphicsLayer(backend, version: pinned) {
            return ComponentNeed(kind: .graphics, title: title, state: .installed(installed.manifest.displayName))
        }
        if backend == .d3dmetal {
            return ComponentNeed(kind: .graphics, title: title, state: .unavailable("The recipe uses D3DMetal, which Distiller can't download: import it from your own Game Porting Toolkit download from Apple (Components ▸ Import D3DMetal, or distiller components import-gptk <file>)."))
        }
        if let pinned {
            guard let source = sources.graphicsSource(backend), let version = source.listedVersion(pinned) else {
                return ComponentNeed(kind: .graphics, title: title, state: .unavailable("The recipe pins \(title), which the published sources don't list. Refresh them (distiller sources refresh), or use a recipe without the pin."))
            }
            return ComponentNeed(kind: .graphics, title: title, state: .download(source, version))
        }
        guard let source = sources.graphicsSource(backend), let version = EnvironmentSetup.versionToInstall(of: source) else {
            return ComponentNeed(kind: .graphics, title: title, state: .unavailable("Distiller has no version of \(title) to download. Refresh the published sources (distiller sources refresh)."))
        }
        return ComponentNeed(kind: .graphics, title: title, state: .download(source, version))
    }
}

extension EnvironmentSetup {
    /// Downloads and installs everything in `plan` that's to download, in order (a Wine build's
    /// `libraries_from` build first, if it isn't installed). Stops at the first failure.
    @discardableResult
    public func installDownloads(of plan: ComponentPlan,
                                 progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> [SourceInstallResult] {
        var results: [SourceInstallResult] = []
        for need in plan.downloads {
            guard let (source, version) = need.download else { continue }
            results.append(try await install(source, version: version, progress: progress))
        }
        return results
    }
}

/// Something games in the library need that isn't on this Mac, and which games.
public struct LibraryNeed: Identifiable, Equatable, Sendable {
    public var need: ComponentNeed
    public var games: [Game]

    public var id: String {
        if let (source, version) = need.download { return "\(source.tag)@\(version.version)" }
        return "\(need.kind.rawValue):\(need.title)"
    }

    /// "Guild Wars and Guild Wars 2", "Guild Wars, Steam and 2 more".
    public var gameNames: String {
        let titles = games.map(\.title)
        switch titles.count {
        case 0: return ""
        case 1: return titles[0]
        case 2, 3: return titles.dropLast().joined(separator: ", ") + " and " + titles.last!
        default: return titles.prefix(2).joined(separator: ", ") + " and \(titles.count - 2) more"
        }
    }
}

extension DistillerEngine {
    /// What the library's games need that isn't installed: each download once (with every game
    /// that needs it), then what can't be downloaded (with the reason). Games a launcher started
    /// share its bottle, so they're counted with it.
    public func libraryNeeds() -> [LibraryNeed] {
        var needs: [LibraryNeed] = []
        for game in library.load() where game.launchedBy == nil {
            for need in componentPlan(for: game).needs {
                if case .installed = need.state { continue }
                let entry = LibraryNeed(need: need, games: [game])
                if let index = needs.firstIndex(where: { $0.id == entry.id }) {
                    needs[index].games.append(game)
                } else {
                    needs.append(entry)
                }
            }
        }
        return needs.sorted { ($0.need.download == nil ? 1 : 0) < ($1.need.download == nil ? 1 : 0) }
    }
}

extension EnvironmentSetup {
    /// Downloads and installs everything the library's games need that a source lists.
    @discardableResult
    public func installLibraryNeeds(_ needs: [LibraryNeed],
                                    progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> [SourceInstallResult] {
        try await installDownloads(of: ComponentPlan(needs: needs.map(\.need)), progress: progress)
    }
}
