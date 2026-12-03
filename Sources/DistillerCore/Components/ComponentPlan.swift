import Foundation

/// One thing a recipe needs before its game can be installed: its Wine build, its graphics layer
/// or winetricks, and what Distiller will do about it.
public struct ComponentNeed: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case wine, graphics, winetricks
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
        let resolved = resolve(recipe, overrides: overrides)
        let sources = componentSources
        var needs = [wineNeed(resolved.runner, sources: sources)]
        if let graphics = graphicsNeed(resolved.graphics, sources: sources) { needs.append(graphics) }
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

    func graphicsNeed(_ backend: GraphicsBackend, sources: ComponentSources) -> ComponentNeed? {
        guard backend != .wined3d else { return nil }
        let title = backend.displayName
        if let installed = components.graphicsLayer(backend) {
            return ComponentNeed(kind: .graphics, title: title, state: .installed(installed.manifest.displayName))
        }
        if backend == .d3dmetal {
            return ComponentNeed(kind: .graphics, title: title, state: .unavailable("The recipe uses D3DMetal, which Distiller can't download: import it from your own Game Porting Toolkit download from Apple (Components ▸ Import D3DMetal, or distiller components import-gptk <file>)."))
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
