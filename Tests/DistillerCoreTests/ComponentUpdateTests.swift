import Foundation
import XCTest
@testable import DistillerCore

/// Serves files by path (the published sources, release listings), for update checks.
final class FakeReleases: URLProtocol {
    nonisolated(unsafe) static var responses: [String: String] = [:]

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeReleases.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        let body = Self.responses[path]
        let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func releases(_ assets: [(tag: String, name: String)]) -> String {
        "[" + assets.map { #"{"tag_name":"\#($0.tag)","draft":false,"prerelease":false,"assets":[{"name":"\#($0.name)","browser_download_url":"https://example.com/\#($0.name)","size":1000}]}"# }
            .joined(separator: ",") + "]"
    }
}

final class ComponentUpdateTests: XCTestCase {
    var root: URL!
    var engine: DistillerEngine!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-updates-\(UUID().uuidString)")
        engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        FakeReleases.responses = [:]
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func add(_ id: String, _ version: String, kind: ComponentKind, family: String? = nil, provides: GraphicsBackend? = nil,
             source: String? = "https://example.com/download") throws -> InstalledComponent {
        let manifest = ComponentManifest(
            id: id, kind: kind, version: version, displayName: "\(id) \(version)", arch: .x86_64, family: family,
            provides: provides, placement: provides == nil ? nil : .wineLib, source: source
        )
        let directory = engine.components.directory(for: manifest)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try engine.components.writeManifest(manifest, in: directory)
        return InstalledComponent(manifest: manifest, directory: directory)
    }

    func bottle(_ wine: String) -> Bottle {
        Bottle(id: UUID().uuidString, name: "Game", wine: wine, createdAt: Date())
    }

    // MARK: Active versions

    func testTheNewestVersionIsActiveUntilThePlayerChoosesAnother() throws {
        let old = try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        let new = try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        XCTAssertTrue(engine.components.isActive(new))
        XCTAssertFalse(engine.components.isActive(old))
        XCTAssertEqual(engine.components.wineCandidates(for: RunnerRequirement(family: "winehq")).map(\.id), [new.id, old.id])

        try engine.components.makeActive(old)
        XCTAssertTrue(engine.components.isActive(old))
        XCTAssertEqual(engine.components.chosenActiveVersions(), ["wine-staging": "11.20"])
        // New games (and bottles that can) use the active version first.
        XCTAssertEqual(engine.components.wineCandidates(for: RunnerRequirement(family: "winehq")).map(\.id), [old.id, new.id])

        // Choosing the newest again clears the choice, so later updates become active.
        try engine.components.makeActive(new)
        XCTAssertEqual(engine.components.chosenActiveVersions(), [:])
    }

    func testGraphicsLayerAndWinetricksUseTheActiveVersion() throws {
        let old = try add("dxvk-macos", "1.10.2", kind: .graphics, provides: .dxvk)
        try add("dxvk-macos", "1.10.3", kind: .graphics, provides: .dxvk)
        XCTAssertEqual(engine.components.graphicsLayer(.dxvk)?.manifest.version, "1.10.3")
        try engine.components.makeActive(old)
        XCTAssertEqual(engine.components.graphicsLayer(.dxvk)?.manifest.version, "1.10.2")

        try add("winetricks", "20250102", kind: .winetricks)
        try add("winetricks", "20260125", kind: .winetricks)
        XCTAssertEqual(engine.components.winetricks()?.manifest.version, "20260125")
    }

    func testABottleNeverMovesBackToAnOlderActiveWine() throws {
        let old = try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        let new = try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        try engine.components.makeActive(old)
        let original = engine.components.installed().first { $0.id == new.id }
        let upgraded = bottle("wine-staging@11.21")
        XCTAssertFalse(DistillerEngine.wine(old, canOpen: upgraded, madeBy: original))
        XCTAssertTrue(DistillerEngine.wine(new, canOpen: upgraded, madeBy: original))
    }

    // MARK: Removing unused versions

    func testOldVersionsGoOnceNothingNeedsThem() throws {
        let oldWine = try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        let oldLayer = try add("dxvk-macos", "1.10.2", kind: .graphics, provides: .dxvk)
        try add("dxvk-macos", "1.10.3", kind: .graphics, provides: .dxvk)
        // A bottle made with the old Wine can run on the new one.
        let removable = ComponentCleanup.removable(
            installed: engine.components.installed(), chosen: [:], bottles: [bottle("wine-staging@11.20")]
        )
        XCTAssertEqual(Set(removable.map(\.id)), [oldWine.id, oldLayer.id])
    }

