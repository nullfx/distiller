import Foundation
import Yams

/// Where a Wine build, graphics layer or winetricks comes from, and the exact versions Distiller
/// may download: one reviewed file per source (`components/<kind>/<tag>.yaml` in the community
/// repository, published as `components.json`), the same way recipes are shared. Recipes name Wine
/// builds by family (`stack.runner.family`, such as winehq, crossover or sikarugir), optionally
/// pinning a source and version; a family has one recommended source.
///
/// `versions` lists each downloadable version with its address and SHA-256, so Distiller never
/// asks GitHub or Homebrew for anything: the community repository's Update components workflow
/// finds new versions where `watch` says and proposes them as pull requests. A source the player
/// describes on this Mac (Add a Source) has no versions yet; Distiller lists the watched GitHub
/// release's files for them to choose one, with GitHub's checksum.
///
/// A source is native code that runs on players' Macs, so its rules are stricter than a
/// recipe's: downloaded from its publisher only, verified by its checksum, complete (anything it
/// needs comes from its download or from another source, `librariesFrom`), its licence declared,
/// and, when it ships D3DMetal, labelled (`containsD3DMetal`) so players see it before downloading.
public struct ComponentSource: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case wine, graphics, winetricks, wrapper, vulkan
    }

    public struct GitHubRelease: Codable, Equatable, Sendable {
        /// "owner/name".
        public var repository: String
        /// Matches the file to download; its first capture group is the version, unless
        /// `release` is given.
        public var asset: String
        /// Matches the release's tag, for files whose names don't carry the version (or carry
        /// it differently): only matching releases count, and its first group is the version.
        public var release: String?

        public init(repository: String, asset: String, release: String? = nil) {
            self.repository = repository
            self.asset = asset
            self.release = release
        }
    }

    public struct GitHubTag: Codable, Equatable, Sendable {
        public var repository: String
        /// Matches the tag; its first capture group is the version.
        public var tag: String

        public init(repository: String, tag: String) {
            self.repository = repository
            self.tag = tag
        }
    }

    public struct Homebrew: Codable, Equatable, Sendable {
        public var cask: String?
        public var formula: String?

        public init(cask: String? = nil, formula: String? = nil) {
            self.cask = cask
            self.formula = formula
        }
    }

    /// Where new versions appear (exactly one).
    public struct Watch: Codable, Equatable, Sendable {
        public var githubRelease: GitHubRelease?
        public var githubTag: GitHubTag?
        public var homebrew: Homebrew?

        enum CodingKeys: String, CodingKey {
            case githubRelease = "github_release"
            case githubTag = "github_tag"
            case homebrew
        }

        public init(githubRelease: GitHubRelease? = nil, githubTag: GitHubTag? = nil, homebrew: Homebrew? = nil) {
            self.githubRelease = githubRelease
            self.githubTag = githubTag
            self.homebrew = homebrew
        }

        var count: Int { [githubRelease != nil, githubTag != nil, homebrew != nil].filter { $0 }.count }
    }

    /// A version Distiller may download.
    public struct Version: Codable, Equatable, Sendable {
        public var version: String
        public var url: String
        public var sha256: String
        /// "YYYY-MM-DD".
        public var published: String?
        /// Why this version shouldn't be used; never chosen automatically (a recipe may pin it).
        public var problem: String?

        public init(version: String, url: String, sha256: String, published: String? = nil, problem: String? = nil) {
            self.version = version
            self.url = url
            self.sha256 = sha256
            self.published = published
            self.problem = problem
        }

        public var downloadURL: URL? { URL(string: url).flatMap { $0.scheme == "https" ? $0 : nil } }
        /// The file name to download it as.
        public var fileName: String { downloadURL?.lastPathComponent ?? "download" }
    }

    public struct Provides: Codable, Equatable, Sendable {
        /// For Wine builds: the family recipes name (`stack.runner.family`), and what bottles
        /// made with it can move to.
        public var family: String?
        public var arch: CPUArch?
        /// For graphics layers.
        public var backend: GraphicsBackend?
        /// Wrappers: the graphics APIs games use that it takes over (ddraw, d3d8, d3d9, glide).
        public var accepts: [String]?
        /// Wrappers: what it draws with (d3d11, d3d12), which the graphics layer must provide.
        public var outputs: String?

        public init(family: String? = nil, arch: CPUArch? = nil, backend: GraphicsBackend? = nil,
                    accepts: [String]? = nil, outputs: String? = nil) {
            self.family = family
            self.arch = arch
            self.backend = backend
            self.accepts = accepts
            self.outputs = outputs
        }
    }

    /// Wrappers and Vulkan drivers: how Distiller puts the download to use, as a fixed set of
    /// data-only steps (so new ones need no code). Paths are inside the download.
    public struct Apply: Codable, Equatable, Hashable, Sendable {
        /// Windows DLLs copied into the game's bottle and set to native for its launches.
        public struct DLLs: Codable, Equatable, Hashable, Sendable {
            public enum Folder: String, Codable, Sendable {
                /// 64-bit DLLs.
                case system32
                /// 32-bit DLLs.
                case syswow64
            }
            public var from: String
            public var to: Folder
            public var files: [String]

            public init(from: String, to: Folder, files: [String]) {
                self.from = from
                self.to = to
                self.files = files
            }
        }

        /// An INI-style file copied into the Windows user's AppData\Roaming (`to`), with
        /// `section.key` values set.
        public struct Config: Codable, Equatable, Hashable, Sendable {
            public var from: String
            public var to: String
            public var set: [String: String]?

            public init(from: String, to: String, set: [String: String]? = nil) {
                self.from = from
                self.to = to
                self.set = set
            }
        }

        public var dlls: [DLLs]?
        public var config: [Config]?
        /// Vulkan drivers: the driver's manifest (JSON) the Vulkan loader is pointed at.
        public var icd: String?

        public init(dlls: [DLLs]? = nil, config: [Config]? = nil, icd: String? = nil) {
            self.dlls = dlls
            self.config = config
            self.icd = icd
        }

        /// The DLL overrides that make a game's launches use the copied DLLs: each file's name
        /// without `.dll`, lowercased, native.
        public var dllOverrides: [String: String] {
            var overrides: [String: String] = [:]
            for set in dlls ?? [] {
                for file in set.files {
                    overrides[String(file.lowercased().dropLast(4))] = "n"
                }
            }
            return overrides
        }

        static let pathPattern = "^[A-Za-z0-9 _.+-]+(/[A-Za-z0-9 _.+-]+)*$"
        static let dllPattern = "^[A-Za-z0-9_-]{1,60}\\.dll$"

        /// A relative path with no `.` or `..` parts.
        static func isInside(_ path: String) -> Bool {
            path.range(of: pathPattern, options: .regularExpression) != nil
                && !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
        }

        /// What's wrong with these steps, in plain words.
        var problems: [String] {
            var problems: [String] = []
            for set in dlls ?? [] {
                if !Self.isInside(set.from) { problems.append("\(set.from) must be a folder inside the download.") }
                if set.files.isEmpty { problems.append("Name the DLLs to copy from \(set.from).") }
                for file in set.files where file.range(of: Self.dllPattern, options: .regularExpression) == nil {
                    problems.append("\(file) isn't a DLL name.")
                }
            }
            for file in config ?? [] {
                if !Self.isInside(file.from) { problems.append("\(file.from) must be a file inside the download.") }
                if !Self.isInside(file.to) || file.to.split(separator: "/").count > 4 {
                    problems.append("\(file.to) must be a path inside AppData\\Roaming.")
                }
                for (key, value) in file.set ?? [:] {
                    if key.range(of: "^[A-Za-z0-9_]{1,40}\\.[A-Za-z0-9_]{1,60}$", options: .regularExpression) == nil {
                        problems.append("\(key) must be section.key.")
                    }
                    if value.contains(where: { $0 == "\n" || $0 == "\r" || $0 == ";" }) || value.count > 100 {
                        problems.append("The value for \(key) must be one line, without ;.")
                    }
                }
            }
            if let icd, !Self.isInside(icd) { problems.append("\(icd) must be a file inside the download.") }
            return problems
        }
    }

    public static let currentSchema = 2

    public var schema = ComponentSource.currentSchema
    public var tag: String
    public var kind: Kind
    public var name: String
    public var summary: String?
    public var publisher: String
    public var homepage: String
    /// SPDX expression, such as "LGPL-2.1-or-later".
    public var license: String
    /// The family's source when a recipe doesn't name one (Wine only).
    public var recommended: Bool?
    public var watch: Watch
    public var provides: Provides
    /// Another source whose installed build supplies the libraries this one needs but doesn't
    /// ship (cloned next to its own when it's installed).
    public var librariesFrom: String?
    /// The download includes Apple's D3DMetal. Complying with Apple's terms is the
    /// publisher's responsibility; Distiller says so and asks before downloading it.
    public var containsD3DMetal: Bool?
    /// Wrappers and Vulkan drivers: how they're put to use.
    public var apply: Apply?
    /// Oldest first.
    public var versions: [Version]

    public var id: String { tag }

    enum CodingKeys: String, CodingKey {
        case schema, tag, kind, name, summary, publisher, homepage, license, recommended, watch, get, provides, versions, apply
        case librariesFrom = "libraries_from"
        case containsD3DMetal = "contains_d3dmetal"
    }

    public init(tag: String, kind: Kind, name: String, summary: String? = nil, publisher: String, homepage: String,
                license: String, recommended: Bool? = nil, watch: Watch, provides: Provides, librariesFrom: String? = nil,
                containsD3DMetal: Bool? = nil, apply: Apply? = nil, versions: [Version] = []) {
        self.tag = tag
        self.kind = kind
        self.name = name
        self.summary = summary
        self.publisher = publisher
        self.homepage = homepage
        self.license = license
        self.recommended = recommended
        self.watch = watch
        self.provides = provides
        self.librariesFrom = librariesFrom
        self.containsD3DMetal = containsD3DMetal
        self.apply = apply
        self.versions = versions
    }

    /// Reads schema 2, and schema 1 files players saved with earlier versions (`get` for `watch`,
    /// no versions).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        tag = try container.decode(String.self, forKey: .tag)
        kind = try container.decode(Kind.self, forKey: .kind)
        name = try container.decode(String.self, forKey: .name)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        publisher = try container.decode(String.self, forKey: .publisher)
        homepage = try container.decode(String.self, forKey: .homepage)
        license = try container.decode(String.self, forKey: .license)
        recommended = try container.decodeIfPresent(Bool.self, forKey: .recommended)
        if let watch = try container.decodeIfPresent(Watch.self, forKey: .watch) {
            self.watch = watch
        } else {
            self.watch = try container.decode(Watch.self, forKey: .get)
        }
        provides = try container.decodeIfPresent(Provides.self, forKey: .provides) ?? Provides()
        librariesFrom = try container.decodeIfPresent(String.self, forKey: .librariesFrom)
        containsD3DMetal = try container.decodeIfPresent(Bool.self, forKey: .containsD3DMetal)
        apply = try container.decodeIfPresent(Apply.self, forKey: .apply)
        versions = try container.decodeIfPresent([Version].self, forKey: .versions) ?? []
        if schema == 1 { schema = Self.currentSchema }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schema, forKey: .schema)
        try container.encode(tag, forKey: .tag)
        try container.encode(kind, forKey: .kind)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(summary, forKey: .summary)
        try container.encode(publisher, forKey: .publisher)
        try container.encode(homepage, forKey: .homepage)
        try container.encode(license, forKey: .license)
        try container.encodeIfPresent(recommended, forKey: .recommended)
        try container.encode(watch, forKey: .watch)
        try container.encode(provides, forKey: .provides)
        try container.encodeIfPresent(librariesFrom, forKey: .librariesFrom)
        try container.encodeIfPresent(containsD3DMetal, forKey: .containsD3DMetal)
        try container.encodeIfPresent(apply, forKey: .apply)
        try container.encode(versions, forKey: .versions)
    }

    /// The family recipes name for a Wine source (its own tag unless it says otherwise).
    public var family: String { provides.family ?? tag }

    /// Where the community repository keeps this source.
    public var repositoryPath: String { "components/\(kind.rawValue)/\(tag).yaml" }

    /// The GitHub repository it's watched in, if any.
    public var repository: String? { watch.githubRelease?.repository ?? watch.githubTag?.repository }

    /// The versions Distiller may choose by itself (no problem), newest first.
    public var usableVersions: [Version] {
        versions.filter { $0.problem == nil }.sorted { VersionNumber($0.version) > VersionNumber($1.version) }
    }

    public func listedVersion(_ version: String) -> Version? {
        versions.first { $0.version == version }
    }

    /// Where the listed versions must be downloaded from: the watched repository's releases or
    /// tag archives (Homebrew's addresses only need to be https).
    public var allowedURLPrefix: String? {
        if let release = watch.githubRelease { return "https://github.com/\(release.repository)/releases/download/" }
        if let tag = watch.githubTag { return "https://github.com/\(tag.repository)/archive/refs/tags/" }
        return nil
    }

    // MARK: Checking

    public static let tagPattern = "^[a-z0-9][a-z0-9-]{1,39}$"

    /// What's wrong with the source, in plain words (empty when it's fine).
    public var problems: [String] {
        var problems: [String] = []
        if tag.range(of: Self.tagPattern, options: .regularExpression) == nil {
            problems.append("The tag must be 2–40 lowercase letters, digits and hyphens, such as wine-staging.")
        }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("Give the source a name.") }
        if publisher.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("Say who publishes it.") }
        if URL(string: homepage)?.scheme != "https" { problems.append("The homepage must be an https address.") }
        if license.range(of: "^[A-Za-z0-9.+-]+( (AND|OR|WITH) [A-Za-z0-9.+-]+)*$", options: .regularExpression) == nil {
            problems.append("Give the licence as an SPDX identifier, such as LGPL-2.1-or-later.")
        }
        if schema != Self.currentSchema { problems.append("This version of Distiller reads source schema \(Self.currentSchema).") }
        if watch.count != 1 { problems.append("Say where new versions appear: a GitHub release, a GitHub tag or a Homebrew package.") }
        let repositoryPattern = "^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"
        if let repository, repository.range(of: repositoryPattern, options: .regularExpression) == nil {
            problems.append("The repository must be owner/name, as on GitHub.")
        }
        if let pattern = watch.githubRelease?.release ?? watch.githubRelease?.asset ?? watch.githubTag?.tag {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                if regex.numberOfCaptureGroups < 1 {
                    problems.append("The \(watch.githubRelease?.release != nil ? "release" : "file") pattern needs a group, in parentheses, around the version.")
                }
            } else {
                problems.append("The \(watch.githubRelease?.release != nil ? "release" : "file") pattern isn't a valid regular expression.")
            }
        }
        if let asset = watch.githubRelease?.asset, watch.githubRelease?.release != nil, (try? NSRegularExpression(pattern: asset)) == nil {
            problems.append("The file pattern isn't a valid regular expression.")
        }
        if let homebrew = watch.homebrew {
            let names = [homebrew.cask, homebrew.formula].compactMap { $0 }
            if names.count != 1 || names[0].range(of: "^[a-z0-9][a-z0-9@._+-]{0,79}$", options: .regularExpression) == nil {
                problems.append("Name one Homebrew cask or formula.")
            }
        }
        var seen = Set<String>()
        for entry in versions {
            if entry.version.range(of: "^[0-9][0-9A-Za-z._-]{0,39}$", options: .regularExpression) == nil {
                problems.append("\(entry.version) isn't a version.")
            }
            if !seen.insert(entry.version).inserted { problems.append("Version \(entry.version) is listed twice.") }
            if entry.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) == nil {
                problems.append("Version \(entry.version) needs its SHA-256.")
            }
            if entry.downloadURL == nil || (allowedURLPrefix.map { !entry.url.hasPrefix($0) } ?? false) {
                problems.append("Version \(entry.version) must be downloaded from \(allowedURLPrefix ?? "an https address").")
            }
        }
        switch kind {
        case .wine:
            if let family = provides.family, family.range(of: Self.tagPattern, options: .regularExpression) == nil {
                problems.append("The family must look like a tag (lowercase letters, digits and hyphens).")
            }
            if provides.backend != nil { problems.append("A Wine build doesn't provide a graphics backend.") }
        case .graphics:
            if provides.backend == nil { problems.append("Say which graphics backend the layer provides.") }
        case .winetricks:
            if provides.family != nil || provides.backend != nil { problems.append("winetricks provides no family or backend.") }
        case .wrapper:
            let apis: Set<String> = ["ddraw", "d3d8", "d3d9", "glide"]
            if (provides.accepts ?? []).isEmpty || !(provides.accepts ?? []).allSatisfy(apis.contains) {
                problems.append("Say which graphics APIs the wrapper takes over: ddraw, d3d8, d3d9 or glide.")
            }
            if !["d3d11", "d3d12"].contains(provides.outputs ?? "") { problems.append("Say what the wrapper draws with: d3d11 or d3d12.") }
            if (apply?.dlls ?? []).isEmpty { problems.append("Say which DLLs the wrapper puts in the bottle (apply.dlls).") }
            if apply?.icd != nil { problems.append("A wrapper has no Vulkan driver file.") }
        case .vulkan:
            if apply?.icd == nil { problems.append("Say where the Vulkan driver's manifest is in the download (apply.icd).") }
            if apply?.dlls != nil || apply?.config != nil { problems.append("A Vulkan driver only names its manifest.") }
        }
        if kind != .wrapper, provides.accepts != nil || provides.outputs != nil { problems.append("Only wrappers take over graphics APIs.") }
        if [.wrapper, .vulkan].contains(kind) {
            if provides.family != nil || provides.backend != nil { problems.append("A \(kind == .wrapper ? "wrapper" : "Vulkan driver") provides no family or backend.") }
            if librariesFrom != nil { problems.append("Only Wine builds take libraries from another source.") }
        } else if apply != nil {
            problems.append("Only wrappers and Vulkan drivers have apply steps.")
        }
        problems += apply?.problems ?? []
        if recommended == true, kind != .wine { problems.append("Only Wine sources are recommended for a family.") }
        if let from = librariesFrom {
            if from == tag { problems.append("A source can't take libraries from itself.") }
            if from.range(of: Self.tagPattern, options: .regularExpression) == nil {
                problems.append("Libraries must come from another source's tag.")
            }
        }
        return problems
    }

    // MARK: YAML

    /// Reads a source without checking it (`problems` says what's wrong).
    public static func decodeUnchecked(yaml: String) throws -> ComponentSource {
        try YAMLDecoder().decode(ComponentSource.self, from: yaml)
    }

    public static func decode(yaml: String) throws -> ComponentSource {
        let source = try YAMLDecoder().decode(ComponentSource.self, from: yaml)
        let problems = source.problems
        guard problems.isEmpty else { throw DistillerError.invalidRecipe(problems.joined(separator: " ")) }
        return source
    }

    public func encoded() throws -> String {
        try YAMLEncoder().encode(self)
    }

    /// "^WS12WineSikarugir([0-9][0-9._]*)\.tar\.xz$" from "WS12WineSikarugir10.0_8.tar.xz": the
    /// version is the longest run of digits with separators (else the last run of digits)
    /// before the extension.
    public static func pattern(forFileName fileName: String) -> String {
        let extensions = [".tar.xz", ".tar.gz", ".tar.bz2", ".tgz", ".zip"]
        let suffix = extensions.first { fileName.lowercased().hasSuffix($0) } ?? ""
        let stem = String(fileName.dropLast(suffix.count))
        guard let regex = try? NSRegularExpression(pattern: "[0-9]+(?:[._][0-9]+)*") else { return "" }
        let matches = regex.matches(in: stem, range: NSRange(stem.startIndex..., in: stem))
        let separated = matches.filter { match in
            Range(match.range, in: stem).map { stem[$0].contains(".") || stem[$0].contains("_") } ?? false
        }
        guard let version = separated.max(by: { $0.range.length < $1.range.length }) ?? matches.last,
              let range = Range(version.range, in: stem) else {
            return "^" + NSRegularExpression.escapedPattern(for: fileName) + "$"
        }
        return "^" + NSRegularExpression.escapedPattern(for: String(stem[..<range.lowerBound]))
            + "([0-9][0-9._]*)"
            + NSRegularExpression.escapedPattern(for: String(stem[range.upperBound...]) + String(fileName.suffix(suffix.count))) + "$"
    }

    /// Which version a release file is, by `watch.githubRelease.asset`; nil if it doesn't match.
    /// For a source that takes versions from release tags, use `version(of:release:)`.
    public func version(of assetName: String) -> String? {
        guard let asset = watch.githubRelease?.asset, let regex = try? NSRegularExpression(pattern: asset) else { return nil }
        return EnvironmentSetup.version(in: assetName, matching: regex)
    }

    /// Which version a file in release `release` is: by the release's tag when the source has a
    /// release pattern (the file must still match `asset`), else by the file's name.
    public func version(of assetName: String, release: String) -> String? {
        guard let watched = watch.githubRelease else { return nil }
        guard let tagPattern = watched.release else { return version(of: assetName) }
        guard let asset = try? NSRegularExpression(pattern: watched.asset),
              asset.firstMatch(in: assetName, range: NSRange(assetName.startIndex..., in: assetName)) != nil,
              let tag = try? NSRegularExpression(pattern: tagPattern) else { return nil }
        return EnvironmentSetup.version(in: release, matching: tag)
    }
}

