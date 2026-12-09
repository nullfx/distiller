import Foundation
import XCTest
@testable import DistillerCore

/// Choosing which build of a graphics layer a game uses: a particular version, or the one
/// included with its Wine build (`BundledGraphics`), from a trial or the game's Versions.
final class GraphicsBuildTests: XCTestCase {
    var root: URL!
    var engine: DistillerEngine!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-builds-\(UUID().uuidString)")
        engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        engine.bottles.deletesToTrash = false
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// What a Wine build's `d3d11.dll` holds, for detection.
    enum D3D11 { case wine, dxmt, dxvk }

    @discardableResult
    func add(_ id: String, _ version: String, kind: ComponentKind, family: String? = nil, provides: GraphicsBackend? = nil,
             d3d11: D3D11? = nil, winemetalSO: Bool = false) throws -> InstalledComponent {
        let manifest = ComponentManifest(id: id, kind: kind, version: version, displayName: "\(id) \(version)", arch: .x86_64, family: family,
                                         provides: provides, placement: provides == nil ? nil : .wineLib)
        let directory = engine.components.directory(for: manifest)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let lib = directory.appendingPathComponent("lib/wine", isDirectory: true)
        if let d3d11 {
            try fileManager.createDirectory(at: lib.appendingPathComponent("x86_64-windows"), withIntermediateDirectories: true)
            // Placeholder bytes shaped like the import names each kind of d3d11.dll carries.
            let marker = switch d3d11 { case .wine: "MZ\0wined3d.dll\0dxgi.dll"; case .dxmt: "MZ\0winemetal.dll\0dxgi.dll"; case .dxvk: "MZ\0DXVK: v1.10\0" }
            try Data(marker.utf8).write(to: lib.appendingPathComponent("x86_64-windows/d3d11.dll"))
        }
        if winemetalSO {
            try fileManager.createDirectory(at: lib.appendingPathComponent("x86_64-unix"), withIntermediateDirectories: true)
            try Data("placeholder".utf8).write(to: lib.appendingPathComponent("x86_64-unix/winemetal.so"))
        }
        try engine.components.writeManifest(manifest, in: directory)
        return InstalledComponent(manifest: manifest, directory: directory)
    }