    func testAWineABottleStillNeedsStays() throws {
        let old = try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        let new = try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        // The player made 11.20 active again, but one bottle already ran on 11.21, which only
        // 11.21 can open: 11.21 must stay even though it isn't active.
        let removable = ComponentCleanup.removable(
            installed: engine.components.installed(), chosen: ["wine-staging": "11.20"], bottles: [bottle("wine-staging@11.21")]
        )
        XCTAssertFalse(removable.contains { $0.id == new.id })
        XCTAssertFalse(removable.contains { $0.id == old.id }, "the active version always stays")
    }

    func testImportedComponentsAreNeverRemovedAutomatically() throws {
        try add("d3dmetal", "3.0", kind: .graphics, provides: .d3dmetal, source: "Imported from the player's Game Porting Toolkit download")
        try add("d3dmetal", "4.0b3", kind: .graphics, provides: .d3dmetal, source: "Imported from the player's Game Porting Toolkit download")
        XCTAssertEqual(ComponentCleanup.removable(installed: engine.components.installed(), chosen: [:], bottles: []), [])
    }

    func testRemovingTakesComposedBuildsAndTheTemplateAlong() async throws {
        let old = try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        let composed = engine.paths.composedComponents.appendingPathComponent("wine-staging-11.20+dxvk", isDirectory: true)
        try FileManager.default.createDirectory(at: composed, withIntermediateDirectories: true)
        var manifest = old.manifest
        manifest.id = "wine-staging+dxvk-macos"
        manifest.composedFrom = [old.id, "dxvk-macos@1.10.3"]
        try engine.components.writeManifest(manifest, in: composed)
        let template = engine.paths.templates.appendingPathComponent("wine-staging-11.20/prefix", isDirectory: true)
        try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)

        let removed = await engine.removeUnusedComponents()
        XCTAssertEqual(removed.map(\.id), [old.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: composed.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: template.deletingLastPathComponent().path))
    }

    func testAComponentInUseIsNotRemoved() {
        let directory = URL(fileURLWithPath: "/Components/_composed/wine-staging-11.20+dxvk")
        XCTAssertTrue(ComponentCleanup.isInUse(directory, commands: ["/Components/_composed/wine-staging-11.20+dxvk/bin/wineserver"]))
        XCTAssertFalse(ComponentCleanup.isInUse(directory, commands: ["/Components/_composed/wine-staging-11.20+dxvk-2/bin/wineserver"]))
    }

    // MARK: Checking

    /// The published sources with these versions (oldest first) for the tags given.
    func catalogue(_ versions: [String: [String]], problems: [String: String] = [:]) throws -> String {
        let sources = ComponentSources.builtIn.map { source -> ComponentSource in
            guard let listed = versions[source.tag] else { return source }
            var copy = source
            copy.versions = listed.map { version in
                ComponentSource.Version(version: version, url: (source.allowedURLPrefix ?? "https://example.com/") + "\(version)/file.tar.xz",
                                        sha256: String(repeating: "a", count: 64), problem: problems["\(source.tag)@\(version)"])
            }
            return copy
        }
        return String(decoding: try JSONEncoder().encode(ComponentCatalogue(components: sources)), as: UTF8.self)
    }

    let cataloguePath = ComponentCatalogue.publishedURL.path

    func testFindsNewerVersionsOfInstalledComponents() async throws {
        try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        try add("dxvk-macos", "1.10.3-20230507-repack", kind: .graphics, provides: .dxvk)
        try add("winetricks", "20250102", kind: .winetricks)
        FakeReleases.responses = [cataloguePath: try catalogue([
            "wine-staging": ["11.20", "11.21"], "wine-devel": ["11.30"],
            "dxvk-macos": ["1.10.3-20230507-repack"], "winetricks": ["20250102", "20260125"],
        ])]
        let setup = EnvironmentSetup(engine: engine, session: FakeReleases.session())
        let check = await setup.checkForUpdates()
        XCTAssertEqual(check.failures, [:])
        XCTAssertEqual(check.updates.map(\.id), ["wine-staging", "winetricks"])
        XCTAssertEqual(check.updates.first?.availableVersion, "11.21")
        XCTAssertEqual(check.updates.first?.installedVersion, "11.20")
        XCTAssertEqual(check.updates.first?.version.url, "https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.21/file.tar.xz")
        // Components that aren't installed (Wine Devel, DXMT) aren't offered.
        XCTAssertEqual(engine.componentSources.source(tag: "wine-staging")?.versions.count, 2, "The downloaded catalogue is kept")
        XCTAssertNotNil(StorageSettings.load(fromSupportFolder: engine.paths.root).lastComponentCheck)
        XCTAssertFalse(setup.isUpdateCheckDue())
    }

