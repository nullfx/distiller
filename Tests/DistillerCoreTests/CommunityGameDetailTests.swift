import XCTest
@testable import DistillerCommunity
@testable import DistillerCore

final class CommunityGameDetailTests: XCTestCase {
    /// `Fixtures/game-detail.json` is distiller-recipes' `games/example-dx11-game.json`, made by
    /// `scripts/build_index.py --include-examples`, so the model can't drift from the builder.
    func testDecodesBuilderOutput() throws {
        let detail = try JSONDecoder().decode(CommunityGameDetail.self, from: Data(contentsOf: fixtureURL("game-detail", "json")))
        XCTAssertEqual(detail.slug, "example-dx11-game")
        let recipe = try XCTUnwrap(detail.recipe("example-dx11-game-84d4d597"))
        XCTAssertEqual(recipe.path, "recipes/example-dx11-game/example-dx11-game-84d4d597.yaml")
        XCTAssertEqual(recipe.recipe?.stack.graphics, .d3dmetal)
        XCTAssertEqual(recipe.reports.count, 3)
        let report = try XCTUnwrap(recipe.reports.first)
        XCTAssertEqual(report.stars, 2, "Newest first: the M1 report that crashed")
        XCTAssertEqual(report.crashed, true)
        XCTAssertEqual(report.score, 33.2)
        XCTAssertEqual(report.fpsAverage, 24)
        let unmeasured = try XCTUnwrap(recipe.reports.first { $0.stars == 4 })
        XCTAssertFalse(unmeasured.isMeasured)
        XCTAssertEqual(report.hardwareKey, "M1-Base-8gpu-8gb-macos26")
        XCTAssertEqual(report.notes, "Example only.")
        XCTAssertNotNil(detail.recipe("example-dx11-game-023bf796")?.recipe)
    }

    func testOddEntriesDontHideTheRest() throws {
        let json = #"""
        {"slug":"a-game","title":"A Game","recipes":[
          {"id":"good","path":"recipes/a-game/good.yaml","recipe":{"nonsense":true},
           "reports":[{"stars":"many","date":"2026-11-01"},{"stars":3,"measured":{"fps_avg":"fast"}},42]}
        ]}
        """#
        let recipe = try XCTUnwrap(JSONDecoder().decode(CommunityGameDetail.self, from: Data(json.utf8)).recipe("good"))
        XCTAssertNil(recipe.recipe, "A recipe that doesn't decode is left out, not the page")
        XCTAssertEqual(recipe.reports.count, 2)
        XCTAssertNil(recipe.reports[0].stars, "Odd ratings are shown as unrated")
        XCTAssertEqual(recipe.reports[1].stars, 3)
        XCTAssertNil(recipe.reports[1].fpsAverage)
    }

    func testDescribesMacsLikeTheWebsite() {
        XCTAssertEqual(CatalogueText.hardware("M3-Pro-18gpu-36gb-macos27"), "M3 Pro · 18-core GPU · 36 GB · macOS 27")
        XCTAssertEqual(CatalogueText.hardware("M1-Base-8gpu-8gb-macos26"), "M1 · 8-core GPU · 8 GB · macOS 26")
        XCTAssertEqual(CatalogueText.hardware("something-else"), "something-else")
        XCTAssertEqual(CatalogueText.hardware("M3-Pro-xgpu-36gb-macos27"), "M3-Pro-xgpu-36gb-macos27")
    }

    func testSummarisesARecipe() throws {
        let detail = try JSONDecoder().decode(CommunityGameDetail.self, from: Data(contentsOf: fixtureURL("game-detail", "json")))
        let recipe = try XCTUnwrap(detail.recipe("example-dx11-game-84d4d597")?.recipe)
        let lines = Dictionary(uniqueKeysWithValues: CatalogueText.settings(of: recipe).map { ($0.label, $0.value) })
        XCTAssertEqual(lines["Graphics"], "D3DMetal")
        XCTAssertEqual(lines["Windows version"], "Windows 10")
        XCTAssertEqual(lines["Winetricks"], "vcrun2022, d3dcompiler_47")
        XCTAssertEqual(lines["DLL overrides"], "xinput1_3=builtin")
        XCTAssertEqual(lines["Environment"], "MTL_HUD_ENABLED=0")
        XCTAssertEqual(lines["Arguments"], "-windowed")
        XCTAssertEqual(CatalogueText.settings(of: recipe).first?.label, "Wine")
        XCTAssertNil(lines["Built for"], "Any Mac")
        // The low-memory configuration says which Macs it's built for, like the website.
        let low = try XCTUnwrap(detail.recipe("example-dx11-game-023bf796")?.recipe)
        let lowLines = Dictionary(uniqueKeysWithValues: CatalogueText.settings(of: low).map { ($0.label, $0.value) })
        XCTAssertEqual(lowLines["Built for"], "Macs with 8 GB of memory or less")
        var pinned = recipe
        pinned.stack.runner = RunnerRequirement(family: "sikarugir", source: "sikarugir", version: "10.0_8")
        pinned.stack.graphicsVersion = "4.0b3"
        let pinnedLines = Dictionary(uniqueKeysWithValues: CatalogueText.settings(of: pinned).map { ($0.label, $0.value) })
        XCTAssertEqual(pinnedLines["Graphics"], "D3DMetal 4.0b3")
        XCTAssertTrue(pinnedLines["Wine"]?.contains("10.0_8 (sikarugir)") == true, pinnedLines["Wine"] ?? "")
    }

    func testOnlyFollowsHTTPSLinks() {
        XCTAssertEqual(CatalogueText.safeLink("https://www.example.com/")?.host, "www.example.com")
        XCTAssertNil(CatalogueText.safeLink("http://example.com"))
        XCTAssertNil(CatalogueText.safeLink("javascript:alert(1)"))
        XCTAssertNil(CatalogueText.safeLink("file:///etc/passwd"))
        XCTAssertNil(CatalogueText.safeLink(nil))
    }

    func testRefusesUnexpectedPaths() async throws {
        let client = CommunityClient(paths: DistillerPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), storage: StorageSettings()))
        let game = try JSONDecoder().decode(IndexGame.self, from: Data(#"{"slug":"a-game","title":"A Game","recipes":[],"detail":"../secrets.json"}"#.utf8))
        await XCTAssertThrowsErrorAsync(try await client.fetchDetail(for: game))
        await XCTAssertThrowsErrorAsync(try await client.fetchRecipeText(path: "recipes/../index.json"))
        await XCTAssertThrowsErrorAsync(try await client.fetchRecipeText(path: "scripts/build_index.py"))
    }
}

