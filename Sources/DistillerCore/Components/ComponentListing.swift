import Foundation

extension ComponentSource.Kind {
    /// The kind of component a source installs.
    public var componentKind: ComponentKind {
        switch self {
        case .wine: return .wine
        case .graphics: return .graphics
        case .winetricks: return .winetricks
        case .wrapper: return .wrapper
        case .vulkan: return .vulkan
        }
    }
}

/// One entry in Components: a source (published or the player's) or an imported component,
/// with every version it lists or has installed. Components is a catalogue of what Distiller
/// can run games with, not only what the library needs: the player installs, keeps and removes
/// versions, and says whether each component takes new versions.
public struct ComponentListing: Identifiable, Equatable, Sendable {
    public enum Origin: String, Equatable, Sendable {
        /// Listed in the community repository.
        case community
        /// A source the player added on this Mac.
        case yours
        /// Installed from the player's own files (D3DMetal, an imported Wine build): no source.
        case imported
    }

    /// One version: installed, listed by the source, or both.
    public struct Version: Identifiable, Equatable, Sendable {
        public var version: String
        public var installed: InstalledComponent?
        public var listed: ComponentSource.Version?
        /// New games use it, and games that follow updates move to it.
        public var isActive: Bool
        /// The player keeps it even when no game needs it.
        public var isKept: Bool
        /// Games whose bottles stay on it.
        public var games: [String]
        /// Cleanup would remove it (installed, and nothing needs or keeps it).
        public var isUnused: Bool
        /// The player skipped it: updates pass over it (`ComponentStore.skippedVersions`).
        public var isSkipped: Bool = false

        public var id: String { version }
        public var isInstalled: Bool { installed != nil }
        public var problem: String? { listed?.problem }
        public var published: String? { listed?.published }
    }

    /// The component id (a source's tag, such as wine-staging).
    public var id: String
    public var kind: ComponentKind
    public var name: String
    public var source: ComponentSource?
    public var origin: Origin
    /// Newest first.
    public var versions: [Version]
    /// Update checks skip it (`ComponentStore.pausedUpdates`).
    public var updatesPaused: Bool

    public var installedVersions: [Version] { versions.filter(\.isInstalled) }
    public var isInstalled: Bool { versions.contains(where: \.isInstalled) }
    public var active: Version? { versions.first(where: \.isActive) }

    /// The newest version the source lists without a known problem, when it's newer than every
    /// installed one: what an update would install.
    public var newerVersion: Version? {
        guard let newest = versions.first(where: { $0.listed != nil && $0.problem == nil && !$0.isSkipped }), !newest.isInstalled else { return nil }
        let installedNewest = installedVersions.map { VersionNumber($0.version) }.max()
        guard let installedNewest else { return nil }
        return VersionNumber(newest.version) > installedNewest ? newest : nil
    }

    /// "Gcenx · LGPL-2.1-or-later · family winehq", for the row under the name.
    public var details: String {
        var parts: [String] = []
        if let source {
            parts.append(source.publisher)
            parts.append(source.license)
            switch source.kind {
            case .wine: parts.append("\(source.family) family\(source.recommended == true ? ", recommended" : "")")
            case .graphics: if let backend = source.provides.backend { parts.append(backend.displayName) }
            case .winetricks, .vulkan: break
            case .wrapper:
                let apis = (source.provides.accepts ?? []).map { $0 == "ddraw" ? "DirectDraw" : $0 == "glide" ? "Glide" : $0.uppercased().replacingOccurrences(of: "D3D", with: "Direct3D ") }
                if let outputs = source.provides.outputs {
                    parts.append("\(apis.joined(separator: ", ")) → \(outputs.uppercased().replacingOccurrences(of: "D3D", with: "Direct3D "))")
                }
            }
        } else if let manifest = versions.first?.installed?.manifest {
            parts.append("Imported from your files")
            if let family = manifest.family { parts.append("\(family) family") }
            if let provides = manifest.provides, provides.displayName != name { parts.append(provides.displayName) }
        }
        return parts.joined(separator: " · ")
    }
}

