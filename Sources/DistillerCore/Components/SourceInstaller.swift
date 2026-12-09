import Foundation

/// Where libraries from another build go in a Wine build installed from a source: next to its
/// Unix-side Wine libraries, which find them there (`@loader_path`); programs without search
/// paths of their own (its `wineserver`) find them through `DYLD_FALLBACK_LIBRARY_PATH`
/// (`ComponentManifest.libraryPaths`).
public enum SourceLibraries {
    public static let folder = "lib/wine/x86_64-unix"
    /// Where Vulkan driver manifests (MoltenVK's) go in such a build; Distiller points the
    /// Vulkan loader there (`VK_DRIVER_FILES`), as builds patched to do it themselves don't need.
    public static let vulkanDrivers = "share/vulkan/icd.d"
}

/// A downloadable file in a GitHub release.
public struct ReleaseFile: Equatable, Sendable, Identifiable {
    public var release: String
    public var name: String
    public var size: Int64?
    /// GitHub's SHA-256 for the file, when it publishes one (files uploaded since mid-2025).
    public var sha256: String?
    public var url: URL
    /// When the file was last uploaded.
    public var uploaded: Date?

    public var id: String { url.absoluteString }
}

/// What installing a source found.
public struct SourceInstallResult: Equatable, Sendable {
    public var component: InstalledComponent
    /// The version installed, with its address and the checksum it matched.
    public var version: ComponentSource.Version
    /// The installed build whose libraries were added, and how many.
    public var librariesFrom: String?
    public var librariesAdded: Int
    public var containsD3DMetal: Bool
    /// Whether its macOS driver exports the functions D3DMetal and DXMT need (nil: unknown).
    public var exportsMacDriverFunctions: Bool?
}

