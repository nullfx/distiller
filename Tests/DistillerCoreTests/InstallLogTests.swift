import XCTest
@testable import DistillerCore
@testable import DistillerCommunity

/// What a bottle's install log proves (`InstallLog`), and a launcher game's check from it.
final class InstallLogTests: XCTestCase {
    func publicRecipe() -> Recipe {
        Recipe(id: "steam", game: GameInfo(title: "Steam", slug: "steam", installer: PublicInstaller(url: "https://cdn.example.com/SteamSetup.exe", updates: true)),
               stack: StackSpec(runner: RunnerRequirement(family: "sikarugir"), graphics: .dxvk),
               prefix: PrefixSpec(windows: "win10"),
               install: [.download(.init(url: "https://cdn.example.com/SteamSetup.exe", sha256: nil, signer: "Valve", to: "cache/SteamSetup.exe")),
                         .runWindows(.init(path: "cache/SteamSetup.exe", args: ["/S"]))],
               launch: LaunchSpec(exe: SteamLibrary.clientPath))
    }

    func testARecipeInstallFromItsPublicInstallerIsProven() {
        let recipe = publicRecipe()
        var log = InstallLog()
        log.events.append(InstallLog.Event(action: .installed, setup: InstallLog.setupFingerprint(recipe), publicInstaller: true))
        XCTAssertEqual(InstallLog.provenance(of: log, recipe: recipe), .recipe)

        var launch = recipe
        launch.launch?.args = ["-nofriendsui"]
        XCTAssertEqual(InstallLog.provenance(of: log, recipe: launch), .recipe, "How it starts isn't its setup")

        var changed = recipe
        changed.prefix?.windows = "win11"
        XCTAssertFalse(InstallLog.provenance(of: log, recipe: changed).isProven, "A changed setup the log doesn't vouch for")
        log.events.append(InstallLog.Event(action: .reconfigured, setup: InstallLog.setupFingerprint(changed), publicInstaller: true))
        XCTAssertEqual(InstallLog.provenance(of: log, recipe: changed), .recipe, "Re-applied from the recipe")

        log.events.append(InstallLog.Event(action: .ranProgram, program: "C:\\tools\\setup.exe"))
        XCTAssertFalse(InstallLog.provenance(of: log, recipe: changed).isProven, "Anything may have changed")
    }

    func testFilesOfThePlayersAreNeverProven() {
        var recipe = publicRecipe()
        recipe.install = [.userFolder(.init(id: "steam", prompt: "Choose Steam", to: "C:\\Program Files (x86)\\Steam"))]
        let log = InstallLog(events: [InstallLog.Event(action: .installed, setup: InstallLog.setupFingerprint(recipe), publicInstaller: InstallLog.isPublic(recipe))])
        XCTAssertFalse(InstallLog.isPublic(recipe))
        XCTAssertFalse(InstallLog.provenance(of: log, recipe: recipe).isProven)
        XCTAssertFalse(InstallLog.provenance(of: nil, recipe: recipe).isProven)
    }

    func testBottlesFromBeforeLogsAreInferredFromTheirRecipe() {
        XCTAssertEqual(InstallLog.provenance(of: nil, recipe: publicRecipe()), .inferred)
        XCTAssertEqual(InstallLog.provenance(of: nil, recipe: publicRecipe(), launcherGame: true), .launcher)
    }

    func testTheEngineLogsWhatItDoesAndWhatRuns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        let bottle = Bottle(id: "steam", name: "Steam", wine: "sikarugir@10.0_8", createdAt: Date())
        let steamFolder = engine.bottles.prefix(of: bottle).appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        try FileManager.default.createDirectory(at: steamFolder.appendingPathComponent("steamapps/common/Portal 2"), withIntermediateDirectories: true)
        try engine.bottles.save(bottle)
        try Data("MZ".utf8).write(to: steamFolder.appendingPathComponent("steam.exe"))
        var steam = Game(id: "steam", title: "Steam", bottleID: bottle.id, recipe: publicRecipe())
        steam.log(InstallLog.Event(action: .installed, setup: InstallLog.setupFingerprint(steam.recipe), publicInstaller: true))
        try engine.library.upsert(steam)
        try Data(count: 4096).write(to: steamFolder.appendingPathComponent("steamapps/common/Portal 2/portal2.exe"))
        try """
        "AppState"
        {
        \t"appid"\t\t"620"
        \t"name"\t\t"Portal 2"
        \t"StateFlags"\t\t"4"
        \t"installdir"\t\t"Portal 2"
        }
        """.write(to: steamFolder.appendingPathComponent("steamapps/appmanifest_620.acf"), atomically: true, encoding: .utf8)
        engine.syncLauncherGames()
        var portal = try XCTUnwrap(engine.library.load().first { $0.launchedBy?.gameID == "620" })
        XCTAssertEqual(portal.installLog?.events.map(\.action), [.installedByLauncher])

        var check = try engine.stagedCheck(for: portal)
        XCTAssertEqual(check.launcher, .recipe)
        XCTAssertEqual(check.game, .launcher)
        XCTAssertFalse(check.passes, "Not played yet")
        XCTAssertEqual(check.problems.count, 1)
        portal.lastPlayedAt = Date()
        try engine.library.upsert(portal)
        check = try engine.stagedCheck(for: portal)
        XCTAssertTrue(check.passes, "Everything a check would prove is in the logs")

        // Passing from the logs: a check result with its staged recipe, current until the recipe changes.
        let passed = try engine.passCheckFromInstallLog(for: portal)
        let result = try XCTUnwrap(passed.communityCheck)
        XCTAssertEqual(result.fromInstallLog, true)
        XCTAssertTrue(result.recipe.isStaged)
        XCTAssertTrue(CommunityCheck.isCurrent(passed))
        let stages = engine.stageStore.stages(for: result.recipe)
        XCTAssertEqual(stages.count, 1, "Its bottle stage is kept for submitting")
        XCTAssertEqual(try engine.library.game(id: "steam").stage, result.recipe.stages?.first?.uses)
        let issues = SubmissionPlan.stagedIssues(for: passed, recipe: result.recipe, stages: stages, check: check,
                                                 repository: CommunityRepository(owner: "nullfx", name: "distiller-recipes", oauthClientID: "x"))
        XCTAssertEqual(issues.filter { $0.severity == .error }.map(\.message), [])

        // A program run by hand in Steam's bottle: neither can be vouched for any more.
        _ = try? engine.run(program: "C:\\tools\\mod.exe", arguments: [], inBottle: bottle.id)
        check = try engine.stagedCheck(for: try engine.library.game(id: portal.id))
        XCTAssertFalse(check.passes)
        XCTAssertEqual(check.problems.count, 2)
    }
}
