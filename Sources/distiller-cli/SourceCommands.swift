import ArgumentParser
import DistillerCore
import Foundation

struct SourcesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sources",
        abstract: "Where Wine builds, graphics layers and winetricks come from: list sources and their versions, add one, install from it.",
        subcommands: [List.self, Refresh.self, Files.self, Add.self, Install.self, Updates.self, Check.self, Repair.self]
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List every Wine build, graphics layer and winetricks Distiller knows (published sources, yours, and what you imported) with each version: installed, active, kept, or with a known problem.")

        @Flag(help: "Only components with an installed version.")
        var installed = false

        func run() throws {
            let engine = try makeEngine()
            for listing in engine.componentListings() where !installed || listing.isInstalled {
                let origin = listing.origin == .community ? "" : listing.origin == .yours ? " (yours)" : " (imported)"
                let paused = listing.updatesPaused ? " (updates paused)" : ""
                print("\(listing.id)\t\(listing.kind.rawValue)\t\(listing.name): \(listing.details)\(origin)\(paused)")
                if listing.versions.isEmpty { print("    no versions listed yet") }
                for version in listing.versions {
                    var notes: [String] = []
                    if version.isInstalled { notes.append(version.isActive ? "installed, active" : "installed") }
                    if version.isKept { notes.append("kept") }
                    if !version.games.isEmpty { notes.append("kept for \(version.games.joined(separator: ", "))") }
                    if version.isUnused { notes.append("no game needs it") }
                    if let problem = version.problem { notes.append("not chosen automatically: \(problem)") }
                    let date = version.published.map { "  \($0)" } ?? ""
                    print("    \(version.version)\(date)\(notes.isEmpty ? "" : "  (\(notes.joined(separator: "; ")))")")
                }
            }
        }
    }

    struct Refresh: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Download the published sources again (new versions arrive there once reviewed).")

        func run() async throws {
            let catalogue = try await EnvironmentSetup(engine: try makeEngine()).refreshCatalogue()
            print("\(catalogue.components.count) published sources, \(catalogue.components.reduce(0) { $0 + $1.versions.count }) versions.")
        }
    }

    struct Files: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the files in a GitHub repository's recent releases, with whether GitHub publishes a checksum.")

        @Argument(help: "owner/name, such as Sikarugir-App/Engines.")
        var repository: String

        func run() async throws {
            let setup = EnvironmentSetup(engine: try makeEngine())
            for file in try await setup.releaseFiles(repository: repository) {
                let size = file.size.map { " \($0 / 1_048_576) MB" } ?? ""
                print("\(file.release)\t\(file.name)\(size)\(file.sha256 == nil ? "  (no checksum)" : "")")
            }
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add a source from a file (the format of components/<kind>/<tag>.yaml in the recipes repository).")

        @Argument(help: "The source's YAML file.")
        var file: String

        func run() throws {
            let engine = try makeEngine()
            let text = try String(contentsOf: URL(fileURLWithPath: (file as NSString).expandingTildeInPath), encoding: .utf8)
            let source = try ComponentSource.decode(yaml: text)
            let url = try engine.saveSource(source)
            print("Added \(source.tag) (\(url.path)). Install it with: distiller sources install \(source.tag)")
        }
    }

    struct Install: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Download, check and install a version a source lists (or, for a source you added that lists none, a file from its GitHub releases).")

        @Argument(help: "The source's tag.")
        var tag: String

        @Option(help: "A version the source lists, instead of the newest one without a known problem.")
        var version: String?

        @Option(help: "For a source that lists no versions: a particular file from its releases, instead of the newest matching one.")
        var file: String?

        func run() async throws {
            let engine = try makeEngine()
            guard let source = engine.componentSources.source(tag: tag) else {
                throw ValidationError("No source is tagged \(tag). See: distiller sources list")
            }
            let setup = EnvironmentSetup(engine: engine)
            let result: SourceInstallResult
            if !source.versions.isEmpty {
                guard file == nil else { throw ValidationError("\(tag) lists its versions; choose one with --version.") }
                let listed: ComponentSource.Version?
                if let version { listed = source.listedVersion(version) } else { listed = EnvironmentSetup.versionToInstall(of: source) }
                guard let listed else {
                    throw ValidationError(version.map { "\(tag) doesn't list \($0). See: distiller sources list" } ?? "\(tag) lists no version without a known problem; choose one with --version.")
                }
                if let problem = listed.problem { print("Note: \(tag) \(listed.version) has a known problem: \(problem)") }
                result = try await setup.install(source, version: listed) { print($0) }
                let newest = engine.components.installed().filter { $0.manifest.id == source.tag }
                    .max { VersionNumber($0.manifest.version) < VersionNumber($1.manifest.version) }
                if newest?.id != result.component.id {
                    try engine.components.setKept(result.component.id, true)
                    print("Kept \(result.component.id): it isn't the newest, so cleanup won't remove it (undo: distiller components keep \(result.component.id) --off).")
                }
            } else {
                guard version == nil else { throw ValidationError("\(tag) lists no versions yet; choose a file from its releases with --file.") }
                var chosen: ReleaseFile?
                if let file {
                    guard let repository = source.watch.githubRelease?.repository else { throw ValidationError("\(tag) isn't watched in GitHub releases.") }
                    chosen = try await setup.releaseFiles(repository: repository).first { $0.name == file }
                    guard chosen != nil else { throw ValidationError("\(file) isn't in github.com/\(repository)'s releases.") }
                }
                result = try await setup.install(source, file: chosen) { print($0) }
            }
            print("Installed \(result.component.manifest.displayName) (\(result.component.id)), checked against its SHA-256.")
            if let from = result.librariesFrom { print("  Added \(result.librariesAdded) libraries from \(from).") }
            print("  D3DMetal: \(result.containsD3DMetal ? "included (its publisher answers for it under Apple's terms)" : "not included")")
            switch result.exportsMacDriverFunctions {
            case true?: print("  Runs D3DMetal and DXMT: yes (exports the macOS driver functions they need)")
            case false?: print("  Runs D3DMetal and DXMT: no (its macOS driver doesn't export the functions they need)")
            case nil: print("  Runs D3DMetal and DXMT: couldn't tell")
            }
        }
    }

    struct Updates: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show, pause or resume new versions of one component.",
            discussion: "Paused: update checks skip it, so it stays on the versions installed; you can still install another version with 'distiller sources install <tag> --version <v>'."
        )

        @Argument(help: "The source's tag, such as wine-staging.")
        var tag: String

        @Argument(help: "on (take new versions) or off (pause them). Omit to show.")
        var setting: String?

        func run() throws {
            let engine = try makeEngine()
            guard engine.componentListings().contains(where: { $0.id == tag }) else {
                throw ValidationError("No component is tagged \(tag). See: distiller sources list")
            }
            switch setting {
            case "on"?: try engine.components.setUpdatesPaused(tag, false)
            case "off"?: try engine.components.setUpdatesPaused(tag, true)
            case nil: break
            default: throw ValidationError("Say on or off.")
            }
            print(engine.components.pausedUpdates().contains(tag) ? "\(tag): updates paused." : "\(tag): takes new versions.")
        }
    }

    struct Check: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Check that every library an installed Wine build's programs load can be found.")

        @Argument(help: "The build, as id@version or just id (every installed version).")
        var component: String

        func run() throws {
            let engine = try makeEngine()
            let builds = engine.components.installed().filter {
                $0.manifest.kind == .wine && ($0.id == component || $0.manifest.id == component)
            }
            guard !builds.isEmpty else { throw ValidationError("No Wine build \(component) is installed. See: distiller components list") }
            var failed = false
            for build in builds {
                let fallback = build.manifest.effectiveLibraryPaths.map { build.directory.appendingPathComponent($0) }
                let missing = MachODependencies.missingRPathLibraries(in: build.directory, fallback: fallback)
                if missing.isEmpty {
                    print("\(build.id): every library is found" + (fallback.isEmpty ? "" : " (with \(build.manifest.effectiveLibraryPaths.joined(separator: ", ")) as a library folder)"))
                } else {
                    failed = true
                    print("\(build.id): can't find")
                    for (library, users) in missing.sorted(by: { $0.key < $1.key }) {
                        print("  \(library), needed by \(users.prefix(3).joined(separator: ", "))\(users.count > 3 ? " and \(users.count - 3) more" : "")")
                    }
                }
            }
            if failed { throw ExitCode.failure }
        }
    }

    struct Repair: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add what an installed Wine build is missing from the build it takes libraries from (libraries, the Vulkan driver), in it and the builds made from it.")

        @Argument(help: "The source's tag, such as sikarugir.")
        var tag: String

        func run() throws {
            let engine = try makeEngine()
            let changed = try EnvironmentSetup(engine: engine).repairLibraries(tag: tag)
            print(changed.isEmpty ? "Nothing to add: \(tag) builds have everything." : "Updated " + changed.joined(separator: ", ") + ".")
        }
    }
}