extension EnvironmentSetup {
    /// The files in a repository's recent releases, most recently uploaded first (some projects
    /// keep every build in one release), skipping drafts and pre-releases and anything not
    /// served over https.
    public func releaseFiles(repository: String) async throws -> [ReleaseFile] {
        guard repository.range(of: "^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", options: .regularExpression) != nil,
              let url = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=20") else {
            throw DistillerError.setupFailed("\(repository) isn't a GitHub repository name (owner/name).")
        }
        let releases = try await getJSON([GitHubRelease].self, from: url)
        let dates = ISO8601DateFormatter()
        let files = releases.filter { !$0.draft && !$0.prerelease }.flatMap { release in
            release.assets.compactMap { asset -> ReleaseFile? in
                guard let download = URL(string: asset.browserDownloadURL), download.scheme == "https" else { return nil }
                let digest = asset.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
                return ReleaseFile(release: release.tagName, name: asset.name, size: asset.size, sha256: digest, url: download,
                                   uploaded: asset.updatedAt.flatMap(dates.date(from:)))
            }
        }
        // Stable: files uploaded at the same time keep GitHub's order.
        return files.enumerated().sorted { a, b in
            let (dateA, dateB) = (a.element.uploaded ?? .distantPast, b.element.uploaded ?? .distantPast)
            return dateA != dateB ? dateA > dateB : a.offset < b.offset
        }.map(\.element)
    }

    /// The newest file in the watched GitHub release matching the source's pattern (by version),
    /// for a source the player describes, which lists no versions yet.
    public func newestFile(for source: ComponentSource) async throws -> ReleaseFile {
        guard let repository = source.watch.githubRelease?.repository else {
            throw DistillerError.setupFailed("\(source.name) isn't watched in a GitHub release, so there are no files to choose from.")
        }
        let files = try await releaseFiles(repository: repository)
        let matching = files.compactMap { file in source.version(of: file.name).map { (file, VersionNumber($0)) } }
        guard let newest = matching.max(by: { $0.1 < $1.1 })?.0 else {
            throw DistillerError.setupFailed("No file in github.com/\(repository)'s releases matches \(source.name)'s pattern.")
        }
        return newest
    }

    /// The version to install when nothing pins one: the newest the source lists without a
    /// problem (at or above `minimum`).
    public static func versionToInstall(of source: ComponentSource, minimum: String? = nil) -> ComponentSource.Version? {
        source.usableVersions.first { minimum == nil || VersionNumber($0.version) >= VersionNumber(minimum!) }
    }

    /// Installs a source the player described from a file in its GitHub release (the newest
    /// matching one unless `file` is given), which must have GitHub's checksum.
    @discardableResult
    public func install(_ source: ComponentSource, file: ReleaseFile? = nil,
                        progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> SourceInstallResult {
        let problems = source.problems
        guard problems.isEmpty else { throw DistillerError.invalidRecipe(problems.joined(separator: " ")) }
        progress("Finding \(source.name) on GitHub")
        let chosen: ReleaseFile
        if let file { chosen = file } else { chosen = try await newestFile(for: source) }
        guard let version = source.version(of: chosen.name) else {
            throw DistillerError.setupFailed("\(chosen.name) doesn't match \(source.name)'s pattern.")
        }
        guard let sha256 = chosen.sha256 else {
            throw DistillerError.setupFailed("GitHub doesn't publish a checksum for \(chosen.name), so Distiller can't check the download is the publisher's file. Choose a file uploaded more recently, or ask the publisher to upload it again.")
        }
        let listed = ComponentSource.Version(version: version, url: chosen.url.absoluteString, sha256: sha256)
        return try await install(source, version: listed, progress: progress)
    }

    /// Downloads one version of a source and installs it, after checking the download against
    /// the version's SHA-256:
    /// - a Wine build: libraries from `librariesFrom`'s installed build (installed first if it's
    ///   a known source) are cloned next to its own Unix libraries, then every library it loads
    ///   must be there, or it's removed again;
    /// - a graphics layer: arranged like Wine's `lib/wine` for `StackComposer`;
    /// - winetricks: its script, from the release's source archive.
    @discardableResult
    public func install(_ source: ComponentSource, version listed: ComponentSource.Version,
                        progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> SourceInstallResult {
        let problems = source.problems
        guard problems.isEmpty else { throw DistillerError.invalidRecipe(problems.joined(separator: " ")) }
        guard let url = listed.downloadURL else {
            throw DistillerError.setupFailed("\(source.name) \(listed.version) has no https address to download.")
        }
        if let prefix = source.allowedURLPrefix, !listed.url.hasPrefix(prefix) {
            throw DistillerError.setupFailed("\(source.name) \(listed.version) must come from \(prefix), not \(listed.url).")
        }
        try engine.paths.requireAvailable(.wine)

        // The build that supplies missing libraries, found (or installed) before downloading.
        var donor: InstalledComponent?
        if source.kind == .wine, let from = source.librariesFrom {
            donor = try await installedBuild(tag: from, progress: progress)
        }

        let staging = engine.paths.components.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let archive = staging.appendingPathComponent(listed.fileName)
        progress("Downloading \(source.name) \(listed.version)")
        try await Downloader.download(url, sha256: listed.sha256, to: archive, session: session)
        progress("Installing \(source.name) \(listed.version)")

        switch source.kind {
        case .graphics:
            let component = try await installGraphicsArchive(archive, source: source, version: listed, staging: staging)
            return SourceInstallResult(component: component, version: listed, librariesFrom: nil, librariesAdded: 0,
                                       containsD3DMetal: MachODependencies.containsD3DMetal(component.directory), exportsMacDriverFunctions: nil)
        case .winetricks:
            let component = try await installWinetricksArchive(archive, source: source, version: listed, staging: staging)
            return SourceInstallResult(component: component, version: listed, librariesFrom: nil, librariesAdded: 0,
                                       containsD3DMetal: false, exportsMacDriverFunctions: nil)
        case .wrapper, .vulkan:
            let component = try await installAppliedArchive(archive, source: source, version: listed, staging: staging)
            return SourceInstallResult(component: component, version: listed, librariesFrom: nil, librariesAdded: 0,
                                       containsD3DMetal: false, exportsMacDriverFunctions: nil)
        case .wine:
            break
        }

        var manifest = ComponentManifest(
            id: source.tag, kind: .wine, version: listed.version, displayName: "\(source.name) \(listed.version)",
            arch: source.provides.arch ?? .x86_64, family: source.family, license: source.license,
            source: listed.url, sha256: listed.sha256
        )
        manifest.librariesFrom = donor?.id
        var component = try await engine.components.installArchive(archive, manifest: manifest)

        do {
            var added = 0
            if let donor {
                progress("Adding libraries from \(donor.manifest.displayName)")
                added = try Self.addLibraries(from: donor.directory, to: component.directory)
                var updated = try engine.components.readManifest(in: component.directory)
                updated.libraryPaths = [SourceLibraries.folder]
                try engine.components.writeManifest(updated, in: component.directory)
                component = InstalledComponent(manifest: updated, directory: component.directory)
            }
            progress("Checking \(source.name) \(listed.version)")
            let fallback = component.manifest.effectiveLibraryPaths.map { component.directory.appendingPathComponent($0) }
            let missing = MachODependencies.missingRPathLibraries(in: component.directory, fallback: fallback)
            guard missing.isEmpty else {
                let names = missing.keys.sorted()
                let list = names.prefix(6).joined(separator: ", ") + (names.count > 6 ? " and \(names.count - 6) more" : "")
                let hint = source.librariesFrom == nil
                    ? " If another Wine build has them, name it under Libraries from."
                    : " \(donor?.manifest.displayName ?? "The other build") doesn't have them either."
                throw DistillerError.setupFailed("\(source.name) \(listed.version) needs libraries it doesn't include: \(list).\(hint)")
            }
            component = InstalledComponent(manifest: try engine.components.readManifest(in: component.directory), directory: component.directory)
            return SourceInstallResult(
                component: component, version: listed, librariesFrom: donor?.id, librariesAdded: added,
                containsD3DMetal: MachODependencies.containsD3DMetal(component.directory),
                exportsMacDriverFunctions: WineCapabilities.exportsMacDriverFunctions(component)
            )
        } catch {
            try? FileManager.default.removeItem(at: component.directory)
            throw error
        }
    }

    /// A graphics layer's "builtin" archive, rearranged like Wine's own `lib/wine` so
    /// `StackComposer` can merge it into a copy of a Wine build.
    func installGraphicsArchive(_ archive: URL, source: ComponentSource, version: ComponentSource.Version,
                                staging: URL) async throws -> InstalledComponent {
        guard let backend = source.provides.backend else {
            throw DistillerError.setupFailed("\(source.name) doesn't say which graphics backend it provides.")
        }
        let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
        try await Self.extract(archive, into: extracted)
        let component = staging.appendingPathComponent("component", isDirectory: true)
        try Self.arrangeWineLib(from: extracted, into: component)
        let known = GraphicsLayerSource.all.first { $0.id == source.tag }
        var manifest = ComponentManifest(
            id: source.tag, kind: .graphics, version: version.version, displayName: "\(source.name) \(version.version)",
            arch: source.provides.arch ?? .x86_64, provides: backend, placement: .wineLib,
            license: known?.license(forVersion: version.version) ?? source.license,
            source: version.url, sha256: version.sha256
        )
        if let alsoInPrefix = known?.alsoInPrefix, !alsoInPrefix.isEmpty { manifest.alsoInPrefix = alsoInPrefix }
        return try engine.components.importDirectory(component, manifest: manifest)
    }

    /// A wrapper or Vulkan driver: its download as it is, after checking every file its `apply`
    /// steps name is there. A Vulkan driver's library must run on x86_64 (Wine runs under
    /// Rosetta), and its manifest is offered as a regular driver (`is_portability_driver` off),
    /// as for the drivers Wine builds ship.
    func installAppliedArchive(_ archive: URL, source: ComponentSource, version: ComponentSource.Version,
                               staging: URL) async throws -> InstalledComponent {
        guard let apply = source.apply else {
            throw DistillerError.setupFailed("\(source.name) doesn't say how it's put to use (apply).")
        }
        let folder = staging.appendingPathComponent("component", isDirectory: true)
        try await Self.extract(archive, into: folder)
        let fileManager = FileManager.default
        func require(_ path: String) throws -> URL {
            let url = folder.appendingPathComponent(path)
            guard ComponentSource.Apply.isInside(path), fileManager.fileExists(atPath: url.path) else {
                throw DistillerError.setupFailed("\(source.name) \(version.version)'s download has no \(path), which its source names.")
            }
            return url
        }
        for set in apply.dlls ?? [] {
            for file in set.files { _ = try require("\(set.from)/\(file)") }
        }
        for config in apply.config ?? [] { _ = try require(config.from) }
        if let icd = apply.icd {
            let manifestURL = try require(icd)
            guard var json = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any],
                  var driver = json["ICD"] as? [String: Any], let library = driver["library_path"] as? String else {
                throw DistillerError.setupFailed("\(icd) in \(source.name) \(version.version) isn't a Vulkan driver manifest.")
            }
            let libraryURL = library.hasPrefix("/") ? URL(fileURLWithPath: library)
                : manifestURL.deletingLastPathComponent().appendingPathComponent(library).standardizedFileURL
            guard libraryURL.path.hasPrefix(folder.standardizedFileURL.path + "/"), fileManager.fileExists(atPath: libraryURL.path) else {
                throw DistillerError.setupFailed("\(source.name) \(version.version)'s driver library \(library) isn't in its download.")
            }
            guard MachOArchitectures.contains(.x86_64, in: libraryURL) else {
                throw DistillerError.setupFailed("\(source.name) \(version.version)'s driver library has no x86_64 code, and Wine runs under Rosetta.")
            }
            if driver["is_portability_driver"] as? Bool == true {
                driver["is_portability_driver"] = false
                json["ICD"] = driver
                try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: manifestURL, options: .atomic)
            }
        }
        var manifest = ComponentManifest(
            id: source.tag, kind: source.kind.componentKind, version: version.version, displayName: "\(source.name) \(version.version)",
            arch: source.provides.arch ?? .universal, license: source.license, source: version.url, sha256: version.sha256
        )
        manifest.apply = apply
        manifest.outputs = source.provides.outputs
        return try engine.components.importDirectory(folder, manifest: manifest)
    }

    /// winetricks from a release's source archive: its `src/winetricks` script.
    func installWinetricksArchive(_ archive: URL, source: ComponentSource, version: ComponentSource.Version,
                                  staging: URL) async throws -> InstalledComponent {
        let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
        try await Self.extract(archive, into: extracted)
        let fileManager = FileManager.default
        let script = Self.winetricksScript(in: extracted)
        guard let script else {
            throw DistillerError.setupFailed("\(source.name) \(version.version)'s download doesn't contain src/winetricks.")
        }
        let folder = staging.appendingPathComponent("component", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let installed = folder.appendingPathComponent("winetricks")
        try fileManager.copyItem(at: script, to: installed)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
        let manifest = ComponentManifest(
            id: source.tag, kind: .winetricks, version: version.version, displayName: "winetricks \(version.version)",
            arch: .universal, executable: "winetricks", license: source.license, source: version.url, sha256: version.sha256
        )
        return try engine.components.importDirectory(folder, manifest: manifest)
    }

    static func winetricksScript(in folder: URL) -> URL? {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in walker where url.lastPathComponent == "winetricks" && url.deletingLastPathComponent().lastPathComponent == "src" {
            return url
        }
        return nil
    }

    static func extract(_ archive: URL, into folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-xf", archive.path, "-C", folder.path])
        guard result.status == 0 else {
            throw DistillerError.processFailed(command: "tar -xf \(archive.lastPathComponent)", status: result.status, logFile: nil)
        }
    }

    /// The installed (active) build with `tag`, installing the newest listed version first if
    /// it's a known source.
    func installedBuild(tag: String, progress: @escaping @Sendable (String) -> Void) async throws -> InstalledComponent {
        let active = engine.components.activeComponents()
        let installed = engine.components.installed().filter { $0.manifest.kind == .wine && $0.manifest.id == tag && $0.manifest.composedFrom == nil }
        if let build = installed.first(where: { active.contains($0) }) ?? installed.max(by: { VersionNumber($0.manifest.version) < VersionNumber($1.manifest.version) }) {
            return build
        }
        guard let source = engine.componentSources.source(tag: tag), let version = Self.versionToInstall(of: source) else {
            throw DistillerError.componentNotFound("\(tag), which has the libraries this build needs (install it first)")
        }
        progress("Installing \(source.name) for its libraries")
        return try await install(source, version: version, progress: progress).component
    }

    /// Clones the shared libraries in `donor`'s `lib/` and its GStreamer framework's `lib/`
    /// that `target` doesn't have into the folder where `target`'s Unix-side Wine libraries are
    /// (they look for libraries next to themselves). Clones cost no space on the same volume.
    static func addLibraries(from donor: URL, to target: URL) throws -> Int {
        let fileManager = FileManager.default
        let unix = target.appendingPathComponent(SourceLibraries.folder, isDirectory: true)
        let destination = fileManager.fileExists(atPath: unix.path) ? unix : target.appendingPathComponent("lib", isDirectory: true)
        let folders = [donor.appendingPathComponent("lib"), donor.appendingPathComponent("lib/GStreamer.framework/Versions/1.0/lib")]
        var present = Set(MachODependencies.fileNames(in: target))
        var added = 0
        for folder in folders {
            let entries = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where entry.lastPathComponent.hasSuffix(".dylib") {
                let name = entry.lastPathComponent
                guard !present.contains(name) else { continue }
                try fileManager.copyItem(at: entry, to: destination.appendingPathComponent(name))
                present.insert(name)
                added += 1
            }
        }
        try addVulkanDrivers(from: donor, to: target, libraries: destination)
        return added
    }

    /// The donor's Vulkan driver manifests (MoltenVK's `MoltenVK_icd.json`), copied into the
    /// target's `share/vulkan/icd.d` with `library_path` pointing at the driver library where
    /// `addLibraries` put it. Without one the Vulkan loader finds no driver (Vulkan, and DXVK
    /// with it, fails: "failed create vulkan instance: -9").
    static func addVulkanDrivers(from donor: URL, to target: URL, libraries: URL) throws {
        let fileManager = FileManager.default
        let source = donor.appendingPathComponent(SourceLibraries.vulkanDrivers, isDirectory: true)
        let destination = target.appendingPathComponent(SourceLibraries.vulkanDrivers, isDirectory: true)
        let manifests = ((try? fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
        for manifest in manifests {
            guard var json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: manifest))) as? [String: Any],
                  var icd = json["ICD"] as? [String: Any], let path = icd["library_path"] as? String else { continue }
            let library = (path as NSString).lastPathComponent
            guard fileManager.fileExists(atPath: libraries.appendingPathComponent(library).path) else { continue }
            icd["library_path"] = relativePath(from: destination, to: libraries.appendingPathComponent(library))
            // MoltenVK registers as a portability driver, which the loader only offers to programs
            // that ask for portability drivers. Gcenx's Wine asks; Wine builds like Sikarugir's
            // don't (their app supplies Vulkan its own way), so the loader would find no driver.
            // Offered as a regular driver, every program gets it; DXVK and Wine know it's MoltenVK.
            if icd["is_portability_driver"] as? Bool == true { icd["is_portability_driver"] = false }
            json["ICD"] = icd
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: destination.appendingPathComponent(manifest.lastPathComponent), options: .atomic)
        }
    }

    /// `to` relative to the folder `from` (both inside the same build).
    static func relativePath(from folder: URL, to file: URL) -> String {
        let base = folder.standardizedFileURL.pathComponents
        let target = file.standardizedFileURL.pathComponents
        var common = 0
        while common < min(base.count, target.count), base[common] == target[common] { common += 1 }
        return (Array(repeating: "..", count: base.count - common) + target[common...]).joined(separator: "/")
    }

    /// Adds what an installed build is missing from the build it takes libraries from
    /// (`libraries_from`): libraries and Vulkan driver manifests, in it and in the builds composed
    /// from it (with a graphics layer). For builds installed before a fix to what's copied.
    /// Returns the builds changed.
    @discardableResult
    public func repairLibraries(tag: String) throws -> [String] {
        let installed = engine.components.installed()
        var changed: [String] = []
        for build in installed where build.manifest.kind == .wine && build.manifest.id == tag && build.manifest.composedFrom == nil {
            guard let from = build.manifest.librariesFrom,
                  let donor = installed.first(where: { $0.id == from }) else { continue }
            let derived = engine.components.composed().filter { $0.manifest.composedFrom?.first == build.id }
            for target in [build] + derived {
                let drivers = target.directory.appendingPathComponent(SourceLibraries.vulkanDrivers)
                func snapshot() -> [String: Data] {
                    var files: [String: Data] = [:]
                    for url in (try? FileManager.default.contentsOfDirectory(at: drivers, includingPropertiesForKeys: nil)) ?? [] {
                        files[url.lastPathComponent] = try? Data(contentsOf: url)
                    }
                    return files
                }
                let before = (MachODependencies.fileNames(in: target.directory).count, snapshot())
                _ = try Self.addLibraries(from: donor.directory, to: target.directory)
                let after = (MachODependencies.fileNames(in: target.directory).count, snapshot())
                if after.0 != before.0 || after.1 != before.1 { changed.append(target.id) }
            }
        }
        return changed
    }
}