/// The community repository's published sources (`components.json`, made by its
/// `build_index.py` from `components/`): built into Distiller when it was built
/// (`BuiltInComponents.swift`), and downloaded again with the catalogue
/// (`DistillerPaths.recipeCache`/components.json), which replaces the built-in copy.
public struct ComponentCatalogue: Codable, Equatable, Sendable {
    public var schema: Int
    public var repository: String?
    public var components: [ComponentSource]

    public init(schema: Int = 2, repository: String? = nil, components: [ComponentSource]) {
        self.schema = schema
        self.repository = repository
        self.components = components
    }

    /// Where the community repository publishes it.
    public static let publishedURL = URL(string: "https://nullfx.github.io/distiller-recipes/components.json")!
    public static let cacheFileName = "components.json"

    /// Decodes a catalogue, keeping only sources that are valid for this version of Distiller.
    public static func decode(_ data: Data) throws -> ComponentCatalogue {
        var catalogue = try JSONDecoder().decode(ComponentCatalogue.self, from: data)
        guard catalogue.schema == ComponentSource.currentSchema else {
            throw DistillerError.setupFailed("The published sources use format \(catalogue.schema); this version of Distiller reads format \(ComponentSource.currentSchema). Update Distiller.")
        }
        catalogue.components = catalogue.components.filter(\.problems.isEmpty)
        return catalogue
    }