    func testAVersionWithAProblemIsntOffered() async throws {
        try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        FakeReleases.responses = [cataloguePath: try catalogue(["wine-staging": ["11.20", "11.21"]], problems: ["wine-staging@11.21": "Crashes at start."])]
        let check = await EnvironmentSetup(engine: engine, session: FakeReleases.session()).checkForUpdates()
        XCTAssertEqual(check.updates, [])
    }

    func testAHeldComponentIsShownButNotInstalledAutomatically() async throws {
        let old = try add("wine-staging", "11.19", kind: .wine, family: "winehq")
        try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        try engine.components.makeActive(old)
        FakeReleases.responses = [cataloguePath: try catalogue(["wine-staging": ["11.21"]])]
        let check = await EnvironmentSetup(engine: engine, session: FakeReleases.session()).checkForUpdates()
        XCTAssertEqual(check.updates.first?.heldVersion, "11.19")
        XCTAssertEqual(EnvironmentSetup.automatic(check.updates), [])
    }

    // MARK: The catalogue: kept versions, paused updates, listings

    func testAKeptVersionIsNeverRemoved() throws {
        let old = try add("dxvk-macos", "1.10.2", kind: .graphics, provides: .dxvk)
        try add("dxvk-macos", "1.10.3", kind: .graphics, provides: .dxvk)
        XCTAssertEqual(engine.unusedComponents().map(\.id), [old.id])
        try engine.components.setKept(old.id, true)
        XCTAssertEqual(engine.unusedComponents(), [], "Kept even though no game needs it")
        XCTAssertEqual(StorageSettings.load(fromSupportFolder: engine.paths.root).keptComponents, [old.id])
        try engine.components.setKept(old.id, false)
        XCTAssertEqual(engine.unusedComponents().map(\.id), [old.id])
        XCTAssertNil(StorageSettings.load(fromSupportFolder: engine.paths.root).keptComponents)
    }

    func testAPausedComponentIsntOffered() async throws {
        try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        try add("winetricks", "20250102", kind: .winetricks)
        try engine.components.setUpdatesPaused("wine-staging", true)
        FakeReleases.responses = [cataloguePath: try catalogue(["wine-staging": ["11.20", "11.21"], "winetricks": ["20260125"]])]
        let check = await EnvironmentSetup(engine: engine, session: FakeReleases.session()).checkForUpdates()
        XCTAssertEqual(check.updates.map(\.id), ["winetricks"])

        try engine.components.setUpdatesPaused("wine-staging", false)
        let resumed = await EnvironmentSetup(engine: engine, session: FakeReleases.session()).checkForUpdates()
        XCTAssertEqual(Set(resumed.updates.map(\.id)), ["wine-staging", "winetricks"])
    }

    func testASkippedVersionIsPassedOverButLaterOnesStillCome() async throws {
        try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        FakeReleases.responses = [cataloguePath: try catalogue(["wine-staging": ["11.21", "11.23"]])]
        try engine.skipVersion("wine-staging", version: "11.23")
        let check = await EnvironmentSetup(engine: engine, session: FakeReleases.session()).checkForUpdates()
        XCTAssertEqual(check.updates, [], "11.23 is skipped")
        let listing = try XCTUnwrap(engine.componentListings().first { $0.id == "wine-staging" })
        XCTAssertEqual(listing.versions.first { $0.version == "11.23" }?.isSkipped, true)
        XCTAssertNil(listing.newerVersion)

        FakeReleases.responses = [cataloguePath: try catalogue(["wine-staging": ["11.21", "11.23", "11.24"]])]
        let later = await EnvironmentSetup(engine: engine, session: FakeReleases.session()).checkForUpdates()
        XCTAssertEqual(later.updates.map(\.availableVersion), ["11.24"], "The next release still comes")
    }

    func testSkippingAVersionAGameStaysOnKeepsItInstalled() throws {
        let broken = try add("wine-staging", "11.23", kind: .wine, family: "winehq")
        try add("wine-staging", "11.21", kind: .wine, family: "winehq")
        var bottle = bottle("wine-staging@11.21")
        bottle.stayOn = Bottle.StayOn(wine: broken.id)
        try FileManager.default.createDirectory(at: engine.bottles.root(of: bottle), withIntermediateDirectories: true)
        try engine.bottles.save(bottle)
        try engine.library.upsert(Game(id: "gw2", title: "Guild Wars 2", bottleID: bottle.id, recipe: Recipe(
            id: "gw2", game: GameInfo(title: "Guild Wars 2", slug: "guild-wars-2"),
            stack: StackSpec(runner: RunnerRequirement(family: "winehq"), graphics: .wined3d), launch: LaunchSpec(exe: "C:/GW2/Gw2-64.exe"))))
        let reason = try engine.skipVersion("wine-staging", version: "11.23")
        XCTAssertEqual(reason?.hasPrefix("Guild Wars 2 stays on it"), true)
        XCTAssertTrue(engine.components.installed().contains { $0.id == broken.id })
        XCTAssertTrue(engine.components.skippedVersions().contains(broken.id))
    }

