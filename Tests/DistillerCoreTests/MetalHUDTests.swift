import Foundation
import XCTest
@testable import DistillerCore

/// Apple's Metal HUD in a game's launches: off, available (enabled but invisible, so macOS's
/// Metal HUD menu can show it) or shown, with and without a measured launch.
final class MetalHUDTests: XCTestCase {
    func testEachModesEnvironment() {
        XCTAssertEqual(MetalHUD.off.environment(measured: false), [:], "Nothing set")
        XCTAssertEqual(MetalHUD.off.environment(measured: true), MeasuredLaunch.environment, "Recording still reads it, invisibly")
        XCTAssertEqual(MetalHUD.available.environment(measured: false), ["MTL_HUD_ENABLED": "1", "MTL_HUD_OPACITY": "0"])
        XCTAssertEqual(MetalHUD.shown.environment(measured: false), ["MTL_HUD_ENABLED": "1"])

        let recordingShown = MetalHUD.shown.environment(measured: true)
        XCTAssertNil(recordingShown["MTL_HUD_OPACITY"], "Shown stays visible while recording")
        XCTAssertEqual(recordingShown["MTL_HUD_LOG_ENABLED"], "1", "and still logs frames")
        XCTAssertEqual(MetalHUD.available.environment(measured: true)["MTL_HUD_OPACITY"], "0")
    }

    func testTheChoiceIsKeptWithTheGame() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-hud-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        let game = Game(id: "game", title: "Game", bottleID: "game", recipe: Recipe(
            id: "game", game: GameInfo(title: "Game", slug: "game"),
            stack: StackSpec(runner: RunnerRequirement(family: "winehq"), graphics: .dxmt), launch: LaunchSpec(exe: #"C:\Game\game.exe"#)))
        try engine.library.upsert(game)
        XCTAssertEqual(try engine.setMetalHUD(.available, for: game).metalHUD, .available)
        XCTAssertEqual(try engine.library.game(id: "game").metalHUD, .available, "Saved in the library")
        XCTAssertNil(try engine.setMetalHUD(.off, for: game).metalHUD, "Off isn't stored")
    }
}