    public static let builtIn: ComponentCatalogue = {
        // A broken built-in copy is a build mistake that the tests catch.
        (try? decode(Data(builtInJSON.utf8))) ?? ComponentCatalogue(components: [])
    }()
}

/// The sources Distiller knows: the published ones (the downloaded catalogue, else the copy
/// built in), and the ones the player described on this Mac (`DistillerPaths.sources`), which
/// can't replace a published tag.
public struct ComponentSources: Sendable {
    public static var builtIn: [ComponentSource] { ComponentCatalogue.builtIn.components }

    public let published: [ComponentSource]
    public let local: [ComponentSource]

    public init(published: [ComponentSource] = ComponentSources.builtIn, local: [ComponentSource] = []) {
        self.published = published
        self.local = local
    }

    public var all: [ComponentSource] {
        published + local.filter { source in !published.contains { $0.tag == source.tag } }
    }

    public func source(tag: String) -> ComponentSource? {
        all.first { $0.tag == tag }
    }

    public func isPublished(_ tag: String) -> Bool {
        published.contains { $0.tag == tag }
    }

    /// Every Wine source of a family.
    public func wineSources(family: String) -> [ComponentSource] {
        all.filter { $0.kind == .wine && $0.family == family }
    }

    /// The Wine source recipes reach with `family`: its recommended source, else its only (or
    /// first) one.
    public func wineSource(family: String) -> ComponentSource? {
        let sources = wineSources(family: family)
        return sources.first { $0.recommended == true } ?? sources.first
    }