    func testListingsShowEverySourceWithItsVersions() throws {
        let installed = try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        try add("d3dmetal", "3.0", kind: .graphics, provides: .d3dmetal, source: "file:///Users/someone/GPTK.dmg")
        _ = try engine.saveCatalogue(Data(try catalogue(["wine-staging": ["11.20", "11.21"], "wine-devel": ["11.30"]],
                                                        problems: ["wine-devel@11.30": "Crashes at start."]).utf8))
        try engine.components.setUpdatesPaused("wine-devel", true)
        let listings = engine.componentListings()

        let staging = try XCTUnwrap(listings.first { $0.id == "wine-staging" })
        XCTAssertEqual(staging.origin, .community)
        XCTAssertEqual(staging.kind, .wine)
        XCTAssertEqual(staging.versions.map(\.version), ["11.21", "11.20"], "Newest first")
        XCTAssertEqual(staging.versions[1].installed?.id, installed.id)
        XCTAssertTrue(staging.versions[1].isActive)
        XCTAssertFalse(staging.versions[0].isInstalled)
        XCTAssertEqual(staging.newerVersion?.version, "11.21")
        XCTAssertTrue(staging.details.contains("winehq family"))

        let devel = try XCTUnwrap(listings.first { $0.id == "wine-devel" })
        XCTAssertFalse(devel.isInstalled, "Sources nothing is installed from are listed too")
        XCTAssertTrue(devel.updatesPaused)
        XCTAssertEqual(devel.versions.first?.problem, "Crashes at start.")
        XCTAssertNil(devel.newerVersion, "Nothing installed, so nothing to update")

        let imported = try XCTUnwrap(listings.first { $0.id == "d3dmetal" })
        XCTAssertEqual(imported.origin, .imported)
        XCTAssertNil(imported.source)

        // Installed components come first within their kind.
        let wines = listings.filter { $0.kind == .wine }
        XCTAssertEqual(wines.first?.id, "wine-staging")
        XCTAssertLessThan(listings.firstIndex { $0.id == "wine-staging" }!, listings.firstIndex { $0.kind == .graphics }!)
    }

    func testWithoutTheCatalogueTheLastOneIsUsed() async throws {
        try add("wine-staging", "11.20", kind: .wine, family: "winehq")
        let check = await EnvironmentSetup(engine: engine, session: FakeReleases.session()).checkForUpdates()
        XCTAssertNotNil(check.failures["Published sources"])
        XCTAssertEqual(check.updates.map(\.id), ["wine-staging"], "From the sources built into Distiller")
    }

    func testChecksAreDueDailyUnlessTurnedOff() throws {
        let setup = EnvironmentSetup(engine: engine)
        XCTAssertTrue(setup.isUpdateCheckDue())
        var settings = StorageSettings.load(fromSupportFolder: engine.paths.root)
        settings.lastComponentCheck = Date().addingTimeInterval(-2 * 60 * 60)
        try settings.save(toSupportFolder: engine.paths.root)
        XCTAssertFalse(setup.isUpdateCheckDue())
        XCTAssertTrue(setup.isUpdateCheckDue(now: Date().addingTimeInterval(23 * 60 * 60)))
        settings.componentUpdates = .off
        try settings.save(toSupportFolder: engine.paths.root)
        XCTAssertFalse(setup.isUpdateCheckDue(now: Date().addingTimeInterval(48 * 60 * 60)))
    }

    func testSettingsRoundTrip() throws {
        var settings = StorageSettings()
        XCTAssertEqual(settings.effectiveComponentUpdates, .ask)
        settings.componentUpdates = .auto
        settings.activeComponents = ["wine-staging": "11.20"]
        let data = try JSONEncoder().encode(settings)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(#""component_updates":"auto""#), text)
        XCTAssertTrue(text.contains(#""active_components""#), text)
        XCTAssertEqual(try JSONDecoder().decode(StorageSettings.self, from: data), settings)
    }
}
