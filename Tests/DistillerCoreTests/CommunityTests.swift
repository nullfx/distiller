import XCTest
@testable import DistillerCommunity
@testable import DistillerCore

final class CommunityTests: XCTestCase {
    /// Decodes the index produced by distiller-recipes/scripts/build_index.py, so the Swift
    /// models and the Python builder can't drift apart unnoticed.
    func loadIndex() throws -> CommunityIndex {
        try JSONDecoder().decode(CommunityIndex.self, from: Data(contentsOf: fixtureURL("index", "json")))
    }

    func testDecodesBuilderOutput() throws {
        let index = try loadIndex()
        XCTAssertEqual(index.schema, 3)
        let game = try XCTUnwrap(index.games.first { $0.slug == "example-dx11-game" })
        let recipe = try XCTUnwrap(game.recipes.first { $0.id == "d3dmetal" })
        XCTAssertEqual(recipe.summary.reports, 3)
        // Schema 3: scores 0–100 and stars, not medals. Two M3 Pro reports: 97 and 90.
        XCTAssertEqual(recipe.byHardware[Macs.m3Pro.hardwareKey]?.rating, 93.5)
        XCTAssertEqual(recipe.summary.measuredReports, 2)
        XCTAssertEqual(recipe.summary.rating ?? 0, (97 + 90 + 33.2) / 3, accuracy: 0.1)
        XCTAssertNotNil(recipe.summary.stars)
        // Schema 2: the game's details from games/<slug>.yaml and its summary.
        XCTAssertEqual(game.publisher, "Example Studio")
        XCTAssertEqual(game.releaseYear, 2021)
        XCTAssertEqual(game.genres, ["action", "rpg"])
        XCTAssertEqual(game.detail, "games/example-dx11-game.json")
        XCTAssertEqual(game.summary?.reports, 4)
        XCTAssertEqual(game.graphics, ["d3dmetal", "dxmt"])
        XCTAssertEqual(game.description?.hasSuffix("\n"), false)
        // Pictures, published next to the index.
        XCTAssertEqual(game.icon, "media/example-dx11-game/icon.png")
        XCTAssertEqual(recipe.screenshots, ["media/example-dx11-game/d3dmetal/1.jpg", "media/example-dx11-game/d3dmetal/2.jpg"])
        XCTAssertEqual(recipe.cover, "media/example-dx11-game/d3dmetal/1.jpg")
        let repository = CommunityRepository(owner: "nullfx", name: "distiller-recipes")
        XCTAssertEqual(repository.mediaURL(game.icon)?.absoluteString, "https://nullfx.github.io/distiller-recipes/media/example-dx11-game/icon.png")
        XCTAssertNil(repository.mediaURL("recipes/x.yaml"), "Only pictures")
        XCTAssertNil(repository.mediaURL("media/../index.json"))
        XCTAssertNil(index.games.first { $0.slug == "example-legacy-dx9-game" }?.icon)
    }

    func testDecodesSchemaOneIndex() throws {
        let old = #"{"schema":1,"generated_at":"2026-11-06T00:00:00Z","repository":"https://github.com/x/y","games":[{"slug":"a-game","title":"A Game","recipes":[]}]}"#
        let index = try JSONDecoder().decode(CommunityIndex.self, from: Data(old.utf8))
        XCTAssertEqual(index.games.first?.title, "A Game")
        XCTAssertNil(index.games.first?.summary)
    }

    func testRankingPrefersReportsFromMatchingMacs() throws {
        let game = try XCTUnwrap(try loadIndex().games.first { $0.slug == "example-dx11-game" })

        let forM1 = RecipeRanker.rank(game.recipes, for: Macs.m1Air)
        XCTAssertEqual(forM1.first?.recipe.id, "dxmt-low-memory")
        XCTAssertEqual(forM1.first?.evidence, "1 report from Macs like yours")

        // d3dmetal: two reports on this exact Mac (93.5, full weight) and one on an M1 (33.2,
        // quarter weight): (93.5×2 + 33.2×0.25) / 2.25 ≈ 86.8.
        let forM3 = RecipeRanker.rank(game.recipes, for: Macs.m3Pro)
        XCTAssertEqual(forM3.first?.recipe.id, "d3dmetal")
        XCTAssertEqual(forM3.first?.rating ?? 0, 86.8, accuracy: 0.1)
    }

    func testOlderIndexesHaveNoScores() throws {
        // Schema 2 summaries had medal tiers and a 0–4 score: read as not rated, never as a score.
        let old = #"{"reports":3,"score":3.33,"tier":"gold","median_fps":58}"#
        let summary = try JSONDecoder().decode(ReportSummary.self, from: Data(old.utf8))
        XCTAssertNil(summary.rating)
        XCTAssertEqual(summary.medianFPS, 58)
    }

    func testReportURLPrefillsIssueForm() throws {
        let client = CommunityClient(
            repository: CommunityRepository(owner: "someone", name: "distiller-recipes"),
            paths: DistillerPaths(root: FileManager.default.temporaryDirectory)
        )
        let url = client.reportURL(
            gameSlug: "example-dx11-game", recipeID: "d3dmetal", hardware: Macs.m3Pro, stars: 4, crashed: false,
            wineVersion: "crossover@24.0.7", graphicsVersion: nil, notes: "Fine"
        )
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(components.path, "/someone/distiller-recipes/issues/new")
        XCTAssertEqual(items["template"], "report.yml")
        XCTAssertEqual(items["stars"], "4 - good", "As the form's options say")
        XCTAssertEqual(items["crashed"], "No")
        XCTAssertNil(items["fps_avg"], "The form isn't measured")
        XCTAssertEqual(items["gpu_cores"], "18")
        XCTAssertEqual(items["rosetta"], "true")
        XCTAssertNil(items["graphics_version"])

        let unplayable = client.reportURL(
            gameSlug: "example-dx11-game", recipeID: "d3dmetal", hardware: Macs.m3Pro, stars: 0, crashed: true,
            wineVersion: nil, graphicsVersion: nil, notes: ""
        )
        let unplayableItems = URLComponents(url: unplayable, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(unplayableItems.first { $0.name == "stars" }?.value, "0 - unplayable", "0 stars is one of the form's options")
    }
}