    /// The source of the graphics layer that provides `backend`.
    public func graphicsSource(_ backend: GraphicsBackend) -> ComponentSource? {
        all.first { $0.kind == .graphics && $0.provides.backend == backend }
    }

    public var winetricks: ComponentSource? {
        all.first { $0.kind == .winetricks }
    }
}

/// A Wine build a recipe names that isn't installed, and whether a known source can install it.
public struct MissingComponent: Equatable, Sendable, Identifiable {
    public var kind: ComponentSource.Kind
    /// The family (for Wine) the recipe names.
    public var tag: String
    public var minVersion: String?
    /// A source the player added on this Mac, which can install it; nil when Distiller knows no
    /// source (the player can describe one).
    public var source: ComponentSource?

    public var id: String { "\(kind.rawValue)/\(tag)" }
}

extension DistillerEngine {
    var catalogueCacheFile: URL { paths.recipeCache.appendingPathComponent(ComponentCatalogue.cacheFileName) }

    /// The published sources: the downloaded catalogue if there is a readable one, else the copy
    /// built into Distiller.
    public var publishedSources: [ComponentSource] {
        if let data = try? Data(contentsOf: catalogueCacheFile), let catalogue = try? ComponentCatalogue.decode(data),
           !catalogue.components.isEmpty {
            return catalogue.components
        }
        return ComponentSources.builtIn
    }

