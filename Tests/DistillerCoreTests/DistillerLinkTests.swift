import Foundation
import XCTest
@testable import DistillerCommunity

final class DistillerLinkTests: XCTestCase {
    func link(_ text: String) -> DistillerLink? { URL(string: text).flatMap(DistillerLink.init(url:)) }

    func testParsesTheWebsiteLinks() {
        XCTAssertEqual(link("distiller://install?game=guild-wars-2&recipe=guild-wars-2-0123abcd"), .install(game: "guild-wars-2", recipe: "guild-wars-2-0123abcd"))
        XCTAssertEqual(link("distiller://install?recipe=guild-wars-2-0123abcd-2&game=guild-wars-2"), .install(game: "guild-wars-2", recipe: "guild-wars-2-0123abcd-2"))
        XCTAssertEqual(link("DISTILLER://game/guild-wars-2"), .showGame("guild-wars-2"))
    }

    func testRoundTrips() {
        for value in [DistillerLink.install(game: "real-game", recipe: "real-game-0123abcd"), .showGame("real-game")] {
            XCTAssertEqual(DistillerLink(url: value.url), value)
        }
        XCTAssertEqual(DistillerLink.install(game: "real-game", recipe: "real-game-0123abcd").url.absoluteString, "distiller://install?game=real-game&recipe=real-game-0123abcd")
        XCTAssertEqual(DistillerLink.showGame("real-game").url.absoluteString, "distiller://game/real-game")
    }

    func testRejectsAnythingElse() {
        for text in [
            "https://install?game=guild-wars-2&recipe=dxvk",                 // another scheme
            "distiller://install?game=guild-wars-2",                          // no recipe
            "distiller://install?game=guild-wars-2&recipe=dxvk",              // not a configuration ID
            "distiller://install?game=guild-wars-2&recipe=guild-wars-0123abcd", // another game's
            "distiller://install?game=guild-wars-2&recipe=guild-wars-2-0123abcd-1",
            "distiller://install?game=Guild-Wars&recipe=dxvk",                // not a slug
            "distiller://install?game=../etc&recipe=dxvk",
            "distiller://install?game=a&recipe=dxvk",                         // too short
            "distiller://install?game=x-game&recipe=dxvk&game=y-game",        // ambiguous
            "distiller://install/extra?game=x-game&recipe=dxvk",
            "distiller://install?game=x-game&recipe=https%3A%2F%2Fevil",
            "distiller://game/",
            "distiller://game/x-game/more",
            "distiller://run?exe=C:%5Cevil.exe",                              // unknown action
            "distiller://game/-starts-with-hyphen",
        ] {
            XCTAssertNil(link(text), text)
        }
    }
}
