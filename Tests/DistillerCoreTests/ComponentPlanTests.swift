import CryptoKit
import Foundation
import XCTest
@testable import DistillerCore

/// What a recipe needs (Wine, graphics layer, winetricks), resolved against what's installed and
/// the versions sources list, and installing those versions, checked against their SHA-256.
final class ComponentPlanTests: XCTestCase {
    var root: URL!
    var engine: DistillerEngine!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-plan-\(UUID().uuidString)")
        engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        FakeSourceServer.responses = [:]
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func recipe(_ runner: RunnerRequirement, graphics: GraphicsBackend = .wined3d, winetricks: [String]? = nil) -> Recipe {
        var recipe = Recipe(id: "test", game: GameInfo(title: "Test Game", slug: "test-game"),
                            stack: StackSpec(runner: runner, graphics: graphics), launch: LaunchSpec(exe: #"C:\Game\game.exe"#))
        if let winetricks { recipe.prefix = PrefixSpec(winetricks: winetricks) }
        return recipe
    }

    func addWine(_ id: String, _ version: String, family: String) throws {
        let manifest = ComponentManifest(id: id, kind: .wine, version: version, displayName: "\(id) \(version)", arch: .x86_64, family: family)
        let directory = engine.components.directory(for: manifest)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try engine.components.writeManifest(manifest, in: directory)
    }

    func state(_ plan: ComponentPlan, _ kind: ComponentNeed.Kind) -> ComponentNeed.State? {
        plan.needs.first { $0.kind == kind }?.state
    }

    func testDownloadsWhatARecipeNeeds() throws {
        let plan = engine.componentPlan(for: recipe(RunnerRequirement(family: "sikarugir", version: "10.0_8"), graphics: .dxvk,
                                                    winetricks: ["vcrun2022"]))
        XCTAssertEqual(plan.downloads.map { "\($0.download!.source.tag)@\($0.download!.version.version)" }.first, "sikarugir@10.0_8",
                       "The pinned version")
        XCTAssertEqual(plan.downloads.map(\.kind), [.wine, .graphics, .winetricks], "Wine first")
        XCTAssertEqual(plan.downloads[1].download?.source.tag, "dxvk-macos")
        XCTAssertEqual(plan.downloads[2].download?.source.tag, "winetricks")
        XCTAssertTrue(plan.problems.isEmpty)
        XCTAssertFalse(plan.isReady)

        // Without a pin: the family's recommended source, its newest version without a problem.
        let staging = engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq")))
        XCTAssertEqual(staging.downloads.first?.download?.source.tag, "wine-staging")
        XCTAssertNil(state(staging, .graphics), "WineD3D needs nothing")
        XCTAssertNil(state(staging, .winetricks), "No winetricks verbs")
        let sikarugir = engine.componentPlan(for: recipe(RunnerRequirement(family: "sikarugir")))
        XCTAssertNotEqual(sikarugir.downloads.first?.download?.version.version, "11.0_1", "A version with a problem isn't chosen")
        // A pinned source of the family.
        let devel = engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq", source: "wine-devel")))
        XCTAssertEqual(devel.downloads.first?.download?.source.tag, "wine-devel")
        // "any" with no Wine at all gets the recommended WineHQ build.
        XCTAssertEqual(engine.componentPlan(for: recipe(RunnerRequirement(family: "any"))).downloads.first?.download?.source.tag, "wine-staging")
    }

    func testUsesWhatsInstalledThatMatches() throws {
        try addWine("wine-staging", "11.20", family: "winehq")
        XCTAssertEqual(state(engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq"))), .wine), .installed("wine-staging 11.20"))
        guard case .download(let source, let version)? = state(engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq", version: "11.21"))), .wine) else {
            return XCTFail("A pinned version that isn't installed is downloaded")
        }
        XCTAssertEqual("\(source.tag)@\(version.version)", "wine-staging@11.21")
        try addWine("wine-staging", "11.21", family: "winehq")
        XCTAssertEqual(state(engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq", version: "11.21"))), .wine), .installed("wine-staging 11.21"))
        XCTAssertEqual(state(engine.componentPlan(for: recipe(RunnerRequirement(family: "any"))), .wine)?.isInstalled, true)
        XCTAssertTrue(engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq", version: "11.21"))).isReady)
    }

    func addLayer(_ backend: GraphicsBackend, _ id: String, _ version: String) throws {
        let manifest = ComponentManifest(id: id, kind: .graphics, version: version, displayName: "\(id) \(version)", arch: .x86_64,
                                         provides: backend, placement: .wineLib)
        let directory = engine.components.directory(for: manifest)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try engine.components.writeManifest(manifest, in: directory)
    }

    func testAPinnedGraphicsVersion() throws {
        let source = try XCTUnwrap(engine.componentSources.graphicsSource(.dxvk))
        let older = try XCTUnwrap(source.versions.first, "The built-in DXVK source lists a version")
        var pinned = recipe(RunnerRequirement(family: "winehq"), graphics: .dxvk)
        pinned.stack.graphicsVersion = older.version
        // Another version installed doesn't count: the pinned one is downloaded.
        try addLayer(.dxvk, "dxvk-macos", "99.0")
        guard case .download(let from, let version)? = state(engine.componentPlan(for: pinned), .graphics) else {
            return XCTFail("The pinned version is downloaded")
        }
        XCTAssertEqual("\(from.tag)@\(version.version)", "dxvk-macos@\(older.version)")
        try addLayer(.dxvk, "dxvk-macos", older.version)
        XCTAssertEqual(state(engine.componentPlan(for: pinned), .graphics), .installed("dxvk-macos \(older.version)"))
        XCTAssertEqual(try engine.graphicsLayer(.dxvk, version: older.version, for: nil).manifest.version, older.version)
        XCTAssertEqual(try engine.graphicsLayer(.dxvk, for: nil).manifest.version, "99.0", "Without a pin, the newest")
        // A version no source lists can't be had.
        pinned.stack.graphicsVersion = "0.0.1"
        guard case .unavailable? = state(engine.componentPlan(for: pinned), .graphics) else { return XCTFail("Unlisted pin") }
        XCTAssertThrowsError(try engine.graphicsLayer(.dxvk, version: "0.0.1", for: nil))
        // An override that switches layers drops the pin, which was the other layer's.
        let resolved = RecipeResolver.resolve(pinned, for: Macs.m3Pro, overrides: LocalOverrides(graphics: .dxmt))
        XCTAssertEqual(resolved.graphics, .dxmt)
        XCTAssertNil(resolved.graphicsVersion)
        XCTAssertEqual(RecipeResolver.resolve(pinned, for: Macs.m3Pro).graphicsVersion, "0.0.1")
    }

    func testAnInstalledVersionWithAProblemIsntUsedForNewBottles() throws {
        try addWine("sikarugir", "11.0_1", family: "sikarugir")
        guard case .download(_, let version)? = state(engine.componentPlan(for: recipe(RunnerRequirement(family: "sikarugir"))), .wine) else {
            return XCTFail("A version that works is downloaded instead")
        }
        XCTAssertEqual(version.version, "10.0_8")
        XCTAssertEqual(state(engine.componentPlan(for: recipe(RunnerRequirement(family: "sikarugir", version: "11.0_1"))), .wine),
                       .installed("sikarugir 11.0_1"), "Unless the recipe pins it")
        let resolved = engine.resolve(recipe(RunnerRequirement(family: "sikarugir")))
        XCTAssertEqual(try engine.chooseWine(for: resolved).manifest.version, "11.0_1", "With nothing else installed, it's still used")
        try addWine("sikarugir", "10.0_8", family: "sikarugir")
        XCTAssertEqual(try engine.chooseWine(for: resolved).manifest.version, "10.0_8", "A new bottle gets the version that works")
        let bottle = Bottle(id: "b", name: "Game", wine: "sikarugir@11.0_1", createdAt: Date())
        XCTAssertEqual(try engine.chooseWine(for: resolved, bottle: bottle).manifest.version, "11.0_1", "A bottle keeps the build that made it")
    }

    func testSaysWhatCantBeHad() throws {
        guard case .describe(let missing)? = state(engine.componentPlan(for: recipe(RunnerRequirement(family: "gptk"))), .wine) else {
            return XCTFail("A family no source provides is described by the player")
        }
        XCTAssertEqual(missing.tag, "gptk")
        for (runner, words) in [
            (RunnerRequirement(family: "sikarugir", version: "9.9"), "doesn't list"),
            (RunnerRequirement(family: "winehq", source: "nothing"), "doesn't know"),
            (RunnerRequirement(family: "winehq", source: "sikarugir"), "sikarugir build"),
            (RunnerRequirement(family: "sikarugir", minVersion: "99"), "no version 99 or newer"),
        ] {
            let problems = engine.componentPlan(for: recipe(runner)).problems
            XCTAssertEqual(problems.count, 1, "\(runner)")
            XCTAssertTrue(problems.first?.contains(words) == true, "\(problems)")
        }
        let d3dmetal = engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq"), graphics: .d3dmetal))
        XCTAssertTrue(d3dmetal.problems.first?.contains("Game Porting Toolkit") == true, "D3DMetal is never downloaded")
    }

    func testTellsAboutSourcesThatIncludeD3DMetal() throws {
        var labelled = try XCTUnwrap(ComponentSources.builtIn.first { $0.tag == "sikarugir" })
        labelled.containsD3DMetal = true
        _ = try engine.saveCatalogue(JSONEncoder().encode(ComponentCatalogue(components: [labelled])))
        XCTAssertEqual(engine.componentPlan(for: recipe(RunnerRequirement(family: "sikarugir"))).includesD3DMetal.map(\.tag), ["sikarugir"])
    }

    // MARK: Games already in the library

    /// A game in the library whose bottle was made with `wine` (id@version).
    @discardableResult
    func addGame(_ title: String, runner: RunnerRequirement, bottleWine: String, stayOn: String? = nil) throws -> Game {
        var bottle = Bottle(id: title.lowercased().replacingOccurrences(of: " ", with: "-"), name: title, wine: bottleWine, createdAt: Date())
        if let stayOn { bottle.stayOn = Bottle.StayOn(wine: stayOn) }
        try FileManager.default.createDirectory(at: engine.bottles.prefix(of: bottle), withIntermediateDirectories: true)
        try engine.bottles.save(bottle)
        let game = Game(id: bottle.id, title: title, bottleID: bottle.id, recipe: recipe(runner))
        try engine.library.upsert(game)
        return game
    }

    func testAGameWhoseWineWasRemovedGetsItBack() throws {
        // Guild Wars' bottle was made with Wine Staging; it was removed, and only Sikarugir is left.
        try addWine("sikarugir", "10.0_8", family: "sikarugir")
        let game = try addGame("Guild Wars", runner: RunnerRequirement(family: "winehq", minVersion: "11.0"), bottleWine: "wine-staging@11.20")
        try addGame("Guild Wars 2", runner: RunnerRequirement(family: "winehq", minVersion: "11.0"), bottleWine: "wine-staging@11.21")
        guard case .download(let source, let version)? = state(engine.componentPlan(for: game), .wine) else {
            return XCTFail("The game's Wine family is downloaded, though another Wine is installed")
        }
        XCTAssertEqual("\(source.tag)@\(version.version)", "wine-staging@11.21", "The build the bottle was made with, at its version or newer")

        let needs = engine.libraryNeeds()
        XCTAssertEqual(needs.map(\.id), ["wine-staging@11.21"], "One download for both games")
        XCTAssertEqual(needs.first?.gameNames, "Guild Wars and Guild Wars 2")

        // Once it's installed, nothing is needed.
        try addWine("wine-staging", "11.21", family: "winehq")
        XCTAssertEqual(state(engine.componentPlan(for: game), .wine), .installed("wine-staging 11.21"))
        XCTAssertTrue(engine.libraryNeeds().isEmpty)
    }

    func testAGameThatStaysOnABuildGetsThatBuild() throws {
        let game = try addGame("Steam", runner: RunnerRequirement(family: "sikarugir"), bottleWine: "sikarugir@10.0_8", stayOn: "sikarugir@10.0_8")
        guard case .download(_, let version)? = state(engine.componentPlan(for: game), .wine) else { return XCTFail() }
        XCTAssertEqual(version.version, "10.0_8")
        // A bottle made with a newer version than any listed can't be put back by download.
        let newer = try addGame("Newer", runner: RunnerRequirement(family: "winehq"), bottleWine: "wine-staging@12.5")
        XCTAssertEqual(engine.componentPlan(for: newer).problems.count, 1)
        XCTAssertEqual(engine.libraryNeeds().filter { $0.need.download == nil }.first?.games.map(\.title), ["Newer"], "Listed after the downloads, with its reason")
    }

    // MARK: Installing listed versions

    /// A .tar.gz of `files` (path → contents), its SHA-256.
    func archive(_ files: [String: String]) throws -> (Data, String) {
        let folder = root.appendingPathComponent("archive-\(UUID().uuidString)")
        for (path, contents) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
        let output = root.appendingPathComponent("out-\(UUID().uuidString).tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", output.path, "-C", folder.path, "."]
        try tar.run()
        tar.waitUntilExit()
        let data = try Data(contentsOf: output)
        return (data, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    func testInstallsAGraphicsLayerAndWinetricksFromTheirListedVersions() async throws {
        let (layer, layerSHA) = try archive(["dxvk-macOS-async-v2.0-1-builtin/x86_64-windows/d3d11.dll": "dll",
                                             "dxvk-macOS-async-v2.0-1-builtin/i386-windows/d3d11.dll": "dll"])
        let (tricks, tricksSHA) = try archive(["winetricks-20260125/src/winetricks": "#!/bin/sh\necho winetricks\n"])
        FakeSourceServer.responses["/Gcenx/DXVK-macOS/releases/download/v2.0-1/layer.tar.gz"] = layer
        FakeSourceServer.responses["/Winetricks/winetricks/archive/refs/tags/20260125.tar.gz"] = tricks
        let sources = ComponentSources.builtIn.map { source -> ComponentSource in
            var copy = source
            if source.tag == "dxvk-macos" {
                copy.versions = [.init(version: "2.0-1", url: "https://github.com/Gcenx/DXVK-macOS/releases/download/v2.0-1/layer.tar.gz", sha256: layerSHA)]
            } else if source.tag == "winetricks" {
                copy.versions = [.init(version: "20260125", url: "https://github.com/Winetricks/winetricks/archive/refs/tags/20260125.tar.gz", sha256: tricksSHA)]
            }
            return copy
        }
        _ = try engine.saveCatalogue(JSONEncoder().encode(ComponentCatalogue(components: sources)))
        try addWine("wine-staging", "11.21", family: "winehq")
        let plan = engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq"), graphics: .dxvk, winetricks: ["vcrun2022"]))
        XCTAssertEqual(plan.downloads.map(\.kind), [.graphics, .winetricks])

        let setup = EnvironmentSetup(engine: engine, session: FakeSourceServer.session())
        let results = try await setup.installDownloads(of: plan)
        XCTAssertEqual(results.map(\.component.id), ["dxvk-macos@2.0-1", "winetricks@20260125"])
        let dxvk = try XCTUnwrap(engine.components.graphicsLayer(.dxvk))
        XCTAssertEqual(dxvk.manifest.placement, .wineLib)
        XCTAssertEqual(dxvk.manifest.sha256, layerSHA)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dxvk.directory.appendingPathComponent("lib/wine/x86_64-windows/d3d11.dll").path))
        let winetricks = try XCTUnwrap(engine.components.winetricks())
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: winetricks.directory.appendingPathComponent("winetricks").path))
        XCTAssertTrue(engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq"), graphics: .dxvk, winetricks: ["vcrun2022"])).isReady)
        let newestTricks = try await setup.latestWinetricksVersion()
        XCTAssertEqual(newestTricks, "20260125", "From the catalogue, not GitHub")

        // A download that doesn't match its checksum is refused and nothing is installed.
        FakeSourceServer.responses["/Gcenx/DXVK-macOS/releases/download/v2.0-1/layer.tar.gz"] = Data("tampered".utf8)
        try engine.components.remove(dxvk)
        do {
            try await setup.installDownloads(of: engine.componentPlan(for: recipe(RunnerRequirement(family: "winehq"), graphics: .dxvk)))
            XCTFail("Installed a file that doesn't match its checksum")
        } catch {}
        XCTAssertNil(engine.components.graphicsLayer(.dxvk))
    }
}

extension ComponentNeed.State {
    var isInstalled: Bool { if case .installed = self { return true } else { return false } }
}