    func game(family: String = "winehq", wine: String = "wine-staging@11.21", graphics: GraphicsBackend = .dxvk) throws -> Game {
        let bottle = Bottle(id: "guild-wars", name: "guild-wars", wine: wine, createdAt: Date())
        try FileManager.default.createDirectory(at: engine.bottles.prefix(of: bottle), withIntermediateDirectories: true)
        try engine.bottles.save(bottle)
        let recipe = Recipe(id: "gw", game: GameInfo(title: "Guild Wars", slug: "guild-wars"),
                            stack: StackSpec(runner: RunnerRequirement(family: family), graphics: graphics),
                            launch: LaunchSpec(exe: #"C:\Games\Guild Wars\Gw.exe"#))
        let game = Game(id: "guild-wars", title: "Guild Wars", bottleID: bottle.id, recipe: recipe)
        try engine.library.upsert(game)
        return game
    }

    func testDetectsTheLayersAWineBuildIncludes() throws {
        XCTAssertEqual(BundledGraphics.backends(in: try add("plain", "1", kind: .wine, d3d11: .wine, winemetalSO: true)), [],
                       "Wine's own d3d11 (WineD3D), even with a winemetal library about")
        XCTAssertEqual(BundledGraphics.backends(in: try add("with-dxmt", "1", kind: .wine, d3d11: .dxmt, winemetalSO: true)), [.dxmt])
        XCTAssertEqual(BundledGraphics.backends(in: try add("half-dxmt", "1", kind: .wine, d3d11: .dxmt)), [],
                       "DXMT's d3d11 can't run without its Unix side")
        XCTAssertEqual(BundledGraphics.backends(in: try add("with-dxvk", "1", kind: .wine, d3d11: .dxvk)), [.dxvk])
        XCTAssertEqual(BundledGraphics.backends(in: try add("dxmt", "0.80", kind: .graphics, provides: .dxmt, d3d11: .dxmt, winemetalSO: true)), [],
                       "Only Wine builds include layers")

        let wine = try add("engine", "10.0_8", kind: .wine, d3d11: .dxmt, winemetalSO: true)
        let layer = try XCTUnwrap(BundledGraphics.layer(.dxmt, in: wine))
        XCTAssertTrue(BundledGraphics.isBundled(layer))
        XCTAssertEqual(layer.id, "bundled-dxmt-engine@10.0_8")
        XCTAssertEqual(layer.directory, wine.directory, "Its files are the Wine build's own")
        XCTAssertEqual(layer.manifest.dllsAlsoInPrefix, ["winemetal.dll"], "Still copied into the bottle, like DXMT's own")
        XCTAssertNil(BundledGraphics.layer(.dxvk, in: wine))
    }

    func testATrialCanPlayAnotherVersion() async throws {
        try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        try add("dxvk-macos", "1.10.1", kind: .graphics, provides: .dxvk)
        try add("dxvk-macos", "1.10.3", kind: .graphics, provides: .dxvk)
        var game = try game()
        // The game's bottle stays on 1.10.3; a trial's own choice still wins.
        try engine.setStayOn(.graphics, engine.components.component(withID: "dxvk-macos@1.10.3"), for: game)
        game = try engine.library.game(id: game.id)

        let wine = try XCTUnwrap(engine.trialWines().first { $0.id == "wine-staging@11.21" })
        let builds = engine.trialGraphicsBuilds(.dxvk, wine: wine)
        XCTAssertNil(builds.first?.build, "The latest version comes first")
        XCTAssertTrue(builds.first?.displayName.hasPrefix("Latest version (") == true)
        XCTAssertTrue(builds.contains { $0.build == "1.10.1" && $0.isInstalled && $0.displayName == "Stay on dxvk-macos 1.10.1" })
        XCTAssertEqual(engine.trialIncludedLayer(.dxvk, wine: wine), .none(wine: "wine-staging 11.21"))
        XCTAssertNil(engine.trialIncludedLayer(.wined3d, wine: wine))
        XCTAssertFalse(builds.contains { $0.build == BundledGraphics.build }, "This Wine includes no DXVK")
        XCTAssertEqual(engine.trialGraphicsBuilds(.wined3d, wine: wine), [], "WineD3D is part of Wine")

        let trial = try await engine.createTrial(for: game, wine: wine, graphics: .dxvk, graphicsBuild: "1.10.1")
        XCTAssertEqual(trial.method, .sameBottle)
        XCTAssertEqual(trial.label, "wine-staging 11.21 + \(GraphicsBackend.dxvk.displayName) 1.10.1")
        XCTAssertEqual(try engine.selectStack(for: engine.trialGame(game, trial)).graphics?.id, "dxvk-macos@1.10.1")
        XCTAssertEqual(try engine.selectStack(for: game).graphics?.id, "dxvk-macos@1.10.3", "The game itself is untouched")

        let used = try engine.useTrial(game, trial)
        XCTAssertEqual(used.overrides?.graphicsBuild, "1.10.1", "The build stays the game's choice on this Mac")
        XCTAssertEqual(try engine.selectStack(for: used).graphics?.id, "dxvk-macos@1.10.1")
        XCTAssertNil(used.recipe.stack.graphicsVersion, "Not written into the recipe")
    }

    func testATrialCanUseTheLayerItsWineIncludes() async throws {
        try add("engine", "10.0_8", kind: .wine, family: "sikarugir", d3d11: .dxmt, winemetalSO: true)
        try add("dxmt", "0.80", kind: .graphics, provides: .dxmt)
        let game = try game(family: "sikarugir", wine: "engine@10.0_8", graphics: .dxmt)
        let wine = try XCTUnwrap(engine.trialWines().first { $0.id == "engine@10.0_8" })
        XCTAssertEqual(engine.trialGraphicsBuilds(.dxmt, wine: wine).last?.build, BundledGraphics.build)
        XCTAssertEqual(engine.trialIncludedLayer(.dxmt, wine: wine), .included(wine: "engine 10.0_8"))

        let trial = try await engine.createTrial(for: game, wine: wine, graphics: .dxmt, graphicsBuild: BundledGraphics.build)
        XCTAssertTrue(trial.label.hasSuffix("(included with the Wine)"))
        let stack = try engine.selectStack(for: engine.trialGame(game, trial))
        XCTAssertEqual(stack.wine.id, "engine@10.0_8", "Nothing merged: the Wine build as it is")
        XCTAssertNil(stack.wine.manifest.composedFrom)
        XCTAssertEqual(stack.graphics?.id, "bundled-dxmt-engine@10.0_8", "Recordings tell it apart from DXMT 0.80")
        XCTAssertEqual(try engine.selectStack(for: game).graphics?.id, "dxmt@0.80")
    }

    func testAWineWithoutTheLayerCantBeAskedForIt() async throws {
        try add("wine-staging", "11.21", kind: .wine, family: "winehq", d3d11: .wine)
        let game = try game()
        let wine = try XCTUnwrap(engine.trialWines().first { $0.id == "wine-staging@11.21" })
        do {
            _ = try await engine.createTrial(for: game, wine: wine, graphics: .dxvk, graphicsBuild: BundledGraphics.build)
            XCTFail("It includes no DXVK")
        } catch {}
        XCTAssertNil(try engine.library.game(id: game.id).trials)

        var chosen = game
        chosen.overrides = LocalOverrides(graphicsBuild: BundledGraphics.build)
        XCTAssertThrowsError(try engine.selectStack(for: chosen), "A launch never falls back silently")
    }

    func testVersionsOfferTheWinesOwnLayer() throws {
        try add("engine", "10.0_8", kind: .wine, family: "sikarugir", d3d11: .dxmt, winemetalSO: true)
        try add("dxmt", "0.74", kind: .graphics, provides: .dxmt)
        try add("dxmt", "0.80", kind: .graphics, provides: .dxmt)
        let game = try game(family: "sikarugir", wine: "engine@10.0_8", graphics: .dxmt)

        let choice = try XCTUnwrap(engine.versions(for: game).graphics)
        XCTAssertEqual(choice.options.map(\.id), ["dxmt@0.80", "dxmt@0.74", "bundled-dxmt-engine@10.0_8"])
        XCTAssertNil(choice.stayOn)

        let bundled = try XCTUnwrap(choice.options.last)
        try engine.setStayOn(.graphics, bundled, for: game)
        var updated = try engine.library.game(id: game.id)
        XCTAssertEqual(updated.overrides?.graphicsBuild, BundledGraphics.build)
        XCTAssertNil(try engine.bottles.bottle(id: game.bottleID).stayOn?.graphics, "Kept with the game, not as a stay-on version")
        XCTAssertEqual(try engine.versions(for: updated).graphics?.stayOn, bundled.id)
        XCTAssertEqual(try engine.versions(for: updated).graphics?.current?.id, bundled.id)

        try engine.setStayOn(.graphics, engine.components.component(withID: "dxmt@0.74"), for: updated)
        updated = try engine.library.game(id: game.id)
        XCTAssertNil(updated.overrides, "Another choice clears it")
        XCTAssertEqual(try engine.selectStack(for: updated).graphics?.id, "dxmt@0.74")
    }

    func testSwitchingBackRestoresTheBuildChoice() throws {
        try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        try add("sikarugir", "10.0_8", kind: .wine, family: "sikarugir")
        var game = try game()
        game.overrides = LocalOverrides(graphicsBuild: "1.10.1")
        let trialBottle = Bottle(id: "guild-wars-trial", name: "trial", wine: "sikarugir@10.0_8", createdAt: Date())
        try FileManager.default.createDirectory(at: engine.bottles.prefix(of: trialBottle), withIntermediateDirectories: true)
        try engine.bottles.save(trialBottle)
        let trial = GameTrial(id: "t1", bottleID: trialBottle.id, wine: "sikarugir@10.0_8", family: "sikarugir", graphics: .dxvk, method: .clone)
        game.trials = [trial]
        try engine.library.upsert(game)

        let used = try engine.useTrial(game, trial)
        XCTAssertNil(used.overrides?.graphicsBuild, "The trial used the usual version")
        let back = try engine.switchBack(used)
        XCTAssertEqual(back.overrides?.graphicsBuild, "1.10.1")
    }

    func testTheChoiceAppliesOnlyToALayer() {
        let recipe = Recipe(id: "gw", game: GameInfo(title: "Guild Wars", slug: "guild-wars"),
                            stack: StackSpec(runner: RunnerRequirement(family: "winehq"), graphics: .wined3d),
                            launch: LaunchSpec(exe: #"C:\Gw.exe"#))
        XCTAssertNil(RecipeResolver.resolve(recipe, for: Macs.m3Pro, overrides: LocalOverrides(graphicsBuild: "1.10.1")).graphicsBuild,
                     "WineD3D has no builds to choose")
        XCTAssertEqual(RecipeResolver.resolve(recipe, for: Macs.m3Pro, overrides: LocalOverrides(graphics: .dxvk, graphicsBuild: "1.10.1")).graphicsBuild, "1.10.1")

        let trial = GameTrial(id: "t", bottleID: "b", wine: "w@1", family: "winehq", graphics: .dxmt, graphicsBuild: "0.74", method: .sameBottle)
        let decoded = try? JSONDecoder().decode(GameTrial.self, from: JSONEncoder().encode(trial))
        XCTAssertEqual(decoded?.graphicsBuild, "0.74")
        let older = #"{"id":"t","bottle_id":"b","wine":"w@1","family":"winehq","graphics":"dxmt","method":"same_bottle","created_at":0}"#
        XCTAssertNil(try? JSONDecoder().decode(GameTrial.self, from: Data(older.utf8)).graphicsBuild, "Trials saved before still read")
    }
}
