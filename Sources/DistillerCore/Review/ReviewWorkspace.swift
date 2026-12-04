import Foundation

/// A place to test a pull request to the community repository before approving it: a Distiller
/// library of its own (its own `library.json`, sources, Wine builds, bottles and logs), whose
/// Wine builds and bottles sit beside the player's own (`Review/` in each storage location, so
/// builds can be cloned in for free), with the pull request's sources laid over the published
/// ones. Nothing in it touches the player's games; removing it removes everything the review
/// installed. One workspace per pull request, at the commit being tested.
public struct ReviewWorkspace: Sendable {
    public let pullRequest: Int
    /// The pull request's head commit the workspace tests.
    public let commit: String
    /// The workspace's own engine: install, check and launch there.
    public let engine: DistillerEngine

    public static let folderName = "Review"

    /// The workspace for `pullRequest` at `commit` (created if needed), beside `main`'s storage.
    public init(main: DistillerEngine, pullRequest: Int, commit: String) throws {
        guard commit.range(of: "^[0-9a-f]{7,40}$", options: .regularExpression) != nil else {
            throw DistillerError.invalidRecipe("\(commit) isn't a commit.")
        }
        self.pullRequest = pullRequest
        self.commit = commit
        let name = Self.name(pullRequest: pullRequest, commit: commit)
        let root = main.paths.root.appendingPathComponent(Self.folderName, isDirectory: true).appendingPathComponent(name, isDirectory: true)
        var storage = StorageSettings()
        storage.wineLocation = main.paths.location(of: .wine).appendingPathComponent(Self.folderName).appendingPathComponent(name).path
        storage.bottlesLocation = main.paths.location(of: .bottles).appendingPathComponent(Self.folderName).appendingPathComponent(name).path
        storage.locationsConfirmed = true
        storage.commandAsCtrl = main.paths.storage.commandAsCtrl
        storage.optionAsAlt = main.paths.storage.optionAsAlt
        storage.componentUpdates = .off
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try storage.save(toSupportFolder: root)
        engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: storage), hardware: main.hardware)
    }

    static func name(pullRequest: Int, commit: String) -> String {
        "pr-\(pullRequest)-\(commit.prefix(12))"
    }

    /// The sources the workspace uses: the published ones, with the pull request's added or
    /// replacing them by tag. Returns what's used.
    @discardableResult
    public func useSources(_ changed: [ComponentSource], published: [ComponentSource]) throws -> [ComponentSource] {
        var sources = published.filter { source in !changed.contains { $0.tag == source.tag } }
        sources += changed
        _ = try engine.saveCatalogue(JSONEncoder().encode(ComponentCatalogue(components: sources)))
        return engine.publishedSources
    }

    /// Clones into the workspace the player's installed Wine builds that sources it may install
    /// take libraries from, so testing doesn't download them again. Clones cost no space on
    /// the same volume (and are plain copies across volumes).
    public func cloneLibraryBuilds(from main: DistillerEngine) throws {
        let needed = Set(engine.componentSources.all.compactMap(\.librariesFrom))
        let present = Set(engine.components.installed().map(\.id))
        for build in main.components.installed() where build.manifest.kind == .wine && build.manifest.composedFrom == nil
            && needed.contains(build.manifest.id) && !present.contains(build.id) {
            let target = engine.components.directory(for: build.manifest)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try APFSClone.cloneItem(at: build.directory, to: target)
        }
    }

    /// The workspaces left on this Mac (pull request and commit), for "Done Reviewing".
    public static func existing(main: DistillerEngine) -> [(pullRequest: Int, commit: String)] {
        let folder = main.paths.root.appendingPathComponent(folderName, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap { name in
            let parts = name.split(separator: "-")
            guard parts.count == 3, parts[0] == "pr", let number = Int(parts[1]) else { return nil }
            return (number, String(parts[2]))
        }
    }

    /// Removes the workspace for `pullRequest` (every commit tested), with its builds and
    /// bottles. Stops nothing: call it when nothing in it runs.
    public static func remove(pullRequest: Int, main: DistillerEngine) throws {
        let prefix = "pr-\(pullRequest)-"
        for folder in [main.paths.root, main.paths.location(of: .wine), main.paths.location(of: .bottles)] {
            let review = folder.appendingPathComponent(folderName, isDirectory: true)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: review.path)) ?? [] where name.hasPrefix(prefix) {
                try FileManager.default.removeItem(at: review.appendingPathComponent(name))
            }
            if (try? FileManager.default.contentsOfDirectory(atPath: review.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: review)
            }
        }
    }
}

