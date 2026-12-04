import Foundation
import XCTest
@testable import DistillerCore

/// Trying other setups for a game (another Wine, another graphics layer) beside its own, then
/// using one or discarding it.
final class TrialTests: XCTestCase {
    var root: URL!
    var engine: DistillerEngine!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-trials-\(UUID().uuidString)")
        engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        engine.bottles.deletesToTrash = false
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func add(_ id: String, _ version: String, kind: ComponentKind, family: String? = nil, provides: GraphicsBackend? = nil) throws -> InstalledComponent {
        let manifest = ComponentManifest(id: id, kind: kind, version: version, displayName: "\(id) \(version)", arch: .x86_64, family: family,
                                         provides: provides, placement: provides == nil ? nil : .wineLib)
        let directory = engine.components.directory(for: manifest)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try engine.components.writeManifest(manifest, in: directory)
        return InstalledComponent(manifest: manifest, directory: directory)
    }

    func bottle(_ id: String, wine: String) throws -> Bottle {
        let bottle = Bottle(id: id, name: id, wine: wine, createdAt: Date())
        try FileManager.default.createDirectory(at: engine.bottles.prefix(of: bottle), withIntermediateDirectories: true)
        try engine.bottles.save(bottle)
        return bottle
    }

    func game() throws -> Game {
        let bottle = try bottle("guild-wars", wine: "wine-staging@11.21")
        let recipe = Recipe(id: "dxvk", game: GameInfo(title: "Guild Wars", slug: "guild-wars"),
                            stack: StackSpec(runner: RunnerRequirement(family: "winehq", minVersion: "11.0"), graphics: .wined3d),
                            launch: LaunchSpec(exe: #"C:\Games\Guild Wars\Gw.exe"#))
        let game = Game(id: "guild-wars", title: "Guild Wars", bottleID: bottle.id, recipe: recipe)
        try engine.library.upsert(game)
        return game
    }

    func testOffersInstalledAndPublishedWines() throws {
        try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        let wines = engine.trialWines()
        XCTAssertTrue(wines.contains { $0.id == "wine-staging@11.21" && $0.isInstalled })
        XCTAssertTrue(wines.contains { $0.id == "sikarugir@10.0_8" && !$0.isInstalled }, "Downloadable versions are offered too")
        XCTAssertFalse(wines.contains { $0.id == "sikarugir@11.0_1" }, "Not a version with a known problem")
        XCTAssertEqual(wines.filter { $0.id == "wine-staging@11.21" }.count, 1, "Installed and published aren't listed twice")
    }

    func testAGraphicsTrialUsesTheGamesOwnBottle() async throws {
        try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        try add("dxvk-macos", "1.10.3", kind: .graphics, provides: .dxvk)
        let game = try game()
        let wine = try XCTUnwrap(engine.trialWines().first { $0.id == "wine-staging@11.21" })
        let trial = try await engine.createTrial(for: game, wine: wine, graphics: .dxvk)
        XCTAssertEqual(trial.method, .sameBottle)
        XCTAssertEqual(trial.bottleID, game.bottleID)
        XCTAssertEqual(try engine.library.game(id: game.id).trials?.map(\.id), [trial.id])
        XCTAssertEqual(trial.label, "wine-staging 11.21 + \(GraphicsBackend.dxvk.displayName)")

        let played = engine.trialGame(game, trial)
        XCTAssertEqual(played.overrides?.graphics, .dxvk)
        XCTAssertEqual(played.recipe.stack.runner.source, "wine-staging")
        XCTAssertEqual(played.recipe.stack.runner.version, "11.21")
        XCTAssertEqual(try engine.selectStack(for: played).graphics?.manifest.id, "dxvk-macos")

        let used = try engine.useTrial(game, trial)
        XCTAssertEqual(used.recipe.stack.graphics, .dxvk, "The recipe now uses it")
        XCTAssertNil(used.rebuild, "Nothing to switch back from: same bottle")
        XCTAssertNil(used.trials)
    }

    func testUsingATrialInItsOwnBottleCanBeUndone() throws {
        try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        try add("sikarugir", "10.0_8", kind: .wine, family: "sikarugir")
        var game = try game()
        let trialBottle = try bottle("guild-wars-trial", wine: "sikarugir@10.0_8")
        let trial = GameTrial(id: "t1", bottleID: trialBottle.id, wine: "sikarugir@10.0_8", family: "sikarugir", graphics: .wined3d, method: .clone)
        game.trials = [trial]
        try engine.library.upsert(game)
        XCTAssertEqual(try engine.selectStack(for: engine.trialGame(game, trial)).wine.id, "sikarugir@10.0_8",
                       "A trial plays with its own Wine, though the recipe names another family")

        let used = try engine.useTrial(game, trial)
        XCTAssertEqual(used.bottleID, trialBottle.id)
        XCTAssertEqual(used.recipe.stack.runner.family, "sikarugir")
        XCTAssertEqual(used.rebuild?.previousBottleID, "guild-wars")
        XCTAssertThrowsError(try engine.useTrial(used, trial), "One change at a time")

        let back = try engine.switchBack(used)
        XCTAssertEqual(back.bottleID, "guild-wars")
        XCTAssertEqual(back.recipe.stack.runner, RunnerRequirement(family: "winehq", minVersion: "11.0"), "The recipe as it was")
        XCTAssertNil(try? engine.bottles.bottle(id: trialBottle.id), "The trial's bottle goes")
    }

    func testDiscardingATrialRemovesItsBottle() throws {
        var game = try game()
        let trialBottle = try bottle("guild-wars-trial", wine: "sikarugir@10.0_8")
        let own = GameTrial(id: "t1", bottleID: trialBottle.id, wine: "sikarugir@10.0_8", family: "sikarugir", graphics: .wined3d, method: .clone)
        let shared = GameTrial(id: "t2", bottleID: game.bottleID, wine: "wine-staging@11.21", family: "winehq", graphics: .dxvk, method: .sameBottle)
        game.trials = [own, shared]
        try engine.library.upsert(game)
        try engine.discardTrial(game, shared)
        XCTAssertNotNil(try? engine.bottles.bottle(id: game.bottleID), "The game's own bottle stays")
        let left = try engine.discardTrial(game, own)
        XCTAssertNil(try? engine.bottles.bottle(id: trialBottle.id))
        XCTAssertNil(left.trials)
    }

    func testLaunchersDontHaveTrialsYet() async throws {
        let wine = try add("sikarugir", "10.0_8", kind: .wine, family: "sikarugir")
        let bottle = try bottle("steam", wine: wine.id)
        let steam = Game(id: "steam", title: "Steam", bottleID: bottle.id,
                         recipe: Recipe(id: "steam", game: GameInfo(title: "Steam", slug: "steam"),
                                        stack: StackSpec(runner: RunnerRequirement(family: "sikarugir"), graphics: .wined3d),
                                        launch: LaunchSpec(exe: SteamLibrary.clientPath)))
        let choice = try XCTUnwrap(engine.trialWines().first { $0.id == wine.id })
        do {
            try await engine.createTrial(for: steam, wine: choice, graphics: .wined3d)
            XCTFail("Made a trial of a launcher")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("launchers"), error.localizedDescription)
        }
    }
}
