import Foundation

/// How Distiller keeps Wine builds, graphics layers and winetricks up to date
/// (`settings.json` `component_updates`). Checking by hand works in every mode.
public enum ComponentUpdateMode: String, Codable, CaseIterable, Sendable {
    /// Check once a day and show what's new; install only when the player says so.
    case ask
    /// Check once a day and install updates by themselves.
    case auto
    /// Never check by itself; keep components as they are.
    case off

    public var displayName: String {
        switch self {
        case .ask: return "Check, and ask before installing"
        case .auto: return "Install updates automatically"
        case .off: return "Don't check; keep components as they are"
        }
    }
}

/// A newer version of an installed component, listed by its source.
public struct ComponentUpdate: Identifiable, Hashable, Sendable {
    /// The component id (its source's tag), such as "wine-staging".
    public var id: String
    public var kind: ComponentKind
    public var displayName: String
    /// The newest installed version.
    public var installedVersion: String
    public var availableVersion: String
    public var source: ComponentSource
    public var version: ComponentSource.Version
    /// The older version the player chose to keep active, if any. Automatic updates skip a
    /// held component; installing it by hand makes the new version active.
    public var heldVersion: String?

    /// The download size: sources don't list it.
    public var size: Int64? { nil }

    public static func == (lhs: ComponentUpdate, rhs: ComponentUpdate) -> Bool {
        lhs.id == rhs.id && lhs.availableVersion == rhs.availableVersion && lhs.heldVersion == rhs.heldVersion
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(availableVersion)
    }
}

/// The result of a check: updates found, and sources that couldn't be checked (by component
/// name, with the reason). A source that fails doesn't stop the others.
public struct ComponentUpdateCheck: Sendable {
    public var updates: [ComponentUpdate]
    public var failures: [String: String]
    public var checkedAt: Date
}

extension EnvironmentSetup {
    /// The newest installed version of each component id that came from a known source.
    /// Imported components (D3DMetal, Wine builds chosen from a folder) have no source to check.
    func installedNewest(id: String) -> InstalledComponent? {
        engine.components.installed()
            .filter { $0.manifest.id == id && ComponentCleanup.isRedownloadable($0) }
            .max { VersionNumber($0.manifest.version) < VersionNumber($1.manifest.version) }
    }

    /// Whether `available` is newer than `installed`.
    static func isNewer(_ available: String, than installed: String) -> Bool {
        VersionNumber(available) > VersionNumber(installed)
    }

    /// Downloads the published sources (`ComponentCatalogue.publishedURL`, a static file next
    /// to the recipe catalogue: no GitHub API, no account) and keeps them for `publishedSources`.
    @discardableResult
    public func refreshCatalogue(from url: URL = ComponentCatalogue.publishedURL) async throws -> ComponentCatalogue {
        var request = URLRequest(url: url)
        request.setValue("Distiller", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DistillerError.setupFailed("The published sources answered \(http.statusCode). Try again in a few minutes.")
        }
        return try engine.saveCatalogue(data)
    }

    /// Looks for newer versions of every installed component that came from a source (except
    /// those whose updates the player paused, `ComponentStore.pausedUpdates`, and versions they
    /// skipped, `skippedVersions`): first
    /// downloads the published sources again (if that fails, the ones from last time are used
    /// and the failure is reported), then compares the newest listed version without a problem
    /// with the newest installed. Records when it looked (`settings.json` `last_component_check`).
    public func checkForUpdates(catalogueURL: URL = ComponentCatalogue.publishedURL) async -> ComponentUpdateCheck {
        var updates: [ComponentUpdate] = []
        var failures: [String: String] = [:]
        do {
            try await refreshCatalogue(from: catalogueURL)
        } catch {
            failures["Published sources"] = error.localizedDescription
        }
        let chosen = engine.components.chosenActiveVersions()
        let paused = engine.components.pausedUpdates()
        let skipped = engine.components.skippedVersions()
        for source in engine.componentSources.all where !paused.contains(source.tag) {
            var wanted = source
            wanted.versions.removeAll { skipped.contains("\(source.tag)@\($0.version)") }
            guard let installed = installedNewest(id: source.tag), let newest = Self.versionToInstall(of: wanted),
                  Self.isNewer(newest.version, than: installed.manifest.version) else { continue }
            updates.append(ComponentUpdate(
                id: source.tag, kind: source.kind.componentKind, displayName: source.name, installedVersion: installed.manifest.version,
                availableVersion: newest.version, source: source, version: newest, heldVersion: chosen[installed.manifest.id]
            ))
        }

        let now = Date()
        var settings = StorageSettings.load(fromSupportFolder: engine.paths.root)
        settings.lastComponentCheck = now
        try? settings.save(toSupportFolder: engine.paths.root)
        return ComponentUpdateCheck(updates: updates, failures: failures, checkedAt: now)
    }

    /// The updates automatic mode installs: everything not held.
    public static func automatic(_ updates: [ComponentUpdate]) -> [ComponentUpdate] {
        updates.filter { $0.heldVersion == nil }
    }

    /// Whether a daily check is due in the current mode.
    public func isUpdateCheckDue(now: Date = Date()) -> Bool {
        let settings = StorageSettings.load(fromSupportFolder: engine.paths.root)
        guard settings.effectiveComponentUpdates != .off else { return false }
        return now.timeIntervalSince(settings.lastComponentCheck ?? .distantPast) > 24 * 60 * 60
    }

    /// Installs an update next to the version it replaces and makes it active. The old
    /// version stays until `DistillerEngine.removeUnusedComponents` finds nothing needs it.
    @discardableResult
    public func install(_ update: ComponentUpdate) async throws -> InstalledComponent {
        let installed = try await install(update.source, version: update.version).component
        try engine.components.makeActive(installed)
        return installed
    }
}
