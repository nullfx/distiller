import Foundation
import XCTest
@testable import DistillerCommunity
@testable import DistillerCore

/// A small in-memory GitHub that answers the REST calls `RecipeSubmitter` makes, by route.
final class FakeGitHub: URLProtocol {
    struct State {
        var login = "octocat"
        var canPush = false
        var forkExists = false
        /// Paths that exist on the community repository's main branch.
        var upstreamFiles: Set<String> = []
        /// Authors of the published recipe, served as its file contents.
        var publishedAuthors: [String] = []
        /// Published recipes by path, served instead of the default one.
        var publishedRecipes: [String: Recipe] = [:]
        var refs: [String: [String: String]] = ["nullfx/distiller-recipes": ["main": "base-sha"]]
        var openPullRequests: Set<Int> = []
        /// Recorded writes: "METHOD /path".
        var writes: [String] = []
        var treeFiles: [String] = []
        /// Tree entries that point at an uploaded blob rather than inline text.
        var treeBlobFiles: [String] = []
        /// Tree entries that remove a file (`sha: null`).
        var treeDeletedFiles: [String] = []
        /// Decoded contents of each uploaded blob, in order.
        var blobs: [Data] = []
        var pullRequestBody: [String: Any] = [:]
    }

    nonisolated(unsafe) static var state = State()
    static let upstream = "nullfx/distiller-recipes"
    static var fork: String { "\(state.login)/distiller-recipes" }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeGitHub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        let body = Self.body(of: request)
        let (status, json) = Self.route(method, path, body)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func repositoryJSON(_ fullName: String, fork: Bool) -> String {
        let owner = fullName.split(separator: "/").first ?? ""
        let parent = fork ? #","parent":{"full_name":"\#(upstream)"}"# : ""
        let permissions = fullName == upstream ? #","permissions":{"admin":false,"push":\#(state.canPush)}"# : ""
        return #"{"full_name":"\#(fullName)","name":"distiller-recipes","owner":{"login":"\#(owner)"},"default_branch":"main","fork":\#(fork)\#(parent)\#(permissions)}"#
    }