extension DistillerEngine {
    /// Everything Components lists: every known source (published, then the player's), with
    /// their listed and installed versions, then components installed without a source.
    /// Installed ones come first within each kind, then by name.
    public func componentListings() -> [ComponentListing] {
        let installed = components.installed()
        let active = Set(components.activeComponents().map(\.id))
        let kept = components.keptVersions()
        let paused = components.pausedUpdates()
        let unused = Set(unusedComponents().map(\.id))
        let skipped = components.skippedVersions()
        var gamesStaying: [String: [String]] = [:]
        for game in library.load() {
            guard let stayOn = (try? bottles.bottle(id: game.bottleID))?.stayOn else { continue }
            for id in stayOn.all { gamesStaying[id, default: []].append(game.title) }
        }
        let sources = componentSources

        func version(_ number: String, installed component: InstalledComponent?, listed: ComponentSource.Version?, id: String) -> ComponentListing.Version {
            let componentID = "\(id)@\(number)"
            return ComponentListing.Version(
                version: number, installed: component, listed: listed,
                isActive: component.map { active.contains($0.id) } ?? false,
                isKept: kept.contains(componentID), games: gamesStaying[componentID] ?? [],
                isUnused: component.map { unused.contains($0.id) } ?? false,
                isSkipped: skipped.contains(componentID)
            )
        }

        var listings: [ComponentListing] = []
        var covered = Set<String>()
        for source in sources.all {
            covered.insert(source.tag)
            let mine = installed.filter { $0.manifest.id == source.tag }
            var numbers = Set(source.versions.map(\.version))
            numbers.formUnion(mine.map(\.manifest.version))
            let versions = numbers.sorted { VersionNumber($0) > VersionNumber($1) }.map { number in
                version(number, installed: mine.first { $0.manifest.version == number }, listed: source.listedVersion(number), id: source.tag)
            }
            listings.append(ComponentListing(
                id: source.tag, kind: source.kind.componentKind, name: source.name, source: source,
                origin: sources.isPublished(source.tag) ? .community : .yours, versions: versions,
                updatesPaused: paused.contains(source.tag)
            ))
        }
        let others = Dictionary(grouping: installed.filter { !covered.contains($0.manifest.id) }, by: { $0.manifest.id })
        for (id, components) in others {
            let versions = components.sorted { VersionNumber($0.manifest.version) > VersionNumber($1.manifest.version) }
                .map { version($0.manifest.version, installed: $0, listed: nil, id: id) }
            let name = components[0].manifest.displayName
                .replacingOccurrences(of: " \(components[0].manifest.version)", with: "")
            listings.append(ComponentListing(id: id, kind: components[0].manifest.kind, name: name, source: nil,
                                             origin: .imported, versions: versions, updatesPaused: false))
        }
        return listings.sorted { a, b in
            if a.kind != b.kind { return ComponentKind.allCases.firstIndex(of: a.kind)! < ComponentKind.allCases.firstIndex(of: b.kind)! }
            if a.isInstalled != b.isInstalled { return a.isInstalled }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Skips a version the player doesn't want (one that broke their games): updates pass over
    /// it and later versions still install. An installed copy goes to the Trash unless a game
    /// stays on it or a bottle can only be opened by it, in which case it stays and that's said.
    /// Returns why it was kept, if it was.
    @discardableResult
    public func skipVersion(_ id: String, version: String) throws -> String? {
        try components.setSkipped("\(id)@\(version)", true)
        try components.setKept("\(id)@\(version)", false)
        guard let installed = components.installed().first(where: { $0.manifest.id == id && $0.manifest.version == version }) else { return nil }
        let staying = library.load().filter { game in
            (try? bottles.bottle(id: game.bottleID))?.stayOn?.all.contains(installed.id) == true
        }
        if !staying.isEmpty {
            return "\(staying.map(\.title).joined(separator: ", ")) stay\(staying.count == 1 ? "s" : "") on it, so it stays installed. Choose another version for \(staying.count == 1 ? "it" : "them") in Bottle ▸ Versions, then remove it."
        }
        if installed.manifest.kind == .wine {
            let others = components.installed().filter { $0.manifest.kind == .wine && $0.id != installed.id }
            let stranded = bottles.list().filter { bottle in
                let made = BottleWine(bottle.wine)
                let original = components.installed().first { $0.manifest.kind == .wine && $0.manifest.id == made.id }
                return DistillerEngine.wine(installed, canOpen: bottle, madeBy: original)
                    && !others.contains { DistillerEngine.wine($0, canOpen: bottle, madeBy: original) }
            }
            if !stranded.isEmpty {
                return "Some bottles have already been opened with it, and Wine can't take a bottle back to an older build, so it stays installed until those games move to a newer one."
            }
        }
        // Choosing it as active is undone, so the newest remaining version is used.
        if components.chosenActiveVersions()[id] == version {
            var settings = StorageSettings.load(fromSupportFolder: paths.root)
            settings.activeComponents?[id] = nil
            if settings.activeComponents?.isEmpty == true { settings.activeComponents = nil }
            try settings.save(toSupportFolder: paths.root)
        }
        try components.remove(installed)
        return nil
    }

    /// Installs a version a source lists, chosen by the player in Components. A version that
    /// isn't the newest is kept (`keptVersions`), so cleanup doesn't remove what they asked for;
    /// the newest becomes active like an update.
    @discardableResult
    public func installListedVersion(_ source: ComponentSource, _ listed: ComponentSource.Version,
                                     progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> InstalledComponent {
        try components.setSkipped("\(source.tag)@\(listed.version)", false)
        let installed = try await EnvironmentSetup(engine: self).install(source, version: listed, progress: progress).component
        let newest = components.installed().filter { $0.manifest.id == installed.manifest.id }
            .max { VersionNumber($0.manifest.version) < VersionNumber($1.manifest.version) }
        if newest?.id != installed.id { try components.setKept(installed.id, true) }
        return installed
    }
}
