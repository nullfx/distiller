import Foundation
import XCTest
@testable import DistillerCore

/// Asking once, after a game's first session, whether to share it with the community.
final class ShareQuestionTests: XCTestCase {
    func testAskingIsOnUntilTurnedOffAndRoundTrips() throws {
        var settings = StorageSettings()
        XCTAssertTrue(settings.isAskingToShare)
        settings.askToShare = false
        let data = try JSONEncoder().encode(settings)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("ask_to_share"))
        XCTAssertFalse(try JSONDecoder().decode(StorageSettings.self, from: data).isAskingToShare)
    }

    func testTheGameRemembersItWasAskedAndWhatSharingMeans() throws {
        let recipe = Recipe(id: "dxvk", game: GameInfo(title: "Guild Wars", slug: "guild-wars"),
                            stack: StackSpec(runner: RunnerRequirement(family: "winehq"), graphics: .wined3d),
                            launch: LaunchSpec(exe: #"C:\Games\Gw.exe"#))
        var game = Game(id: "gw", title: "Guild Wars", bottleID: "gw", recipe: recipe, authored: true)
        XCTAssertEqual(game.shareKind, .submitRecipe, "The player's own recipe, not yet submitted")
        game.shareAskedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let decoded = try JSONDecoder().decode(Game.self, from: JSONEncoder().encode(game))
        XCTAssertEqual(decoded.shareAskedAt, game.shareAskedAt)
        game.authored = nil
        XCTAssertEqual(game.shareKind, .report, "A community recipe: report how it ran")
    }
}