/// What checking one version of a source found, for the reviewer and their review comment.
public struct ComponentCheckResult: Codable, Equatable, Sendable {
    public var source: String
    public var version: String
    public var passed: Bool
    /// What was checked, in order, each with whether it passed.
    public var steps: [Step]

    public struct Step: Codable, Equatable, Sendable {
        public var description: String
        public var passed: Bool
    }

    /// A Markdown list for a review comment.
    public var summary: String {
        (["**\(source) \(version)**: \(passed ? "passed" : "failed")"] + steps.map { "- \($0.passed ? "✓" : "✗") \($0.description)" })
            .joined(separator: "\n")
    }
}

extension ReviewWorkspace {
    var resultsFile: URL { engine.paths.root.appendingPathComponent("checks.json") }

    /// The checks run in this workspace so far (the latest for each source and version).
    public var results: [ComponentCheckResult] {
        guard let data = try? Data(contentsOf: resultsFile) else { return [] }
        return (try? JSONDecoder().decode([ComponentCheckResult].self, from: data)) ?? []
    }

    public func record(_ result: ComponentCheckResult) throws {
        var all = results.filter { $0.source != result.source || $0.version != result.version }
        all.append(result)
        try JSONEncoder().encode(all).write(to: resultsFile, options: .atomic)
    }

    /// The games installed in the workspace (recipes being tested).
    public var installedGames: [Game] { engine.library.load() }

    /// Checks one version of a source in the workspace: downloads it and matches its SHA-256,
    /// installs it (a Wine build with its `libraries_from` build's libraries, then every library
    /// it loads must be found), and for a Wine build, creates a bottle with it (Wine's setup,
    /// wineboot, must run). Failures are results, not errors.
    public func check(_ source: ComponentSource, version: ComponentSource.Version,
                      progress: @escaping @Sendable (String) -> Void = { _ in }) async -> ComponentCheckResult {
        var steps: [ComponentCheckResult.Step] = []
        func finish(_ passed: Bool) -> ComponentCheckResult {
            ComponentCheckResult(source: source.tag, version: version.version, passed: passed, steps: steps)
        }
        let problems = source.problems
        guard problems.isEmpty else {
            steps.append(.init(description: "The source is valid: " + problems.joined(separator: " "), passed: false))
            return finish(false)
        }
        let setup = EnvironmentSetup(engine: engine)
        let result: SourceInstallResult
        do {
            result = try await setup.install(source, version: version, progress: progress)
        } catch {
            steps.append(.init(description: "Download, checksum and install: \(error.localizedDescription)", passed: false))
            try? record(finish(false))
            return finish(false)
        }
        steps.append(.init(description: "Downloaded \(version.fileName) and matched its SHA-256", passed: true))
        if let from = result.librariesFrom {
            steps.append(.init(description: "Added \(result.librariesAdded) libraries from \(from); every library it loads is found", passed: true))
        } else if source.kind == .wine {
            steps.append(.init(description: "Every library it loads is in its download", passed: true))
        }
        let labelled = source.containsD3DMetal == true
        steps.append(.init(description: result.containsD3DMetal
                               ? "Includes D3DMetal\(labelled ? " (labelled)" : ": not labelled contains_d3dmetal")"
                               : "Doesn't include D3DMetal\(labelled ? " (but is labelled contains_d3dmetal)" : "")",
                           passed: result.containsD3DMetal == labelled))
        if let exports = result.exportsMacDriverFunctions {
            steps.append(.init(description: "Runs D3DMetal and DXMT: \(exports ? "yes" : "no") (macOS driver functions)", passed: true))
        }
        if source.kind == .wine {
            progress("Creating a bottle with \(source.name) \(version.version)")
            do {
                let bottle = try await engine.createBottle(name: "Check \(source.tag) \(version.version)", wineID: result.component.id)
                steps.append(.init(description: "Created a bottle: Wine's setup (wineboot) ran", passed: true))
                try? FileManager.default.removeItem(at: engine.bottles.root(of: bottle))   // a check bottle, not the Trash
            } catch {
                steps.append(.init(description: "Created a bottle: \(error.localizedDescription)", passed: false))
                try? record(finish(false))
                return finish(false)
            }
        }
        let outcome = finish(steps.allSatisfy(\.passed))
        try? record(outcome)
        return outcome
    }
}
