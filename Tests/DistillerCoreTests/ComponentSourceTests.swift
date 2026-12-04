import CryptoKit
import Foundation
import XCTest
@testable import DistillerCore

/// Serves release listings (JSON) and downloads (bytes) by path.
final class FakeSourceServer: URLProtocol {
    nonisolated(unsafe) static var responses: [String: Data] = [:]

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeSourceServer.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = Self.responses[request.url?.path ?? ""]
        let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Recipes name Wine builds by tag; a tag Distiller doesn't know can be described as a source,
/// installed from its publisher's GitHub release (checked against GitHub's checksum), completed
/// with another build's libraries, and checked.
final class ComponentSourceTests: XCTestCase {
    var root: URL!
    var engine: DistillerEngine!

    let sourceYAML = #"""
    schema: 1
    tag: my-engine
    kind: wine
    name: Sikarugir Wine
    publisher: Sikarugir
    homepage: https://github.com/Sikarugir-App/Engines
    license: LGPL-2.1-or-later
    get:
      github_release:
        repository: Sikarugir-App/Engines
        asset: '^WS12WineSikarugir([0-9][0-9._]*)\.tar\.xz$'
    provides:
      family: my-engine
      arch: x86_64
    libraries_from: wine-staging
    """#

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-sources-\(UUID().uuidString)")
        engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        FakeSourceServer.responses = [:]
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testReadsAndChecksASource() throws {
        let source = try ComponentSource.decode(yaml: sourceYAML)
        XCTAssertEqual(source.tag, "my-engine")
        XCTAssertEqual(source.family, "my-engine")
        XCTAssertEqual(source.schema, 2, "Schema 1 files (get) are read as schema 2 (watch)")
        XCTAssertTrue(source.versions.isEmpty)
        XCTAssertEqual(source.librariesFrom, "wine-staging")
        XCTAssertEqual(source.repositoryPath, "components/wine/my-engine.yaml")
        XCTAssertEqual(source.version(of: "WS12WineSikarugir10.0_8.tar.xz"), "10.0_8")
        XCTAssertNil(source.version(of: "Template-1.0.27.tar.xz"))
        XCTAssertEqual(try ComponentSource.decode(yaml: source.encoded()), source, "Round trip")

        func problems(_ change: (inout ComponentSource) -> Void) -> [String] {
            var copy = source
            change(&copy)
            return copy.problems
        }
        XCTAssertTrue(source.problems.isEmpty)
        XCTAssertFalse(problems { $0.tag = "Sikarugir Wine" }.isEmpty)
        XCTAssertFalse(problems { $0.homepage = "http://example.com" }.isEmpty)
        XCTAssertFalse(problems { $0.license = "" }.isEmpty)
        XCTAssertFalse(problems { $0.watch.githubRelease?.repository = "https://github.com/x/y" }.isEmpty)
        XCTAssertFalse(problems { $0.watch.githubRelease?.asset = #"^engine\.tar\.xz$"# }.isEmpty, "No version group")
        XCTAssertFalse(problems { $0.watch.githubRelease?.asset = "(" }.isEmpty)
        XCTAssertFalse(problems { $0.watch.homebrew = .init(cask: "wine-stable") }.isEmpty, "One place to watch")
        XCTAssertFalse(problems { $0.watch = .init() }.isEmpty)
        let listed = ComponentSource.Version(version: "10.0_8", url: "https://github.com/Sikarugir-App/Engines/releases/download/v1.0/WS12WineSikarugir10.0_8.tar.xz",
                                             sha256: String(repeating: "a", count: 64))
        XCTAssertTrue(problems { $0.versions = [listed] }.isEmpty)
        XCTAssertFalse(problems { $0.versions = [listed, listed] }.isEmpty, "Listed twice")
        XCTAssertFalse(problems { var bad = listed; bad.sha256 = "abc"; $0.versions = [bad] }.isEmpty)
        XCTAssertFalse(problems { var bad = listed; bad.url = "https://example.com/WS12WineSikarugir10.0_8.tar.xz"; $0.versions = [bad] }.isEmpty,
                       "Only from the watched repository")
        XCTAssertFalse(problems { var bad = listed; bad.url = "http://github.com/Sikarugir-App/Engines/releases/download/v1.0/x"; $0.versions = [bad] }.isEmpty)
        XCTAssertFalse(problems { $0.recommended = true; $0.kind = .graphics; $0.provides = .init(backend: .dxvk) }.isEmpty)
        XCTAssertFalse(problems { $0.librariesFrom = "my-engine" }.isEmpty)
        XCTAssertFalse(problems { $0.kind = .graphics }.isEmpty, "A graphics layer names its backend")
        XCTAssertThrowsError(try ComponentSource.decode(yaml: sourceYAML.replacingOccurrences(of: "tag: my-engine", with: "tag: A")))
    }

    func testMakesAPatternFromAFileName() throws {
        let cases: [(String, String, String)] = [
            ("WS12WineSikarugir10.0_8.tar.xz", #"^WS12WineSikarugir([0-9][0-9._]*)\.tar\.xz$"#, "10.0_8"),
            ("wine-staging-11.21-osx64.tar.xz", #"^wine-staging-([0-9][0-9._]*)-osx64\.tar\.xz$"#, "11.21"),
            ("dxmt-v0.80-builtin.tar.gz", #"^dxmt-v([0-9][0-9._]*)-builtin\.tar\.gz$"#, "0.80"),
            ("engine64.zip", #"^engine([0-9][0-9._]*)\.zip$"#, "64"),
        ]
        for (file, pattern, version) in cases {
            XCTAssertEqual(ComponentSource.pattern(forFileName: file), pattern, file)
            var source = try ComponentSource.decode(yaml: sourceYAML)
            source.watch.githubRelease?.asset = ComponentSource.pattern(forFileName: file)
            XCTAssertEqual(source.version(of: file), version, file)
            XCTAssertTrue(source.problems.isEmpty, file)
        }
        // A newer file matches the same pattern; a different file doesn't.
        var source = try ComponentSource.decode(yaml: sourceYAML)
        source.watch.githubRelease?.asset = ComponentSource.pattern(forFileName: "WS12WineSikarugir10.0_8.tar.xz")
        XCTAssertEqual(source.version(of: "WS12WineSikarugir11.0_1.tar.xz"), "11.0_1")
        XCTAssertNil(source.version(of: "WS11WineSikarugir11.0_1.tar.xz"))
    }

    func testThePublishedSourcesAreBuiltIn() throws {
        // BuiltInComponents.swift, generated from distiller-recipes' components/: every source reads.
        let builtIn = try ComponentCatalogue.decode(Data(ComponentCatalogue.builtInJSON.utf8))
        XCTAssertEqual(builtIn.components.count, ComponentSources.builtIn.count, "No source dropped as invalid")
        let tags = Set(ComponentSources.builtIn.map(\.tag))
        XCTAssertTrue(tags.isSuperset(of: ["wine-staging", "wine-devel", "wine-stable", "sikarugir", "crossover-sikarugir",
                                           "dxmt", "dxvk-macos", "winetricks"]), "\(tags)")
        let sources = ComponentSources()
        XCTAssertEqual(sources.wineSource(family: "winehq")?.tag, "wine-staging", "The recommended source")
        XCTAssertEqual(sources.wineSource(family: "crossover")?.tag, "crossover-sikarugir")
        XCTAssertEqual(sources.wineSource(family: "sikarugir")?.tag, "sikarugir")
        XCTAssertEqual(sources.graphicsSource(.dxvk)?.tag, "dxvk-macos")
        XCTAssertEqual(sources.winetricks?.tag, "winetricks")
        for source in ComponentSources.builtIn {
            XCTAssertFalse(source.versions.isEmpty, "\(source.tag) lists a version to download")
            XCTAssertNotNil(EnvironmentSetup.versionToInstall(of: source), source.tag)
        }
        // A version with a problem is never chosen by itself.
        let sikarugir = try XCTUnwrap(sources.source(tag: "sikarugir"))
        XCTAssertNotNil(sikarugir.listedVersion("11.0_1")?.problem)
        XCTAssertEqual(EnvironmentSetup.versionToInstall(of: sikarugir)?.version, "10.0_8", "11.0 and 11.0_1 have problems")
        XCTAssertEqual(EnvironmentSetup.versionToInstall(of: sikarugir, minimum: "11.1")?.version, nil)
    }

    func testADownloadedCatalogueReplacesTheBuiltInOne() throws {
        XCTAssertEqual(engine.publishedSources.map(\.tag), ComponentSources.builtIn.map(\.tag))
        var source = try ComponentSource.decode(yaml: sourceYAML)
        source.versions = [.init(version: "2.0", url: "https://github.com/Sikarugir-App/Engines/releases/download/v1.0/WS12WineSikarugir2.0.tar.xz",
                                 sha256: String(repeating: "b", count: 64))]
        var broken = source
        broken.tag = "Not A Tag"
        let catalogue = ComponentCatalogue(components: [source, broken])
        let saved = try engine.saveCatalogue(JSONEncoder().encode(catalogue))
        XCTAssertEqual(saved.components.map(\.tag), ["my-engine"], "Invalid sources are left out")
        XCTAssertEqual(engine.publishedSources.map(\.tag), ["my-engine"])
        XCTAssertThrowsError(try engine.saveSource(source), "A published tag can't be replaced locally")
        XCTAssertThrowsError(try engine.saveCatalogue(Data(#"{"schema":3,"components":[]}"#.utf8)), "A newer format needs a newer Distiller")
        XCTAssertEqual(engine.publishedSources.map(\.tag), ["my-engine"], "The last good catalogue stays")
    }

    func testFindsWhatARecipeIsMissing() throws {
        let recipe = Recipe(id: "steam", game: GameInfo(title: "Steam", slug: "steam"),
                            stack: StackSpec(runner: RunnerRequirement(family: "my-engine"), graphics: .wined3d),
                            launch: LaunchSpec(exe: SteamLibrary.clientPath))
        XCTAssertEqual(engine.missingComponents(for: recipe).map(\.tag), ["my-engine"])
        XCTAssertNil(engine.missingComponents(for: recipe).first?.source, "Nothing known yet")

        let source = try ComponentSource.decode(yaml: sourceYAML)
        try engine.saveSource(source)
        XCTAssertEqual(engine.missingComponents(for: recipe).first?.source, source, "The player's source can install it")
        XCTAssertThrowsError(try engine.saveSource(ComponentSources.builtIn[0]), "Published sources can't be replaced")

        // Families whose published source lists versions are downloaded, not described.
        var winehq = recipe
        winehq.stack.runner.family = "winehq"
        XCTAssertTrue(engine.missingComponents(for: winehq).isEmpty)

        var sikarugir = recipe
        sikarugir.stack.runner.family = "sikarugir"
        XCTAssertTrue(engine.missingComponents(for: sikarugir).isEmpty)
        try addWine(id: "my-engine", version: "10.0_8", family: "my-engine")
        XCTAssertTrue(engine.missingComponents(for: recipe).isEmpty, "Installed")
    }

    func testReadsTheLibrariesAProgramLoads() throws {
        let file = root.appendingPathComponent("ntdll.so")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.machO(loading: ["@rpath/libglib-2.0.0.dylib", "/usr/lib/libSystem.B.dylib"]).write(to: file)
        XCTAssertEqual(MachODependencies.libraries(of: file), ["@rpath/libglib-2.0.0.dylib", "/usr/lib/libSystem.B.dylib"])
        try Data("#!/bin/sh\n".utf8).write(to: root.appendingPathComponent("script"))
        XCTAssertNil(MachODependencies.libraries(of: root.appendingPathComponent("script")))
        var truncated = Self.machO(loading: ["@rpath/libx.dylib"])
        truncated.removeLast(10)
        try truncated.write(to: file)
        XCTAssertNil(MachODependencies.libraries(of: file), "A command running past the end")
    }

    func testFindsLibrariesTheWayTheProgramsDo() throws {
        // Like Sikarugir 11.0_1: wineserver loads libinotify through @rpath with no search
        // paths of its own; ntdll.so searches its own folder.
        let build = root.appendingPathComponent("build")
        let unix = build.appendingPathComponent("lib/wine/x86_64-unix")
        try FileManager.default.createDirectory(at: unix, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: build.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Self.machO(loading: ["@rpath/libinotify.0.dylib", "/usr/lib/libSystem.B.dylib"], executable: true)
            .write(to: build.appendingPathComponent("bin/wineserver"))
        try Self.machO(loading: ["@rpath/libinotify.0.dylib", "@rpath/win32u.so"], rpaths: ["@loader_path/"])
            .write(to: unix.appendingPathComponent("ntdll.so"))
        try Self.machO(loading: []).write(to: unix.appendingPathComponent("win32u.so"))
        try Self.machO(loading: []).write(to: unix.appendingPathComponent("libinotify.0.dylib"))
        XCTAssertEqual(MachODependencies.searchPaths(of: unix.appendingPathComponent("ntdll.so")), ["@loader_path/"])

        XCTAssertEqual(MachODependencies.missingRPathLibraries(in: build), ["libinotify.0.dylib": ["bin/wineserver"]],
                       "ntdll.so finds it next to itself; wineserver can't")
        XCTAssertEqual(MachODependencies.missingRPathLibraries(in: build, fallback: [unix]), [:], "With the library folder it can")
    }

    func testTheLibraryFolderReachesWineAndScripts() throws {
        var manifest = ComponentManifest(id: "sikarugir", kind: .wine, version: "11.0_1", displayName: "Sikarugir 11.0_1", arch: .x86_64, family: "sikarugir")
        let directory = root.appendingPathComponent("Components/wine/sikarugir-11.0_1")
        let prefix = root.appendingPathComponent("prefix")
        XCTAssertNil(WineEnvironment.build(prefix: prefix, wine: InstalledComponent(manifest: manifest, directory: directory), graphics: nil, resolved: nil)["DYLD_FALLBACK_LIBRARY_PATH"])

        // Installed before library_paths existed: libraries_from implies the folder.
        manifest.librariesFrom = "wine-staging@11.21"
        let wine = InstalledComponent(manifest: manifest, directory: directory)
        let env = WineEnvironment.build(prefix: prefix, wine: wine, graphics: nil, resolved: nil)
        XCTAssertEqual(env["DYLD_FALLBACK_LIBRARY_PATH"], directory.appendingPathComponent("lib/wine/x86_64-unix").path)

        // A recipe can't change it.
        let recipe = Recipe(id: "x", game: GameInfo(title: "X", slug: "x"),
                            stack: StackSpec(runner: RunnerRequirement(family: "sikarugir"), graphics: .wined3d),
                            env: ["DYLD_FALLBACK_LIBRARY_PATH": "/tmp"], launch: LaunchSpec(exe: #"C:\x.exe"#))
        let resolved = engine.resolve(recipe)
        XCTAssertEqual(WineEnvironment.build(prefix: prefix, wine: wine, graphics: nil, resolved: resolved)["DYLD_FALLBACK_LIBRARY_PATH"],
                       directory.appendingPathComponent("lib/wine/x86_64-unix").path)

        // winetricks runs through /bin/bash, which drops DYLD_* variables: its wrappers set it again.
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let loader = directory.appendingPathComponent("bin/wine")
        try Data("#!/bin/sh\n".utf8).write(to: loader)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: loader.path)
        var scriptEnv = env
        XCTAssertTrue(try WineEnvironment.useScriptWrappers(for: wine, environment: &scriptEnv, in: root.appendingPathComponent("wrappers")))
        let wrapper = try XCTUnwrap(scriptEnv["WINE"])
        let script = try String(contentsOfFile: wrapper, encoding: .utf8)
        XCTAssertTrue(script.contains("export DYLD_FALLBACK_LIBRARY_PATH='\(directory.path)/lib/wine/x86_64-unix'"), script)
        XCTAssertTrue(script.contains("exec '\(loader.path)' \"$@\""), script)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: try XCTUnwrap(scriptEnv["WINESERVER"])))
        // winetricks tells the kind of Wine from the real programs, not the scripts (or it
        // guesses a wine64 next to the wrapper that isn't there: "cmd.exe returned empty string").
        XCTAssertEqual(scriptEnv["WINE_BINDIR"], directory.appendingPathComponent("bin").path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("wrappers/wine64").path), "This build has no wine64")
        // A build with wine64 gets a wrapper for it too, where winetricks looks.
        let wine64 = directory.appendingPathComponent("bin/wine64")
        try Data("#!/bin/sh\n".utf8).write(to: wine64)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wine64.path)
        var classic = env
        try WineEnvironment.useScriptWrappers(for: wine, environment: &classic, in: root.appendingPathComponent("classic"))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("classic/wine64").path))
        var plain: [String: String] = [:]
        XCTAssertFalse(try WineEnvironment.useScriptWrappers(for: wine, environment: &plain, in: root.appendingPathComponent("none")), "Not needed")
        XCTAssertTrue(plain.isEmpty)
    }

    func testInstallsASourceWithAnotherBuildsLibraries() async throws {
        let staging = try addWine(id: "wine-staging", version: "11.21", family: "winehq")
        let stagingLib = staging.directory.appendingPathComponent("lib")
        try FileManager.default.createDirectory(at: stagingLib.appendingPathComponent("GStreamer.framework/Versions/1.0/lib"), withIntermediateDirectories: true)
        try Self.machO(loading: []).write(to: stagingLib.appendingPathComponent("libinotify.0.dylib"))
        try FileManager.default.createSymbolicLink(atPath: stagingLib.appendingPathComponent("libinotify.dylib").path, withDestinationPath: "libinotify.0.dylib")
        try Self.machO(loading: []).write(to: stagingLib.appendingPathComponent("GStreamer.framework/Versions/1.0/lib/libglib-2.0.0.dylib"))
        // Wine Staging's Vulkan loader finds MoltenVK through this manifest (Staging's own Wine points the loader at it).
        try Self.machO(loading: []).write(to: stagingLib.appendingPathComponent("libMoltenVK.dylib"))
        let icd = staging.directory.appendingPathComponent("share/vulkan/icd.d")
        try FileManager.default.createDirectory(at: icd, withIntermediateDirectories: true)
        try #"{"file_format_version":"1.0.0","ICD":{"library_path":"../../../lib/libMoltenVK.dylib","api_version":"1.4.0","is_portability_driver":true}}"#
            .write(to: icd.appendingPathComponent("MoltenVK_icd.json"), atomically: true, encoding: .utf8)

        let archive = try makeEngineArchive(needs: ["@rpath/libinotify.0.dylib", "@rpath/libglib-2.0.0.dylib"])
        try serve(archive, named: "WS12WineSikarugir10.0_8.tar.xz", olderVersion: true)

        let setup = EnvironmentSetup(engine: engine, session: FakeSourceServer.session())
        let source = try ComponentSource.decode(yaml: sourceYAML)
        let newest = try await setup.newestFile(for: source)
        XCTAssertEqual(newest.name, "WS12WineSikarugir10.0_8.tar.xz", "Newest by version, not listing order")
        let result = try await setup.install(source)
        XCTAssertEqual(result.component.manifest.id, "my-engine")
        XCTAssertEqual(result.component.manifest.version, "10.0_8")
        XCTAssertEqual(result.component.manifest.family, "my-engine")
        XCTAssertEqual(result.component.manifest.librariesFrom, "wine-staging@11.21")
        XCTAssertEqual(result.component.manifest.libraryPaths, ["lib/wine/x86_64-unix"])
        XCTAssertEqual(result.librariesAdded, 4, "The libraries, the link and MoltenVK")
        // The Vulkan driver manifest comes too, pointing at MoltenVK where it was put, and Wine is pointed at it.
        let manifest = result.component.directory.appendingPathComponent("share/vulkan/icd.d/MoltenVK_icd.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        XCTAssertEqual((json["ICD"] as? [String: Any])?["library_path"] as? String, "../../../lib/wine/x86_64-unix/libMoltenVK.dylib")
        XCTAssertEqual((json["ICD"] as? [String: Any])?["is_portability_driver"] as? Bool, false,
                       "Offered as a regular driver: Wine builds like Sikarugir's don't ask for portability drivers")
        let env = WineEnvironment.build(prefix: root.appendingPathComponent("prefix"), wine: result.component, graphics: nil, resolved: nil)
        let resolved = { (path: String?) in path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }
        XCTAssertEqual(resolved(env["VK_DRIVER_FILES"]), manifest.resolvingSymlinksInPath().path)
        XCTAssertEqual(resolved(env["VK_ICD_FILENAMES"]), manifest.resolvingSymlinksInPath().path)
        let plainStaging = WineEnvironment.build(prefix: root.appendingPathComponent("prefix"), wine: staging, graphics: nil, resolved: nil)
        XCTAssertNil(plainStaging["VK_DRIVER_FILES"], "Builds that point the loader themselves are left alone")

        // Builds installed before the manifest was copied are repaired, with the builds composed from them.
        try FileManager.default.removeItem(at: manifest)
        XCTAssertEqual(try setup.repairLibraries(tag: "my-engine"), ["my-engine@10.0_8"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifest.path))
        XCTAssertEqual(try setup.repairLibraries(tag: "my-engine"), [], "Nothing more to add")
        XCTAssertFalse(result.containsD3DMetal)
        let unix = result.component.directory.appendingPathComponent("lib/wine/x86_64-unix")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unix.appendingPathComponent("libglib-2.0.0.dylib").path))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: unix.appendingPathComponent("libinotify.dylib").path), "libinotify.0.dylib")
        XCTAssertTrue(engine.missingComponents(for: steamRecipe()).isEmpty)
    }

    func testListsTheMostRecentlyUploadedFilesFirst() async throws {
        // Some projects keep every build in one release, oldest first.
        FakeSourceServer.responses["/repos/Sikarugir-App/Engines/releases"] = Data(#"""
        [{"tag_name":"v1.0","draft":false,"prerelease":false,"assets":[
          {"name":"WS11WineCX19.0.2.tar.xz","browser_download_url":"https://example.com/a","updated_at":"2024-10-03T10:00:00Z"},
          {"name":"WS12WineSikarugir10.0_8.tar.xz","browser_download_url":"https://example.com/b","digest":"sha256:ab","updated_at":"2026-10-01T09:00:00Z"},
          {"name":"WS12WineSikarugir11.0_1.tar.xz","browser_download_url":"https://example.com/c","digest":"sha256:cd","updated_at":"2026-10-01T09:00:00Z"},
          {"name":"insecure.tar.xz","browser_download_url":"http://example.com/d","updated_at":"2026-11-01T09:00:00Z"}
        ]},
         {"tag_name":"draft","draft":true,"prerelease":false,"assets":[{"name":"x.tar.xz","browser_download_url":"https://example.com/x"}]}]
        """#.utf8)
        let files = try await EnvironmentSetup(engine: engine, session: FakeSourceServer.session()).releaseFiles(repository: "Sikarugir-App/Engines")
        XCTAssertEqual(files.map(\.name), ["WS12WineSikarugir10.0_8.tar.xz", "WS12WineSikarugir11.0_1.tar.xz", "WS11WineCX19.0.2.tar.xz"],
                       "Newest uploads first (ties keep GitHub's order); no http files or drafts")
        XCTAssertEqual(files.first?.sha256, "ab")
        XCTAssertNil(files.last?.sha256)
    }

    func testOrdersFilesByGroupAndVersion() {
        func file(_ name: String, _ uploaded: String) -> ReleaseFile {
            ReleaseFile(release: "v1.0", name: name, size: nil, sha256: "x", url: URL(string: "https://example.com/\(name)")!,
                        uploaded: ISO8601DateFormatter().date(from: uploaded))
        }
        // As GitHub lists them: an old line of builds, then the current ones, versions unordered.
        let files = [
            file("WS11WineCX21.2.0.tar.xz", "2024-10-18T00:00:00Z"),
            file("WS11WineCX19.0.2.tar.xz", "2024-10-03T00:00:00Z"),
            file("WS12WineSikarugir10.0_7.tar.xz", "2026-09-01T00:00:00Z"),
            file("WS12WineSikarugir11.0_1.tar.xz", "2026-10-01T00:00:00Z"),
            file("WS12WineSikarugir10.0_8.tar.xz", "2026-10-01T00:00:00Z"),
            file("WS12WineSikarugir10.0.tar.xz", "2025-02-01T00:00:00Z"),
        ]
        XCTAssertEqual(ReleaseFile.orderedForChoosing(files).map(\.name), [
            "WS12WineSikarugir11.0_1.tar.xz", "WS12WineSikarugir10.0_8.tar.xz", "WS12WineSikarugir10.0_7.tar.xz", "WS12WineSikarugir10.0.tar.xz",
            "WS11WineCX21.2.0.tar.xz", "WS11WineCX19.0.2.tar.xz",
        ], "The most recently updated group first, each newest version first")
        // With the source's pattern, what it matches comes first.
        let cx = ComponentSource.pattern(forFileName: "WS11WineCX19.0.2.tar.xz")
        XCTAssertEqual(ReleaseFile.orderedForChoosing(files, pattern: cx).prefix(2).map(\.name),
                       ["WS11WineCX21.2.0.tar.xz", "WS11WineCX19.0.2.tar.xz"])
    }

    func testRefusesIncompleteOrUncheckableBuilds() async throws {
        try addWine(id: "wine-staging", version: "11.21", family: "winehq")   // without the library the engine needs
        let archive = try makeEngineArchive(needs: ["@rpath/libgstreamer-1.0.0.dylib"])
        try serve(archive, named: "WS12WineSikarugir10.0_8.tar.xz")
        let setup = EnvironmentSetup(engine: engine, session: FakeSourceServer.session())
        let source = try ComponentSource.decode(yaml: sourceYAML)
        do {
            try await setup.install(source)
            XCTFail("Installed a build that's missing a library")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("libgstreamer-1.0.0.dylib"), error.localizedDescription)
        }
        XCTAssertTrue(engine.components.installed().filter { $0.manifest.id == "my-engine" }.isEmpty, "Removed again")

        try serve(archive, named: "WS12WineSikarugir10.0_8.tar.xz", checksum: false)
        do {
            try await setup.install(source)
            XCTFail("Installed a file without a checksum")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("checksum"), error.localizedDescription)
        }
    }

    // MARK: Helpers

    func steamRecipe() -> Recipe {
        Recipe(id: "steam", game: GameInfo(title: "Steam", slug: "steam"),
               stack: StackSpec(runner: RunnerRequirement(family: "my-engine"), graphics: .wined3d),
               launch: LaunchSpec(exe: SteamLibrary.clientPath))
    }

    @discardableResult
    func addWine(id: String, version: String, family: String) throws -> InstalledComponent {
        let manifest = ComponentManifest(id: id, kind: .wine, version: version, displayName: "\(id) \(version)", arch: .x86_64, family: family)
        let directory = engine.components.directory(for: manifest)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try engine.components.writeManifest(manifest, in: directory)
        return InstalledComponent(manifest: manifest, directory: directory)
    }

    /// A .tar.xz shaped like a Sikarugir engine: wswine.bundle with bin/wine and an ntdll.so
    /// loading `needs`.
    func makeEngineArchive(needs: [String]) throws -> Data {
        let folder = root.appendingPathComponent("archive-\(UUID().uuidString)")
        let bundle = folder.appendingPathComponent("wswine.bundle")
        let unix = bundle.appendingPathComponent("lib/wine/x86_64-unix")
        try FileManager.default.createDirectory(at: unix, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let wine = bundle.appendingPathComponent("bin/wine")
        try Data("#!/bin/sh\n".utf8).write(to: wine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wine.path)
        try Self.machO(loading: needs + ["@rpath/win32u.so"], rpaths: ["@loader_path/"]).write(to: unix.appendingPathComponent("ntdll.so"))
        // Like Sikarugir's: no search paths of its own.
        try Self.machO(loading: needs, executable: true).write(to: bundle.appendingPathComponent("bin/wineserver"))
        try Self.machO(loading: []).write(to: unix.appendingPathComponent("win32u.so"))
        let archive = folder.appendingPathComponent("engine.tar.xz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cJf", archive.path, "-C", folder.path, "wswine.bundle"]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        return try Data(contentsOf: archive)
    }

    func serve(_ archive: Data, named name: String, checksum: Bool = true, olderVersion: Bool = false) throws {
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        var assets = [#"{"name":"\#(name)","browser_download_url":"https://github.com/Sikarugir-App/Engines/releases/download/v1.0/\#(name)","size":\#(archive.count)\#(checksum ? #","digest":"sha256:\#(digest)""# : "")}"#]
        if olderVersion {
            // Listed first, but older; and a file that doesn't match the pattern.
            assets.insert(#"{"name":"WS12WineSikarugir10.0_7.tar.xz","browser_download_url":"https://github.com/Sikarugir-App/Engines/releases/download/v1.0/old.tar.xz","size":1,"digest":"sha256:00"}"#, at: 0)
            assets.append(#"{"name":"Template-1.0.27.tar.xz","browser_download_url":"https://github.com/Sikarugir-App/Engines/releases/download/v1.0/t.tar.xz","size":1}"#)
        }
        FakeSourceServer.responses["/repos/Sikarugir-App/Engines/releases"] =
            Data(#"[{"tag_name":"v1.0","draft":false,"prerelease":false,"assets":[\#(assets.joined(separator: ","))]}]"#.utf8)
        FakeSourceServer.responses["/Sikarugir-App/Engines/releases/download/v1.0/\(name)"] = archive
    }

    /// A minimal 64-bit Mach-O whose load commands load `libraries` and search `rpaths`.
    static func machO(loading libraries: [String], rpaths: [String] = [], executable: Bool = false) -> Data {
        func u32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        // Fields joined one by one: a long chain of `+` on Data is too much for CI's compiler
        // to type-check in reasonable time.
        func words(_ values: [UInt32]) -> Data { values.reduce(into: Data()) { $0 += u32($1) } }
        func padded(_ text: String, after header: Int) -> Data {
            var name = Data(text.utf8) + Data([0])
            while (header + name.count) % 8 != 0 { name.append(0) }
            return name
        }
        var commands = Data()
        for library in libraries {
            let name = padded(library, after: 24)
            commands += words([0xC, UInt32(24 + name.count), 24, 2, 0x10000, 0x10000])
            commands += name
        }
        for path in rpaths {
            let name = padded(path, after: 12)
            commands += words([0x8000_001C, UInt32(12 + name.count), 12])
            commands += name
        }
        let fileType: UInt32 = executable ? 2 : 6
        let header = words([0xFEED_FACF, 0x0100_0007, 3, fileType, UInt32(libraries.count + rpaths.count), UInt32(commands.count), 0, 0])
        return header + commands
    }
}