extension MachODependencies {
    static func fileNames(in root: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { ($0 as? URL)?.lastPathComponent }
    }
}

extension ReleaseFile {
    /// Release files in the order a player chooses from: files that differ only in their
    /// version (the same `ComponentSource.pattern(forFileName:)`) together, newest version
    /// first; groups by their most recent upload. With `pattern` (the source's), the files it
    /// matches come first. Versions are only compared within a group: different builds number
    /// themselves differently.
    public static func orderedForChoosing(_ files: [ReleaseFile], pattern: String? = nil) -> [ReleaseFile] {
        let regex = pattern.flatMap { try? NSRegularExpression(pattern: $0) }
        func version(_ file: ReleaseFile, _ regex: NSRegularExpression) -> VersionNumber? {
            EnvironmentSetup.version(in: file.name, matching: regex).map(VersionNumber.init)
        }
        var groups: [String: [ReleaseFile]] = [:]
        var order: [String] = []
        for file in files {
            let key = ComponentSource.pattern(forFileName: file.name)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(file)
        }
        let newest = { (key: String) in groups[key]!.compactMap(\.uploaded).max() ?? .distantPast }
        let sortedKeys = order.enumerated().sorted { a, b in
            let (dateA, dateB) = (newest(a.element), newest(b.element))
            return dateA != dateB ? dateA > dateB : a.offset < b.offset
        }.map(\.element)
        var ordered: [ReleaseFile] = []
        for key in sortedKeys {
            guard let groupRegex = try? NSRegularExpression(pattern: key) else { ordered += groups[key]!; continue }
            ordered += groups[key]!.sorted { (version($0, groupRegex) ?? VersionNumber("")) > (version($1, groupRegex) ?? VersionNumber("")) }
        }
        guard let regex else { return ordered }
        let matching = ordered.filter { version($0, regex) != nil }
            .sorted { (version($0, regex) ?? VersionNumber("")) > (version($1, regex) ?? VersionNumber("")) }
        return matching + ordered.filter { version($0, regex) == nil }
    }
}
