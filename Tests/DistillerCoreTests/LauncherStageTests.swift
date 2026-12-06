import XCTest
@testable import DistillerCore

/// A launcher's bottle as a bottle stage, its games as staged recipes, and installing a staged
/// recipe through the launcher that runs as its bottle stage says.
final class LauncherStageTests: XCTestCase {
    var root: URL!
    var engine: DistillerEngine!
    var steamFolder: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-stages-\(UUID().uuidString)")
        engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        let bottle = Bottle(id: "steam", name: "Steam", wine: "sikarugir@10.0_8", createdAt: Date())
        steamFolder = engine.bottles.prefix(of: bottle).appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        try FileManager.default.createDirectory(at: steamFolder.appendingPathComponent("steamapps"), withIntermediateDirectories: true)
        try engine.bottles.save(bottle)
        try Data("MZ".utf8).write(to: steamFolder.appendingPathComponent("steam.exe"))
        let steam = Recipe(id: "steam", game: GameInfo(title: "Steam", slug: "steam", installer: PublicInstaller(url: "https://cdn.example.com/SteamSetup.exe", updates: true)),
                           stack: StackSpec(runner: RunnerRequirement(family: "sikarugir", source: "sikarugir", version: "10.0_8"), graphics: .dxvk),
                           prefix: PrefixSpec(windows: "win10", winetricks: ["corefonts"]),
                           env: ["DXVK_ASYNC": "1"],
                           launch: LaunchSpec(exe: SteamLibrary.clientPath))
        try engine.library.upsert(Game(id: "steam", title: "Steam", bottleID: bottle.id, recipe: steam))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func installGame(_ appID: String, name: String, folder: String, program: String) throws {
        let dir = steamFolder.appendingPathComponent("steamapps/common/\(folder)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent((program as NSString).deletingLastPathComponent), withIntermediateDirectories: true)
        try Data(count: 4096).write(to: dir.appendingPathComponent(program))
        let manifest = """
        "AppState"
        {
        \t"appid"\t\t"\(appID)"
        \t"name"\t\t"\(name)"
        \t"StateFlags"\t\t"4"
        \t"installdir"\t\t"\(folder)"
        }
        """
        try manifest.write(to: steamFolder.appendingPathComponent("steamapps/appmanifest_\(appID).acf"), atomically: true, encoding: .utf8)
    }

    func testALaunchersBottleIsABottleStage() throws {
        let steam = try engine.library.game(id: "steam")
        let stage = try engine.bottleStage(for: steam)
        XCTAssertEqual(stage.kind, .bottle)
        XCTAssertEqual(stage.launcher.slug, "steam")
        XCTAssertEqual(stage.stack, steam.recipe.stack)
        XCTAssertEqual(stage.games?.launch, ["-applaunch", "{id}"])
        XCTAssertNoThrow(try StagedRecipe.validate(stage))
        XCTAssertEqual(try engine.bottleStage(for: steam).id, stage.id, "The same setup, the same stage")

        // Another setup is another stage (another Steam profile).
        var dxmt = steam
        dxmt.recipe.stack.graphics = .dxmt
        XCTAssertNotEqual(try engine.bottleStage(for: dxmt).id, stage.id)

        // Its launcher recipe sets up the same bottle stage again.
        let launcherRecipe = try stage.launcherRecipe()
        var rebuilt = steam
        rebuilt.recipe = launcherRecipe
        XCTAssertEqual(try engine.bottleStage(for: rebuilt).id, stage.id)
    }

    func testALauncherGameIsAStagedRecipe() throws {
        try installGame("1086940", name: "Baldur's Gate 3", folder: "Baldurs Gate 3", program: "bin/bg3.exe")
        engine.syncLauncherGames()
        var game = try XCTUnwrap(engine.library.load().first { $0.launchedBy?.gameID == "1086940" })
        game.recipe.launch?.args = ["-applaunch", "1086940", "--skip-launcher"]
        game.recipe.env = (game.recipe.env ?? [:]).merging(["DXVK_HUD": "fps"]) { _, new in new }
        try engine.library.upsert(game)

        let (recipe, stages) = try engine.stagedRecipe(for: game)
        let bottle = try engine.bottleStage(for: try engine.library.game(id: "steam"))
        XCTAssertEqual(recipe.stages, [StageUse(uses: bottle.ref, with: StageUse.Inputs(id: "1086940"))])
        XCTAssertEqual(recipe.schema, 5)
        XCTAssertEqual(recipe.stack, .inherited)
        XCTAssertNil(recipe.prefix)
        XCTAssertEqual(recipe.launch?.args, ["--skip-launcher"], "Only the player's own options")
        XCTAssertEqual(recipe.env, ["DXVK_HUD": "fps"], "Only its own environment, not Steam's")
        XCTAssertEqual(recipe.launch?.program, "bin/bg3.exe")
        XCTAssertEqual(recipe.id, ConfigurationID.make(recipe, stages: stages))
        XCTAssertTrue(recipe.id.hasPrefix("baldur-s-gate-3-") || recipe.id.hasPrefix("baldurs-gate-3-"), recipe.id)
        XCTAssertNoThrow(try RecipeLoader.decode(yaml: RecipeLoader.encode(recipe)))
    }

    func testInstallingAStagedRecipeGoesThroughTheMatchingLauncher() throws {
        let steam = try engine.library.game(id: "steam")
        let bottle = try engine.bottleStage(for: steam)
        var recipe = Recipe(schema: 5, id: "x", game: GameInfo(title: "Portal 2", slug: "portal-2"),
                            stages: [StageUse(uses: bottle.ref, with: StageUse.Inputs(id: "620"))],
                            stack: .inherited, env: ["DXVK_HUD": "fps"], launch: LaunchSpec(exe: "", args: ["-novid"], program: "portal2.exe"))
        recipe.id = ConfigurationID.make(recipe, stages: [bottle.ref: bottle])

        // Another Steam setup isn't in the library: set it up first.
        var other = bottle
        other.stack?.graphics = .d3dmetal
        other = try other.identified()
        var elsewhere = recipe
        elsewhere.stages = [StageUse(uses: other.ref, with: StageUse.Inputs(id: "620"))]
        guard case .needsLauncher(let needed) = try engine.installStagedRecipe(elsewhere, stages: [other.ref: other], request: { _, _, _ in XCTFail("Asked the wrong Steam") }) else {
            return XCTFail("Should need another Steam")
        }
        XCTAssertEqual(needed.ref, other.ref)
        XCTAssertEqual(try needed.launcherRecipe().stack.graphics, .d3dmetal)

        // The library's Steam runs as the stage says: Steam is asked to install the game.
        var asked: [[String]] = []
        let result = try engine.installStagedRecipe(recipe, stages: [bottle.ref: bottle]) { launcher, program, arguments in
            XCTAssertEqual(launcher.id, "steam")
            XCTAssertEqual(program, SteamLibrary.clientPath)
            asked.append(arguments)
        }
        XCTAssertEqual(asked, [["steam://install/620"]])
        guard case .requested = result else { return XCTFail("\(result)") }
        XCTAssertEqual(try engine.library.game(id: "steam").stage, bottle.ref, "Steam's entry remembers its stage")
        XCTAssertNotNil(engine.stageStore.stage(bottle.ref))

        // Steam finishes: the entry has the recipe's options and stages.
        try installGame("620", name: "Portal 2", folder: "Portal 2", program: "portal2.exe")
        engine.syncLauncherGames()
        let entry = try XCTUnwrap(engine.library.load().first { $0.launchedBy?.gameID == "620" })
        XCTAssertEqual(entry.recipe.launch?.args, ["-applaunch", "620", "-novid"])
        XCTAssertEqual(entry.recipe.stages, recipe.stages)
        XCTAssertEqual(entry.recipe.env?["DXVK_HUD"], "fps")
        XCTAssertEqual(entry.recipe.env?["DXVK_ASYNC"], "1", "Steam's environment too")
        XCTAssertEqual(entry.recipe.stack, steam.recipe.stack)
        // Shared again, it's the same configuration.
        XCTAssertEqual(try engine.stagedRecipe(for: entry).recipe.id, recipe.id)
    }

    func testAGamesOwnLauncherIsALaunchStage() async throws {
        try installGame("1086940", name: "Baldur's Gate 3", folder: "Baldurs Gate 3", program: "bin/bg3.exe")
        engine.syncLauncherGames()
        var game = try XCTUnwrap(engine.library.load().first { $0.launchedBy?.gameID == "1086940" })
        game.recipe.launch?.args = ["-applaunch", "1086940", "-dx11"]
        try engine.library.upsert(game)
        let larian = try Stage(kind: .launch, launcher: Stage.Launcher(title: "Larian Launcher", slug: "larian-launcher"),
                               program: "Launcher/LariLauncher.exe", skipArgs: ["--skip-launcher"]).identified()

        game = try engine.setLaunchStages([(larian, true)], for: game)
        XCTAssertEqual(game.recipe.launch?.args, ["-applaunch", "1086940", "--skip-launcher", "-dx11"], "Steam's, then the skip, then the player's")
        XCTAssertEqual(game.recipe.stages?.count, 2)
        XCTAssertEqual(engine.launchStages(of: game).options, ["-dx11"])

        let (shared, stages) = try engine.stagedRecipe(for: game)
        XCTAssertEqual(shared.stages?.map(\.uses), [shared.stages![0].uses, larian.ref])
        XCTAssertEqual(shared.stages?[1].with?.skip, true)
        XCTAssertEqual(shared.launch?.args, ["-dx11"], "Only the player's own")
        XCTAssertEqual(StagedRecipe.launchArguments(shared, stages: stages), ["-applaunch", "1086940", "--skip-launcher", "-dx11"])

        // Saving the player's options in the workshop keeps the launcher's part.
        var edited = game.recipe
        edited.launch?.args = ["-dx12"]
        let saved = try await engine.updateRecipe(edited, for: game)
        XCTAssertEqual(saved.recipe.launch?.args, ["-applaunch", "1086940", "--skip-launcher", "-dx12"])

        // Not skipped, and then without it.
        game = try engine.setLaunchStages([(larian, false)], for: saved)
        XCTAssertEqual(game.recipe.launch?.args, ["-applaunch", "1086940", "-dx12"])
        game = try engine.setLaunchStages([], for: game)
        XCTAssertNil(game.recipe.stages)
        XCTAssertNotEqual(try engine.stagedRecipe(for: game).recipe.id, shared.id, "Another chain, another configuration")
    }
}