    /// Keeps a downloaded catalogue (after checking it reads) for `publishedSources`.
    public func saveCatalogue(_ data: Data) throws -> ComponentCatalogue {
        let catalogue = try ComponentCatalogue.decode(data)
        try FileManager.default.createDirectory(at: paths.recipeCache, withIntermediateDirectories: true)
        try data.write(to: catalogueCacheFile, options: .atomic)
        return catalogue
    }

    public var componentSources: ComponentSources {
        let folder = paths.sources
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let local = files.filter { $0.pathExtension == "yaml" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { try? ComponentSource.decode(yaml: String(contentsOf: $0, encoding: .utf8)) }
        return ComponentSources(published: publishedSources, local: local)
    }

    /// Saves a source the player described, so Distiller can install it and later versions of it.
    @discardableResult
    public func saveSource(_ source: ComponentSource) throws -> URL {
        let problems = source.problems
        guard problems.isEmpty else { throw DistillerError.invalidRecipe(problems.joined(separator: " ")) }
        guard !componentSources.isPublished(source.tag) else {
            throw DistillerError.invalidRecipe("\(source.tag) is a published source; changes to it go through the community repository.")
        }
        try FileManager.default.createDirectory(at: paths.sources, withIntermediateDirectories: true)
        let url = paths.sources.appendingPathComponent("\(source.tag).yaml")
        try source.encoded().write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// The Wine family `recipe` names when nothing installed matches it and no source with
    /// versions to download provides it: the player describes (or chooses a file of) its source.
    public func missingComponents(for recipe: Recipe) -> [MissingComponent] {
        let runner = recipe.stack.runner
        guard runner.family != "any", components.wineCandidates(for: runner).isEmpty else { return [] }
        let sources = componentSources
        let source = runner.source.flatMap { sources.source(tag: $0) } ?? sources.wineSource(family: runner.family)
        if let source, !source.versions.isEmpty { return [] }
        return [MissingComponent(kind: .wine, tag: runner.family, minVersion: runner.minVersion, source: source)]
    }
}