    static func route(_ method: String, _ path: String, _ body: [String: Any]) -> (Int, String) {
        if method != "GET" { state.writes.append("\(method) \(path)") }
        let parts = path.split(separator: "/").map(String.init)
        if method == "GET", path == "/user" { return (200, #"{"login":"\#(state.login)"}"#) }
        guard parts.count >= 3, parts[0] == "repos" else { return (404, "{}") }
        let repo = "\(parts[1])/\(parts[2])"
        let rest = Array(parts.dropFirst(3))

        switch (method, rest.first) {
        case ("GET", nil):
            if repo == upstream { return (200, repositoryJSON(upstream, fork: false)) }
            if repo == fork, state.forkExists { return (200, repositoryJSON(fork, fork: true)) }
            return (404, "{}")
        case ("POST", "forks"):
            state.forkExists = true
            state.refs[fork] = ["main": "old-fork-sha"]
            return (202, repositoryJSON(fork, fork: true))
        case ("POST", "merge-upstream"):
            let upstreamMain = state.refs[upstream]?["main"]
            state.refs[repo]?["main"] = upstreamMain
            return (200, "{}")
        case ("GET", "git") where rest.count >= 3 && rest[1] == "ref" && rest[2] == "heads":
            let branch = rest.dropFirst(3).joined(separator: "/")
            guard let sha = state.refs[repo]?[branch] else { return (404, "{}") }
            return (200, #"{"object":{"sha":"\#(sha)"}}"#)
        case ("GET", "git") where rest.count == 3 && rest[1] == "commits":
            return (200, #"{"tree":{"sha":"tree-of-\#(rest[2])"}}"#)
        case ("POST", "git") where rest.count == 2 && rest[1] == "trees":
            let entries = (body["tree"] as? [[String: Any]]) ?? []
            state.treeFiles = entries.compactMap { $0["path"] as? String }
            state.treeBlobFiles = entries.filter { $0["sha"] is String }.compactMap { $0["path"] as? String }
            state.treeDeletedFiles = entries.filter { $0["sha"] is NSNull }.compactMap { $0["path"] as? String }
            return (201, #"{"sha":"new-tree"}"#)
        case ("POST", "git") where rest.count == 2 && rest[1] == "blobs":
            guard body["encoding"] as? String == "base64", let data = (body["content"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return (422, "{}") }
            state.blobs.append(data)
            return (201, #"{"sha":"blob-\#(state.blobs.count)"}"#)
        case ("POST", "git") where rest.count == 2 && rest[1] == "commits":
            return (201, #"{"sha":"new-commit"}"#)
        case ("POST", "git") where rest.count == 2 && rest[1] == "refs":
            let ref = (body["ref"] as? String ?? "").replacingOccurrences(of: "refs/heads/", with: "")
            state.refs[repo, default: [:]][ref] = body["sha"] as? String
            return (201, "{}")
        case ("PATCH", "git"):
            let branch = rest.dropFirst(3).joined(separator: "/")
            state.refs[repo, default: [:]][branch] = body["sha"] as? String
            return (200, "{}")
        case ("GET", "contents"):
            let file = rest.dropFirst().joined(separator: "/")
            guard repo == upstream else { return (404, "{}") }
            // A folder: the files in it.
            let folder = file + "/"
            let children = state.upstreamFiles.filter { $0.hasPrefix(folder) && !$0.dropFirst(folder.count).contains("/") }
            if !children.isEmpty, !state.upstreamFiles.contains(file) {
                let entries = children.sorted().map { #"{"name":"\#($0.dropFirst(folder.count))","type":"file"}"# }
                return (200, "[" + entries.joined(separator: ",") + "]")
            }
            guard state.upstreamFiles.contains(file) else { return (404, "{}") }
            if file.hasPrefix("recipes/") {
                var recipe = state.publishedRecipes[file] ?? RecipeSubmitterTests.baseRecipe()
                if state.publishedRecipes[file] == nil { recipe.authors = state.publishedAuthors }
                let yaml = (try? RecipeLoader.encode(recipe)) ?? ""
                return (200, #"{"encoding":"base64","content":"\#(Data(yaml.utf8).base64EncodedString())"}"#)
            }
            return (200, "{}")
        case ("POST", "pulls"):
            state.pullRequestBody = body
            state.openPullRequests.insert(7)
            return (201, #"{"number":7,"html_url":"https://github.com/\#(upstream)/pull/7","state":"open","head":{"sha":"new-commit"}}"#)
        case ("GET", "pulls"):
            let number = Int(rest.last ?? "") ?? 0
            let open = state.openPullRequests.contains(number)
            return (200, #"{"number":\#(number),"html_url":"https://github.com/\#(upstream)/pull/\#(number)","state":"\#(open ? "open" : "closed")","head":{"sha":"x"}}"#)
        default:
            return (404, "{}")
        }
    }

    static func body(of request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

final class RecipeSubmitterTests: XCTestCase {
    let repository = CommunityRepository(owner: "nullfx", name: "distiller-recipes", oauthClientID: "Ov23.example")

    override func setUp() {
        FakeGitHub.state = FakeGitHub.State()
    }

    private func submitter() -> RecipeSubmitter {
        RecipeSubmitter(repository: repository, token: "gho_test", session: FakeGitHub.session()) { _ in }
    }

    /// The recipe submitted in these tests, as its community check made it.
    static func baseRecipe(authors: [String]? = nil) -> Recipe {
        var draft = RecipeDraft(source: .folder(URL(fileURLWithPath: "/Games/Real Game")), title: "Real Game")
        draft.launchProgram = "Game.exe"
        draft.recipeID = "dxvk"
        draft.publicInstallerURL = "https://cdn.example.com/RealGameSetup.exe"
        draft.authors = authors ?? []
        return draft.makeRecipe()
    }

    private func recipe(authors: [String]? = nil) -> Recipe { Self.baseRecipe(authors: authors) }

    /// The submitted recipe's configuration ID.
    private var id: String { ConfigurationID.make(recipe()) }

    private var details: GameDetails {
        var details = GameDetails(from: recipe())
        details.description = "A real game."
        details.genres = ["rpg"]
        details.releaseYear = 2012
        return details
    }

    /// Writes to the community repository's main branch, which must never happen.
    private var writesToMain: [String] {
        FakeGitHub.state.writes.filter { $0.contains("/repos/\(FakeGitHub.upstream)/git/refs/heads/main") }
    }

    /// A published recipe at recipes/real-game/<id>.yaml: this configuration with other launch
    /// options (a variant), by `authors`.
    /// `args: nil` keeps the submitted recipe's own launch options (the same settings).
    private func publish(_ id: String, authors: [String], args: [String]? = ["-published"], change: (inout Recipe) -> Void = { _ in }) {
        var published = recipe(authors: authors)
        published.id = id
        if let args { published.launch?.args = args }
        change(&published)
        let path = "recipes/real-game/\(id).yaml"
        FakeGitHub.state.upstreamFiles.insert(path)
        FakeGitHub.state.publishedRecipes[path] = published
    }

    func testContributorGoesThroughAFork() async throws {
        let result = try await submitter().submit(recipe(), report: nil, hardware: Macs.m3Pro, previous: nil, game: details)

        XCTAssertTrue(id.hasPrefix("real-game-"), "The recipe goes in as its configuration's ID, not the typed one")
        XCTAssertEqual(result.fork, "octocat/distiller-recipes")
        XCTAssertEqual(result.branch, "recipe/real-game/\(id)")
        XCTAssertEqual(result.recipeID, id)
        XCTAssertTrue(FakeGitHub.state.writes.contains("POST /repos/nullfx/distiller-recipes/forks"))
        XCTAssertNotNil(FakeGitHub.state.refs["octocat/distiller-recipes"]?["recipe/real-game/\(id)"])
        XCTAssertNil(FakeGitHub.state.refs[FakeGitHub.upstream]?["recipe/real-game/\(id)"], "Contributors don't branch upstream")
        XCTAssertEqual(FakeGitHub.state.pullRequestBody["head"] as? String, "octocat:recipe/real-game/\(id)")
        XCTAssertEqual(FakeGitHub.state.pullRequestBody["base"] as? String, "main")
        XCTAssertEqual(Set(FakeGitHub.state.treeFiles), ["recipes/real-game/\(id).yaml", "games/real-game.yaml"], "The new game's file comes with its first recipe")
        XCTAssertEqual(writesToMain, [])
    }

    /// A launcher's game: one pull request with its staged recipe and the stages the
    /// repository doesn't have yet; a stage it has isn't sent again.
    func testAStagedRecipeBringsItsNewStages() async throws {
        let bottle = try Stage(kind: .bottle, launcher: LauncherKind.steam.stageLauncher,
                               installer: PublicInstaller(url: "https://cdn.example.com/SteamSetup.exe", updates: true),
                               stack: StackSpec(runner: RunnerRequirement(family: "sikarugir"), graphics: .d3dmetal),
                               launch: LaunchSpec(exe: SteamLibrary.clientPath),
                               games: LauncherKind.steam.stageGames(launcherExe: SteamLibrary.clientPath)).identified()
        let larian = try Stage(kind: .launch, launcher: Stage.Launcher(title: "Larian Launcher", slug: "larian"),
                               program: "Launcher/LariLauncher.exe", skipArgs: ["--skip-launcher"]).identified()
        let stages = [bottle.ref: bottle, larian.ref: larian]
        var staged = Recipe(schema: 5, id: "x", notes: "Skips the launcher.", game: GameInfo(title: "Real Game", slug: "real-game"),
                            stages: [StageUse(uses: bottle.ref, with: .init(id: "1086940")), StageUse(uses: larian.ref, with: .init(skip: true))],
                            stack: .inherited, launch: LaunchSpec(exe: "", program: "bin/bg3.exe"))
        staged.id = ConfigurationID.make(staged, stages: stages)
        FakeGitHub.state.upstreamFiles.insert(SubmissionPlan.stagePath(larian))

        let result = try await submitter().submit(staged, report: nil, hardware: Macs.m3Pro, previous: nil, game: details, stages: stages)
        XCTAssertEqual(result.recipeID, staged.id, "Its configuration ID, made with its stages")
        XCTAssertEqual(Set(FakeGitHub.state.treeFiles), ["recipes/real-game/\(staged.id).yaml", "games/real-game.yaml", SubmissionPlan.stagePath(bottle)],
                       "The new bottle stage comes along; the published launch stage doesn't")
        let body = FakeGitHub.state.pullRequestBody["body"] as? String ?? ""
        XCTAssertTrue(body.contains("Runs through: Steam"), body)
        XCTAssertTrue(body.contains("for the maintainer's review"), body)
        XCTAssertTrue(body.contains("install log"), body)
        XCTAssertEqual(writesToMain, [])

        // Its stage file is what the repository will check.
        let yaml = try SubmissionPlan.stageYAML(bottle)
        XCTAssertEqual(try StagedRecipe.decodeStage(yaml: yaml), bottle)
    }

    func testPicturesGoInAsBlobs() async throws {
        let icon = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let cover = Data([0xFF, 0xD8, 0xFF, 4, 5, 6])
        let second = Data([0xFF, 0xD8, 0xFF, 7, 8, 9])
        _ = try await submitter().submit(
            recipe(), report: nil, hardware: Macs.m3Pro, previous: nil, game: details,
            media: SubmissionMedia(icon: icon, screenshots: [cover, second])
        )
        XCTAssertEqual(Set(FakeGitHub.state.treeBlobFiles), ["media/real-game/icon.png", "media/real-game/\(id)/1.jpg", "media/real-game/\(id)/2.jpg"])
        XCTAssertEqual(FakeGitHub.state.blobs.count, 3)
        XCTAssertEqual(Set(FakeGitHub.state.blobs), [icon, cover, second])
        XCTAssertEqual(FakeGitHub.state.treeDeletedFiles, [])
        XCTAssertTrue(FakeGitHub.state.writes.contains("POST /repos/octocat/distiller-recipes/git/blobs"), "Blobs go where the branch is")

        // Revising your own recipe: the catalogue's icon for the game is kept; the recipe's
        // screenshots are replaced, and ones beyond the new set are removed.
        FakeGitHub.state = FakeGitHub.State()
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml", "media/real-game/icon.png", "media/real-game/\(id)/2.jpg", "media/real-game/\(id)/3.jpg"]
        publish(id, authors: ["octocat"])
        _ = try await submitter().submit(
            recipe(), report: nil, hardware: Macs.m3Pro, previous: nil, game: nil,
            media: SubmissionMedia(icon: icon, screenshots: [cover])
        )
        XCTAssertEqual(FakeGitHub.state.treeBlobFiles, ["media/real-game/\(id)/1.jpg"])
        XCTAssertEqual(FakeGitHub.state.treeDeletedFiles, ["media/real-game/\(id)/2.jpg", "media/real-game/\(id)/3.jpg"])

        // Without screenshots, published ones are left alone; at most three are sent.
        FakeGitHub.state = FakeGitHub.State()
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml", "media/real-game/\(id)/1.jpg"]
        _ = try await submitter().submit(recipe(), report: nil, hardware: Macs.m3Pro, previous: nil, game: nil)
        XCTAssertEqual(FakeGitHub.state.treeFiles, ["recipes/real-game/\(id).yaml"])
        XCTAssertEqual(SubmissionMedia(screenshots: [cover, cover, cover, second]).screenshots.count, 3)
    }

    func testSubmitsASourceThroughAFork() async throws {
        let source = ComponentSource(
            tag: "sikarugir", kind: .wine, name: "Sikarugir Wine", publisher: "Sikarugir",
            homepage: "https://github.com/Sikarugir-App/Engines", license: "LGPL-2.1-or-later",
            watch: .init(githubRelease: .init(repository: "Sikarugir-App/Engines", asset: #"^WS12WineSikarugir([0-9][0-9._]*)\.tar\.xz$"#)),
            provides: .init(family: "sikarugir", arch: .x86_64), librariesFrom: "wine-staging"
        )
        let notes = SourceCheckNotes(file: "WS12WineSikarugir10.0_8.tar.xz", sha256: String(repeating: "a", count: 64),
                                     librariesFrom: "wine-staging@11.21", librariesAdded: 365, containsD3DMetal: false,
                                     exportsMacDriverFunctions: true, recipe: "Steam")
        _ = try await submitter().submitSource(source, notes: notes)
        XCTAssertEqual(FakeGitHub.state.treeFiles, ["components/wine/sikarugir.yaml"])
        XCTAssertNotNil(FakeGitHub.state.refs["octocat/distiller-recipes"]?["source/wine/sikarugir"])
        XCTAssertEqual(FakeGitHub.state.pullRequestBody["head"] as? String, "octocat:source/wine/sikarugir")
        let body = try XCTUnwrap(FakeGitHub.state.pullRequestBody["body"] as? String)
        XCTAssertTrue(body.contains("Libraries from: `wine-staging`"))
        XCTAssertTrue(body.contains("D3DMetal: not included"))
        XCTAssertEqual(writesToMain, [])

        // A published source isn't replaced from here.
        FakeGitHub.state = FakeGitHub.State()
        FakeGitHub.state.upstreamFiles = ["components/wine/sikarugir.yaml"]
        do {
            _ = try await submitter().submitSource(source, notes: nil)
            XCTFail("Replaced a published source")
        } catch {
            XCTAssertTrue(FakeGitHub.state.writes.isEmpty)
        }
    }

    func testMaintainerBranchesInTheRepositoryItself() async throws {
        FakeGitHub.state.login = "nullfx"
        FakeGitHub.state.canPush = true
        let result = try await submitter().submit(recipe(), report: nil, hardware: Macs.m3Pro, previous: nil, game: details)

        XCTAssertEqual(result.fork, FakeGitHub.upstream)
        XCTAssertFalse(FakeGitHub.state.writes.contains { $0.hasSuffix("/forks") }, "No fork for maintainers")
        XCTAssertEqual(FakeGitHub.state.refs[FakeGitHub.upstream]?["recipe/real-game/\(id)"], "new-commit")
        XCTAssertEqual(FakeGitHub.state.refs[FakeGitHub.upstream]?["main"], "base-sha", "main is untouched")
        XCTAssertEqual(FakeGitHub.state.pullRequestBody["head"] as? String, "recipe/real-game/\(id)")
        XCTAssertEqual(writesToMain, [])
    }

    func testExistingGameIsntRewrittenAndNewGameNeedsDetails() async throws {
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml"]
        _ = try await submitter().submit(recipe(), report: nil, hardware: Macs.m3Pro, previous: nil, game: nil)
        XCTAssertEqual(FakeGitHub.state.treeFiles, ["recipes/real-game/\(id).yaml"])

        FakeGitHub.state = FakeGitHub.State()
        do {
            _ = try await submitter().submit(recipe(), report: nil, hardware: Macs.m3Pro, previous: nil, game: nil)
            XCTFail("A new game needs its details")
        } catch GitHubError.gameDetailsNeeded(let slug) {
            XCTAssertEqual(slug, "real-game")
        }
        var empty = details
        empty.description = " "
        await XCTAssertThrowsErrorAsync(try await self.submitter().submit(self.recipe(), report: nil, hardware: Macs.m3Pro, previous: nil, game: empty))
    }

    func testSameConfigurationWithOtherSettingsBecomesAVariant() async throws {
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml"]
        publish(id, authors: ["someone-else"])
        // Adding yourself to your own copy's authors doesn't make it yours.
        let result = try await submitter().submit(recipe(authors: ["someone-else", "octocat"]), report: nil, hardware: Macs.m3Pro, previous: nil)
        XCTAssertEqual(result.branch, "recipe/real-game/\(id)-2", "Beside the published one, never replacing it")
        XCTAssertEqual(FakeGitHub.state.treeFiles, ["recipes/real-game/\(id)-2.yaml"])
        XCTAssertTrue((FakeGitHub.state.pullRequestBody["title"] as? String ?? "").hasPrefix("Add"))

        // The next free number after the published variants.
        FakeGitHub.state = FakeGitHub.State()
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml"]
        publish(id, authors: ["a"])
        publish("\(id)-2", authors: ["b"], args: ["-two"])
        publish("\(id)-4", authors: ["c"], args: ["-four"])
        let next = try await submitter().target(for: recipe())
        XCTAssertEqual(next.recipeID, "\(id)-5")
        XCTAssertEqual(next.placement, .newVariant(5))

        // A maintainer who isn't an author adds a variant too.
        FakeGitHub.state = FakeGitHub.State()
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml"]
        FakeGitHub.state.login = "nullfx"
        FakeGitHub.state.canPush = true
        publish(id, authors: ["someone-else"])
        let maintained = try await submitter().submit(recipe(authors: ["someone-else"]), report: nil, hardware: Macs.m3Pro, previous: nil)
        XCTAssertEqual(maintained.branch, "recipe/real-game/\(id)-2")
        XCTAssertEqual(writesToMain, [])
    }

    func testTheSameSettingsAreAlreadyPublished() async throws {
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml"]
        publish("\(id)-2", authors: ["someone-else"], args: nil)
        publish(id, authors: ["a"])
        let target = try await submitter().target(for: recipe())
        XCTAssertEqual(target.placement, .alreadyPublished("\(id)-2"))
        XCTAssertFalse(target.canSubmit)
        do {
            _ = try await submitter().submit(recipe(), report: nil, hardware: Macs.m3Pro, previous: nil)
            XCTFail("Submitted a recipe that's already published")
        } catch GitHubError.alreadyPublished(let published) {
            XCTAssertEqual(published, "\(id)-2")
        }
        XCTAssertFalse(FakeGitHub.state.writes.contains { $0.hasSuffix("/pulls") })
    }

    func testRevisingYourOwnVariant() async throws {
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml"]
        publish(id, authors: ["someone-else"])
        publish("\(id)-2", authors: ["octocat"], args: ["-mine"])
        var mine = recipe()
        mine.id = "\(id)-2"
        let result = try await submitter().submit(mine, report: nil, hardware: Macs.m3Pro, previous: nil)
        XCTAssertEqual(result.branch, "recipe/real-game/\(id)-2-update")
        XCTAssertEqual(FakeGitHub.state.treeFiles, ["recipes/real-game/\(id)-2.yaml"])
        XCTAssertTrue((FakeGitHub.state.pullRequestBody["title"] as? String ?? "").hasPrefix("Update"), "\(FakeGitHub.state.pullRequestBody)")
    }

    func testACollisionUsesTwelveCharacters() async throws {
        // Another configuration (another graphics layer) published under this one's 8 characters.
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml"]
        publish(id, authors: ["someone-else"]) { $0.stack.graphics = .dxmt }
        let target = try await submitter().target(for: recipe())
        XCTAssertEqual(target.recipeID, ConfigurationID.make(recipe(), length: ConfigurationID.longLength))
        XCTAssertEqual(target.placement, .newConfiguration)
    }

    func testResubmittingWhileThePullRequestIsOpenUpdatesIt() async throws {
        FakeGitHub.state.upstreamFiles = ["games/real-game.yaml"]
        let first = try await submitter().submit(recipe(), report: nil, hardware: Macs.m3Pro, previous: nil)
        FakeGitHub.state.writes = []
        let second = try await submitter().submit(recipe(), report: nil, hardware: Macs.m3Pro, previous: first)
        XCTAssertEqual(second.pullRequest, first.pullRequest)
        XCTAssertNotNil(second.updatedAt)
        XCTAssertTrue(FakeGitHub.state.writes.contains("PATCH /repos/octocat/distiller-recipes/git/refs/heads/recipe/real-game/\(id)"), "\(FakeGitHub.state.writes)")
        XCTAssertFalse(FakeGitHub.state.writes.contains { $0.hasSuffix("/pulls") }, "No second pull request")
    }

    func testTargetDescribesWhereASubmissionGoes() async throws {
        let contributor = try await submitter().target(for: recipe())
        XCTAssertEqual(contributor, SubmissionTarget(isMaintainer: false, gameExists: false, recipeID: id, placement: .newConfiguration))
        FakeGitHub.state.canPush = true
        let maintainer = try await submitter().target(for: recipe())
        XCTAssertTrue(maintainer.isMaintainer)
    }

    func testTheGameTakesTheSubmittedID() throws {
        let game = Game(id: "real", title: "Real Game", bottleID: "real", recipe: recipe())
        let submission = RecipeSubmission(repository: "nullfx/distiller-recipes", pullRequest: 7, url: "https://x", fork: "octocat/distiller-recipes",
                                          branch: "b", recipePath: "recipes/real-game/\(id)-3.yaml", submittedAt: Date())
        XCTAssertEqual(game.submitted(submission).recipe.id, "\(id)-3")
        XCTAssertEqual(submission.recipeID, "\(id)-3")
    }

    func testGameFileMatchesTheSchemaShape() throws {
        let yaml = try SubmissionPlan.gameYAML(details)
        XCTAssertTrue(yaml.contains("schema: 1"))
        XCTAssertTrue(yaml.contains("release_year: 2012"), "A number, not text")
        XCTAssertTrue(yaml.contains("installer:"))
        XCTAssertFalse(yaml.contains("developer:"), "Empty fields are left out")
        XCTAssertEqual(GameDetails(slug: "x", title: "X", genres: ["nope"], description: "").problems.count, 2)
    }
}

/// `XCTAssertThrowsError` for async expressions.
func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("Expected an error", file: file, line: line)
    } catch {}
}
