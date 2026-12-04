import Foundation
import XCTest
@testable import DistillerCommunity
@testable import DistillerCore

/// Serves the GitHub calls reviewing makes: permissions, open pull requests and their files,
/// file contents by ref, and reviews posted.
final class FakeReviewGitHub: URLProtocol {
    nonisolated(unsafe) static var canPush = true
    nonisolated(unsafe) static var pulls: [[String: Any]] = []
    nonisolated(unsafe) static var files: [Int: [[String: String]]] = [:]
    /// "repo|path|ref" → text.
    nonisolated(unsafe) static var contents: [String: String] = [:]
    nonisolated(unsafe) static var heads: [Int: String] = [:]
    nonisolated(unsafe) static var reviews: [[String: Any]] = []

    static func reset() {
        canPush = true; pulls = []; files = [:]; contents = [:]; heads = [:]; reviews = []
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeReviewGitHub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let path = url.path
        let ref = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ref" }?.value ?? ""
        var status = 200
        var json: Any = [:]
        if path == "/repos/nullfx/distiller-recipes" {
            json = ["full_name": "nullfx/distiller-recipes", "name": "distiller-recipes", "owner": ["login": "nullfx"],
                    "default_branch": "main", "fork": false, "permissions": ["push": Self.canPush, "admin": false]]
        } else if path == "/repos/nullfx/distiller-recipes/pulls" {
            json = Self.pulls
        } else if let match = path.firstMatch(of: #/^\/repos\/nullfx\/distiller-recipes\/pulls\/(\d+)\/files$/#) {
            json = Self.files[Int(match.1)!] ?? []
        } else if let match = path.firstMatch(of: #/^\/repos\/nullfx\/distiller-recipes\/pulls\/(\d+)\/reviews$/#), request.httpMethod == "POST" {
            var review = (try? JSONSerialization.jsonObject(with: Self.body(of: request))) as? [String: Any] ?? [:]
            review["number"] = Int(match.1)!
            Self.reviews.append(review)
            json = ["id": 1]
        } else if let match = path.firstMatch(of: #/^\/repos\/nullfx\/distiller-recipes\/pulls\/(\d+)$/#) {
            let number = Int(match.1)!
            var pull = Self.pulls.first { $0["number"] as? Int == number } ?? [:]
            if let head = Self.heads[number] { pull["head"] = ["sha": head, "ref": "x"] }
            json = pull
        } else if let match = path.firstMatch(of: #/^\/repos\/([^\/]+\/[^\/]+)\/contents\/(.+)$/#) {
            if let text = Self.contents["\(match.1)|\(match.2)|\(ref)"] {
                json = ["content": Data(text.utf8).base64EncodedString(), "encoding": "base64"]
            } else {
                status = 404
            }
        } else {
            status = 404
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: json)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

final class ReviewTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-review-\(UUID().uuidString)")
        FakeReviewGitHub.reset()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    var reviewer: PullRequestReviewer { PullRequestReviewer(token: "gho_test", session: FakeReviewGitHub.session()) }

    func pull(_ number: Int, sha: String, fork: String? = nil, title: String = "Wine Staging: add 11.22") -> [String: Any] {
        ["number": number, "title": title, "html_url": "https://github.com/nullfx/distiller-recipes/pull/\(number)",
         "user": ["login": fork == nil ? "github-actions[bot]" : "someone"],
         "head": ["sha": sha, "ref": "update/wine/wine-staging-11.22", "repo": ["full_name": fork ?? "nullfx/distiller-recipes"]]]
    }

    func staging(adding versions: [ComponentSource.Version] = []) throws -> String {
        var source = try XCTUnwrap(ComponentSources.builtIn.first { $0.tag == "wine-staging" })
        source.versions += versions
        return try source.encoded()
    }

    let newVersion = ComponentSource.Version(version: "11.22", url: "https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.22/wine-staging-11.22-macos-x64.tar.xz",
                                             sha256: String(repeating: "c", count: 64))

    func testOnlyCollaboratorsReview() async throws {
        let canReview = try await reviewer.canReview()
        XCTAssertTrue(canReview)
        FakeReviewGitHub.canPush = false
        let cannot = try await reviewer.canReview()
        XCTAssertFalse(cannot)
    }

    func testListsPullRequestsThatChangeSourcesOrRecipes() async throws {
        FakeReviewGitHub.pulls = [pull(12, sha: "aaaaaaa1"), pull(13, sha: "bbbbbbb2", title: "Fix a typo in the README")]
        FakeReviewGitHub.files = [12: [["filename": "components/wine/wine-staging.yaml", "status": "modified"]],
                                  13: [["filename": "README.md", "status": "modified"]]]
        let pulls = try await reviewer.pullRequests()
        XCTAssertEqual(pulls.map(\.number), [12])
    }

    func testReadsWhatAPullRequestChanges() async throws {
        let sha = "abcdef1234567890"
        FakeReviewGitHub.pulls = [pull(12, sha: sha)]
        FakeReviewGitHub.files[12] = [["filename": "components/wine/wine-staging.yaml", "status": "modified"],
                                      ["filename": "recipes/my-game/steam.yaml", "status": "added"],
                                      ["filename": "media/my-game/icon.png", "status": "added"]]
        FakeReviewGitHub.contents["nullfx/distiller-recipes|components/wine/wine-staging.yaml|main"] = try staging()
        FakeReviewGitHub.contents["nullfx/distiller-recipes|components/wine/wine-staging.yaml|\(sha)"] = try staging(adding: [newVersion])
        let recipe = Recipe(id: "steam", game: GameInfo(title: "My Game", slug: "my-game"),
                            stack: StackSpec(runner: RunnerRequirement(family: "winehq"), graphics: .dxvk), launch: LaunchSpec(exe: #"C:\Game\game.exe"#))
        FakeReviewGitHub.contents["nullfx/distiller-recipes|recipes/my-game/steam.yaml|\(sha)"] = try RecipeLoader.encode(recipe)

        let pulls = try await reviewer.pullRequests()
        let changes = try await reviewer.changes(in: try XCTUnwrap(pulls.first))
        XCTAssertEqual(changes.commit, sha)
        let source = try XCTUnwrap(changes.sources.first)
        XCTAssertEqual(source.problems, [])
        XCTAssertEqual(source.notable, [], "Only a version added: nothing unusual")
        XCTAssertEqual(source.newVersions, [newVersion])
        XCTAssertEqual(changes.versionsToCheck.map { "\($0.source.tag)@\($0.version.version)" }, ["wine-staging@11.22"])
        XCTAssertEqual(changes.recipes.first?.recipe?.game.title, "My Game")
        XCTAssertEqual(changes.recipes.first?.isNew, true)
        XCTAssertEqual(changes.otherFiles, ["media/my-game/icon.png"])
    }

    func testPointsOutWhatToCheckClosely() throws {
        let published = try XCTUnwrap(ComponentSources.builtIn.first { $0.tag == "wine-staging" })
        var changed = published
        changed.publisher = "Someone Else"
        changed.watch = .init(githubRelease: .init(repository: "someone/wine", asset: published.watch.githubRelease!.asset))
        changed.versions[0].sha256 = String(repeating: "d", count: 64)
        changed.containsD3DMetal = true
        let notes = PullRequestReviewer.notableChanges(from: published, to: changed)
        XCTAssertTrue(notes.contains { $0.contains("Publisher changes") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.contains("watch") })
        XCTAssertTrue(notes.contains { $0.contains("already published") }, "A published version's checksum changed")
        XCTAssertTrue(notes.contains { $0.contains("D3DMetal") })
        XCTAssertTrue(PullRequestReviewer.notableChanges(from: nil, to: published).first?.hasPrefix("A new source") == true)
        let removed = PullRequestReviewer.sourceChange(path: "components/wine/wine-staging.yaml", text: nil, baseText: try published.encoded())
        XCTAssertFalse(removed.problems.isEmpty)
        let broken = PullRequestReviewer.sourceChange(path: "components/wine/x.yaml", text: "schema: 2\ntag: Bad Tag\n", baseText: nil)
        XCTAssertFalse(broken.problems.isEmpty)
        XCTAssertNil(broken.source)
    }

    func testPostsAReviewOnlyForTheCommitTested() async throws {
        FakeReviewGitHub.pulls = [pull(12, sha: "abcdef1")]
        FakeReviewGitHub.heads[12] = "abcdef1"
        try await reviewer.submit(.approve, on: 12, testedCommit: "abcdef1", body: "Tested.")
        XCTAssertEqual(FakeReviewGitHub.reviews.first?["event"] as? String, "APPROVE")
        XCTAssertEqual(FakeReviewGitHub.reviews.first?["commit_id"] as? String, "abcdef1")
        FakeReviewGitHub.heads[12] = "fedcba9"
        do {
            try await reviewer.submit(.approve, on: 12, testedCommit: "abcdef1", body: "Tested.")
            XCTFail("Approved a commit that wasn't tested")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("changed since you tested"), error.localizedDescription)
        }
        XCTAssertEqual(FakeReviewGitHub.reviews.count, 1)
    }

    func testAWorkspaceKeepsTheReviewApart() throws {
        let main = try DistillerEngine(paths: DistillerPaths(root: root.appendingPathComponent("main"), storage: StorageSettings()), hardware: Macs.m3Pro)
        // A build the pull request's sources take libraries from is cloned in, not downloaded again.
        let manifest = ComponentManifest(id: "wine-staging", kind: .wine, version: "11.21", displayName: "Wine Staging 11.21", arch: .x86_64, family: "winehq")
        let directory = main.components.directory(for: manifest)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try main.components.writeManifest(manifest, in: directory)

        let workspace = try ReviewWorkspace(main: main, pullRequest: 12, commit: "abcdef1234567")
        XCTAssertTrue(workspace.engine.paths.root.path.hasPrefix(main.paths.root.appendingPathComponent("Review").path))
        XCTAssertNotEqual(workspace.engine.paths.components, main.paths.components)
        var source = try XCTUnwrap(ComponentSources.builtIn.first { $0.tag == "sikarugir" })
        source.versions.append(.init(version: "12.0", url: "https://github.com/Sikarugir-App/Engines/releases/download/v1.0/WS12WineSikarugir12.0.tar.xz",
                                     sha256: String(repeating: "e", count: 64)))
        try workspace.useSources([source], published: main.publishedSources)
        XCTAssertEqual(workspace.engine.componentSources.source(tag: "sikarugir")?.versions.last?.version, "12.0")
        XCTAssertNil(main.componentSources.source(tag: "sikarugir")?.listedVersion("12.0"), "The player's sources are untouched")
        try workspace.cloneLibraryBuilds(from: main)
        XCTAssertEqual(workspace.engine.components.installed().map(\.id), ["wine-staging@11.21"])
        XCTAssertTrue(main.library.load().isEmpty)

        let result = ComponentCheckResult(source: "sikarugir", version: "12.0", passed: true,
                                          steps: [.init(description: "Downloaded and matched its SHA-256", passed: true)])
        try workspace.record(result)
        XCTAssertEqual(workspace.results, [result])
        let body = ReviewReport.body(commit: "abcdef1234567", checks: workspace.results, recipes: ["Installed My Game."], notes: "Plays well.",
                                     hardware: Macs.m3Pro, distillerVersion: "1.2.0")
        XCTAssertTrue(body.contains("abcdef1"))
        XCTAssertTrue(body.contains("**sikarugir 12.0**: passed"))
        XCTAssertTrue(body.contains("- ✓ Downloaded"))
        XCTAssertTrue(body.contains("Plays well."))

        XCTAssertEqual(ReviewWorkspace.existing(main: main).map(\.pullRequest), [12])
        try ReviewWorkspace.remove(pullRequest: 12, main: main)
        XCTAssertTrue(ReviewWorkspace.existing(main: main).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.engine.paths.components.path), "Its builds go too")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path), "The player's own build stays")
        XCTAssertThrowsError(try ReviewWorkspace(main: main, pullRequest: 1, commit: "../../etc"))
    }
}
