import XCTest
@testable import DistillerCore

/// Launcher stages and the recipes that use them (schema 5), with the examples from
/// distiller-recipes (`stages/`, `recipes/example-launcher-game/`).
final class StagedRecipeTests: XCTestCase {
    func fixtureStage(_ name: String) throws -> Stage {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "yaml", subdirectory: "Fixtures/stages"))
        return try StagedRecipe.decodeStage(yaml: String(contentsOf: url, encoding: .utf8))
    }

    func fixtures() throws -> (recipe: Recipe, bottle: Stage, launch: Stage, stages: [String: Stage]) {
        let bottle = try fixtureStage("example-launcher")
        let launch = try fixtureStage("example-game-launcher")
        return (try loadFixtureRecipe("staged"), bottle, launch, [bottle.ref: bottle, launch.ref: launch])
    }

    func testReadsTheRepositorysExamples() throws {
        let (recipe, bottle, launch, stages) = try fixtures()
        XCTAssertEqual(bottle.kind, .bottle)
        XCTAssertEqual(launch.kind, .launch)
        XCTAssertTrue(recipe.isStaged)
        XCTAssertEqual(recipe.schema, 5)
        XCTAssertEqual(recipe.stack, .inherited, "A shared staged recipe has no stack of its own")
        XCTAssertEqual(recipe.launch?.program, "bin/Game.exe")
        XCTAssertEqual(ConfigurationID.make(recipe, stages: stages), recipe.id, "The same ID the repository made")
        XCTAssertNoThrow(try StagedRecipe.check(recipe, stages: stages))
    }

    func testTheLibraryFormHasTheBottleStagesSettingsAndSharesBack() throws {
        let (recipe, bottle, _, stages) = try fixtures()
        let resolved = try StagedRecipe.resolved(recipe, stages: stages)
        XCTAssertEqual(resolved.stack, bottle.stack)
        XCTAssertEqual(resolved.prefix?.windows, "win10")
        XCTAssertEqual(resolved.launch?.exe, bottle.launch?.exe, "It starts through the launcher")
        XCTAssertEqual(ConfigurationID.make(resolved), recipe.id)
        XCTAssertNoThrow(try RecipeLoader.validate(resolved))
        let shared = StagedRecipe.shared(resolved)
        XCTAssertEqual(shared, recipe)
        let yaml = try RecipeLoader.encode(shared)
        XCTAssertFalse(yaml.contains("stack:"))
        XCTAssertFalse(yaml.contains("exe:"))
        XCTAssertEqual(try RecipeLoader.decode(yaml: yaml), recipe)
    }

    func testLaunchArgumentsAndEnvironmentFollowTheChain() throws {
        var (recipe, _, _, stages) = try fixtures()
        XCTAssertEqual(StagedRecipe.launchArguments(recipe, stages: stages), ["-launch", "123450", "--skip-launcher", "-dx11"])
        recipe.stages?[1].with = nil
        XCTAssertEqual(StagedRecipe.launchArguments(recipe, stages: stages), ["-launch", "123450", "-dx11"], "Not skipped: the game's launcher starts it")
        XCTAssertEqual(StagedRecipe.environment(recipe, stages: stages), ["MTL_HUD_ENABLED": "0"])
    }

    func testTheChainMustHoldTogether() throws {
        let (recipe, bottle, launch, stages) = try fixtures()
        var reversed = recipe
        reversed.stages?.reverse()
        XCTAssertThrowsError(try StagedRecipe.check(reversed, stages: stages))
        var wrongID = recipe
        wrongID.stages?[0].with = StageUse.Inputs(id: "not-a-number")
        XCTAssertThrowsError(try StagedRecipe.check(wrongID, stages: stages))
        var missing = recipe
        missing.stages?[0].uses = "example-launcher/example-launcher-00000000"
        XCTAssertThrowsError(try StagedRecipe.check(missing, stages: stages))
        var unskippable = launch
        unskippable.skipArgs = nil
        unskippable = try unskippable.identified()
        var skips = recipe
        skips.stages?[1].uses = unskippable.ref
        XCTAssertThrowsError(try StagedRecipe.check(skips, stages: [bottle.ref: bottle, unskippable.ref: unskippable]))
    }

    func testStageIDsAreTheirContent() throws {
        var (_, bottle, _, _) = try fixtures()
        XCTAssertTrue(StageID.isCurrent(bottle))
        bottle.name = "Another name"
        bottle.notes = "Notes"
        XCTAssertTrue(StageID.isCurrent(bottle), "Descriptions aren't part of the ID")
        bottle.prefix?.windows = "win11"
        XCTAssertFalse(StageID.isCurrent(bottle))
        XCTAssertThrowsError(try StagedRecipe.validate(bottle))
        XCTAssertNoThrow(try StagedRecipe.validate(bottle.identified()))
    }

    func testRejectsStagesThatOverstepTheirKind() throws {
        var (_, bottle, launch, _) = try fixtures()
        var withProgram = bottle
        withProgram.program = "x.exe"
        XCTAssertThrowsError(try StagedRecipe.validate(withProgram.identified()))
        var withStack = launch
        withStack.stack = bottle.stack
        XCTAssertThrowsError(try StagedRecipe.validate(withStack.identified()))
        for program in ["C:\\Games\\x.exe", "/etc/x", "../x.exe", "a/../../x.exe", "~/x"] {
            launch.program = program
            XCTAssertThrowsError(try StagedRecipe.validate(launch.identified()), program)
        }
        var unsafe = bottle
        unsafe.env = ["DYLD_INSERT_LIBRARIES": "x"]
        XCTAssertThrowsError(try StagedRecipe.validate(unsafe.identified()))
        var noID = bottle
        noID.games?.launch = ["-launch"]
        XCTAssertThrowsError(try StagedRecipe.validate(noID.identified()))
    }

    func testRecipesWithoutStagesNeedTheirOwnStack() throws {
        let yaml = try sampleYAML(replacing: "stack:", with: "unused:")
        XCTAssertThrowsError(try RecipeLoader.decode(yaml: yaml))
        var recipe = try loadFixtureRecipe("d3dmetal")
        recipe.launch?.program = "Game.exe"
        XCTAssertThrowsError(try RecipeLoader.validate(recipe), "program is for staged recipes")
        XCTAssertEqual(recipe.sharedSchemaVersion, 4)
    }

    func testTheStoreKeepsStages() throws {
        let (recipe, bottle, launch, _) = try fixtures()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StageStore(root: root)
        try store.save(bottle)
        try store.save(launch)
        XCTAssertEqual(store.stage(bottle.ref), bottle)
        XCTAssertEqual(Set(store.stages(for: recipe).keys), [bottle.ref, launch.ref])
        XCTAssertEqual(store.all().map(\.ref), [launch.ref, bottle.ref].sorted())
        var changed = bottle
        changed.prefix?.windows = "win11"
        XCTAssertThrowsError(try store.save(changed), "A changed stage keeps its old ID only by mistake")
    }
}
