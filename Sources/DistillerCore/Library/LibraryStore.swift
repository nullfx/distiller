import Foundation

/// A game in the player's library: the recipe it was installed from, its bottle,
/// and the player's local overrides.
public struct Game: Codable, Identifiable, Equatable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var bottleID: String
    public var recipe: Recipe
    public var overrides: LocalOverrides?
    public var addedAt: Date
    public var lastPlayedAt: Date?
    public var secondsPlayed: Double
    /// True when the player built this game's recipe in Distiller rather than installing
    /// a recipe file or a community recipe. Authored recipes can be edited and submitted.
    public var authored: Bool?
    /// The community pull request for this recipe, once submitted.
    public var submission: RecipeSubmission?
    /// The latest passing community check: the shareable recipe was installed from the public
    /// installer in a fresh bottle and the game ran. Submitting needs one that still matches.
    public var communityCheck: CommunityCheckResult?
    /// The player keeps this recipe for themselves, so the library doesn't suggest sharing it.
    public var justForMe: Bool?
    /// For a game a launcher installed (Steam, Battle.net) in its bottle: which game, and the
    /// library entry of the launcher it belongs to. Its recipe starts it through the launcher.
    public var launchedBy: LauncherLink?
    /// For a launcher's own entry: how to start it on this Mac (Steam: its view and Friends
    /// status). The player's, never part of a recipe.
    public var launcherOptions: LauncherOptions?
    /// For a launcher's own entry: the bottle stage (`<slug>/<id>`) it was set up from or last
    /// matched (`DistillerEngine.bottleStage(for:)`), so its games' recipes name it.
    public var stage: String?
    /// How its bottle got the way it is (`InstallLog`), from 1.3.
    public var installLog: InstallLog?
    /// Steam links as Distiller 1.1 stored them; read once into `launchedBy`.
    var legacySteam: LegacySteamLink?

    struct LegacySteamLink: Codable, Equatable, Sendable, Hashable {
        var appID: String
        var launcherID: String
        var program: String?

        enum CodingKeys: String, CodingKey {
            case program
            case appID = "app_id"
            case launcherID = "launcher_id"
        }
    }

    /// `launchedBy`, or a link stored the earlier, Steam-only way.
    mutating func migrateLauncherLink() {
        if launchedBy == nil, let legacy = legacySteam {
            launchedBy = LauncherLink(kind: .steam, gameID: legacy.appID, launcherID: legacy.launcherID, program: legacy.program)
        }
        legacySteam = nil
    }

    /// The publisher's installer has changed since the recipe was checked (it passed by its
    /// signature, not its checksum): run the community check again to record the new checksum.
    public var installerChanged: Bool?
    /// Set after the game's bottle was rebuilt, until the player keeps the new bottle or
    /// switches back to the old one (`DistillerEngine.rebuild`).
    public var rebuild: Rebuild?
    /// Other setups being tried for the game (another Wine, another graphics layer), each in a
    /// bottle of its own unless it only changes the graphics layer (`DistillerEngine+Trials`).
    public var trials: [GameTrial]?
    /// When Distiller asked to share the game with the community (after its first session), so
    /// it asks once.
    public var shareAskedAt: Date?
    /// Apple's Metal HUD for this game's launches (`MetalHUD`); a choice on this Mac, never in a
    /// recipe. Nil is off.
    public var metalHUD: MetalHUD?

    public struct Rebuild: Codable, Equatable, Sendable, Hashable {
        public var previousBottleID: String
        public var rebuiltAt: Date
        /// When Distiller asked whether the game works in its rebuilt bottle, so it asks once.
        public var askedAt: Date?
        /// The recipe's Wine and graphics layer before a trial setup was used (Switch Back
        /// restores them).
        public var previousStack: StackSpec?
        public var previousGraphicsOverride: GraphicsBackend?
        /// The graphics layer build chosen on this Mac before (`LocalOverrides.graphicsBuild`).
        public var previousGraphicsBuild: String?

        enum CodingKeys: String, CodingKey {
            case previousBottleID = "previous_bottle_id"
            case rebuiltAt = "rebuilt_at"
            case askedAt = "asked_at"
            case previousStack = "previous_stack"
            case previousGraphicsOverride = "previous_graphics_override"
            case previousGraphicsBuild = "previous_graphics_build"
        }

        public init(previousBottleID: String, rebuiltAt: Date, askedAt: Date? = nil,
                    previousStack: StackSpec? = nil, previousGraphicsOverride: GraphicsBackend? = nil) {
            self.previousBottleID = previousBottleID
            self.rebuiltAt = rebuiltAt
            self.askedAt = askedAt
            self.previousStack = previousStack
            self.previousGraphicsOverride = previousGraphicsOverride
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, recipe, overrides, authored, submission, rebuild, trials
        case shareAskedAt = "share_asked_at"
        case metalHUD = "metal_hud"
        case launchedBy = "launched_by"
        case launcherOptions = "launcher_options"
        case stage
        case installLog = "install_log"
        case legacySteam = "steam"
        case installerChanged = "installer_changed"
        case communityCheck = "community_check"
        case justForMe = "just_for_me"
        case bottleID = "bottle_id"
        case addedAt = "added_at"
        case lastPlayedAt = "last_played_at"
        case secondsPlayed = "seconds_played"
    }

    public init(
        id: String,
        title: String,
        bottleID: String,
        recipe: Recipe,
        overrides: LocalOverrides? = nil,
        addedAt: Date = Date(),
        lastPlayedAt: Date? = nil,
        secondsPlayed: Double = 0,
        authored: Bool? = nil,
        submission: RecipeSubmission? = nil,
        communityCheck: CommunityCheckResult? = nil,
        justForMe: Bool? = nil,
        launchedBy: LauncherLink? = nil
    ) {
        self.launchedBy = launchedBy
        self.id = id
        self.title = title
        self.bottleID = bottleID
        // Every recipe in the library carries its configuration ID (`ConfigurationID`).
        self.recipe = ConfigurationID.assigned(recipe)
        self.overrides = overrides
        self.addedAt = addedAt
        self.lastPlayedAt = lastPlayedAt
        self.secondsPlayed = secondsPlayed
        self.authored = authored
        self.submission = submission
        self.communityCheck = communityCheck
        self.justForMe = justForMe
    }

    public var isAuthored: Bool { authored == true }
    public var isJustForMe: Bool { justForMe == true }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A recipe the player sent to the community repository as a pull request.
public struct RecipeSubmission: Codable, Equatable, Sendable {
    /// "owner/name" of the repository the pull request was opened against.
    public var repository: String
    public var pullRequest: Int
    public var url: String
    /// "owner/name" of the repository holding the branch (the player's fork, or the community
    /// repository itself for maintainers), and that branch.
    public var fork: String
    public var branch: String
    /// Repository-relative path of the recipe file, such as "recipes/my-game/d3dmetal.yaml".
    public var recipePath: String
    public var submittedAt: Date
    public var updatedAt: Date?
    /// `CommunityCheck.fingerprint` of the recipe as last sent, so the library can tell
    /// whether the player has changed it since.
    public var recipeFingerprint: String?

    enum CodingKeys: String, CodingKey {
        case repository, url, fork, branch
        case pullRequest = "pull_request"
        case recipePath = "recipe_path"
        case submittedAt = "submitted_at"
        case updatedAt = "updated_at"
        case recipeFingerprint = "recipe_fingerprint"
    }

    public init(
        repository: String, pullRequest: Int, url: String, fork: String, branch: String,
        recipePath: String, submittedAt: Date = Date(), updatedAt: Date? = nil, recipeFingerprint: String? = nil
    ) {
        self.repository = repository
        self.pullRequest = pullRequest
        self.url = url
        self.fork = fork
        self.branch = branch
        self.recipePath = recipePath
        self.submittedAt = submittedAt
        self.updatedAt = updatedAt
        self.recipeFingerprint = recipeFingerprint
    }
}

/// The library is a single JSON file. Move to SQLite only if it ever gets slow.
public final class LibraryStore: @unchecked Sendable {
    public let file: URL
    private let lock = NSLock()

    public init(paths: DistillerPaths) {
        self.file = paths.libraryFile
    }

    public func load() -> [Game] {
        lock.lock()
        defer { lock.unlock() }
        return unlockedLoad()
    }

    public func game(id: String) throws -> Game {
        guard let game = load().first(where: { $0.id == id }) else { throw DistillerError.gameNotFound(id) }
        return game
    }

    public func upsert(_ game: Game) throws {
        lock.lock()
        defer { lock.unlock() }
        // A recipe whose setup changed gets its new configuration's ID (`ConfigurationID`).
        var game = game
        game.recipe = ConfigurationID.assigned(game.recipe)
        var games = unlockedLoad()
        if let index = games.firstIndex(where: { $0.id == game.id }) {
            games[index] = game
        } else {
            games.append(game)
        }
        try unlockedSave(games)
    }

    public func remove(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try unlockedSave(unlockedLoad().filter { $0.id != id })
    }

    private func unlockedLoad() -> [Game] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return ((try? decoder.decode([Game].self, from: data)) ?? [])
            .map { game in var game = game; game.migrateLauncherLink(); return game }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private func unlockedSave(_ games: [Game]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(games).write(to: file, options: .atomic)
    }
}

/// Settings for a launch meant to find out why a game doesn't run. Applied as local
/// overrides for one launch; never saved to a recipe.
public enum DiagnosticLaunch {
    public static let environment: [String: String] = [
        // Errors from every channel, exceptions, module problems, and each DLL as it loads
        // (which shows whether a graphics layer's DLLs were used). fixme lines are mostly noise.
        "WINEDEBUG": "err+all,warn+seh,warn+module,+loaddll,fixme-all",
        // Apple's Metal Performance HUD: visible only when the game presents frames with Metal.
        "MTL_HUD_ENABLED": "1",
    ]
}

/// Settings for a launch whose frame rate is measured. Apple's Metal performance HUD logs
/// each frame's present interval and GPU time to the game's standard error about once a
/// second (`metal-HUD: <first frame>,<a>,<b>,<interval ms>,<gpu ms>,…`); a transparent
/// overlay keeps it out of sight (hiding the HUD stops the logging too). The HUD sees Metal
/// only (D3DMetal, DXMT, DXVK through MoltenVK); for WineD3D, which draws with OpenGL, Wine's
/// `fps` debug channel reports its frame rate about every 1.5 s (`FrameLog.parseWineD3D`).
/// Applied as local overrides for one launch; never saved to a recipe.
/// Apple's Metal Performance HUD in a game's launches. When a program starts with the HUD
/// enabled, macOS gives it a Metal HUD menu (show it, opacity, scale, position, metrics), so the
/// player can turn it up or down while playing. Only what draws with Metal has it: DXMT,
/// D3DMetal and DXVK (through MoltenVK), not WineD3D (OpenGL).
public enum MetalHUD: String, Codable, CaseIterable, Sendable {
    /// Not set (a measured launch still enables it, invisibly, to read frame times).
    case off
    /// Enabled but invisible (opacity 0): the Metal HUD menu is there to show it.
    case available
    /// Enabled and visible, recordings included.
    case shown

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .available: return "Available"
        case .shown: return "Shown"
        }
    }

    /// The variables for a launch in this mode; `measured` adds frame logging (and keeps the HUD
    /// invisible unless it's shown).
    public func environment(measured: Bool) -> [String: String] {
        var env: [String: String] = measured ? MeasuredLaunch.environment : [:]
        switch self {
        case .off: break
        case .available:
            env["MTL_HUD_ENABLED"] = "1"
            env["MTL_HUD_OPACITY"] = "0"
        case .shown:
            env["MTL_HUD_ENABLED"] = "1"
            env["MTL_HUD_OPACITY"] = nil
        }
        return env
    }
}

public enum MeasuredLaunch {
    public static let environment: [String: String] = [
        "MTL_HUD_ENABLED": "1",
        "MTL_HUD_LOG_ENABLED": "1",
        "MTL_HUD_OPACITY": "0",
        "WINEDEBUG": "-all,+fps",
    ]
}

/// A passing community check (`DistillerEngine.runCommunityCheck`).
public struct CommunityCheckResult: Codable, Equatable, Sendable {
    public var checkedAt: Date
    /// The shareable recipe that was installed and run. This is what gets submitted.
    public var recipe: Recipe
    /// `CommunityCheck.fingerprint` of the player's own recipe at the time; a later change
    /// to it (other than notes or name) means checking again.
    public var sourceFingerprint: String
    public var installerSHA256: String
    /// The installer's publisher, from its signature, when it's verified that way (`updates`).
    public var installerSigner: String?
    public var hardwareKey: String
    /// "id@version" of the Wine build and graphics layer it ran with.
    public var wine: String
    public var graphics: String?
    /// Whether the check saved the game's icon (in `DistillerPaths.communityMedia/<game id>/`).
    public var hasIcon: Bool?
    /// File names of the screenshots captured during the test run, in the order taken.
    public var captures: [String]?
    /// The captures the player chose to share, in order; the first is the cover. At most
    /// `CommunityMedia.maxSharedScreenshots`.
    public var sharedCaptures: [String]?
    /// Which captures were taken automatically while the game ran (not by the player).
    public var automaticCaptures: [String]?
    /// The player's recipe when the check started, to say what changed when it's out of
    /// date (`CommunityCheck.changes`). Checks before 1.2.4 don't have it.
    public var sourceRecipe: Recipe?
    /// A launcher's game that passed from its install logs (`StagedCheck`) rather than a run
    /// in a fresh bottle: its launcher was set up from its stage, its launcher installed it,
    /// and it ran. `recipe` is its staged recipe (`DistillerEngine.stagedRecipe`).
    public var fromInstallLog: Bool?

    enum CodingKeys: String, CodingKey {
        case recipe, wine, graphics, captures
        case hasIcon = "has_icon"
        case sharedCaptures = "shared_captures"
        case automaticCaptures = "automatic_captures"
        case sourceRecipe = "source_recipe"
        case fromInstallLog = "from_install_log"
        case checkedAt = "checked_at"
        case sourceFingerprint = "source_fingerprint"
        case installerSHA256 = "installer_sha256"
        case installerSigner = "installer_signer"
        case hardwareKey = "hardware_key"
    }

    public init(
        checkedAt: Date, recipe: Recipe, sourceFingerprint: String, installerSHA256: String, hardwareKey: String, wine: String, graphics: String?,
        hasIcon: Bool? = nil, captures: [String]? = nil, sharedCaptures: [String]? = nil, automaticCaptures: [String]? = nil,
        installerSigner: String? = nil, sourceRecipe: Recipe? = nil
    ) {
        self.sourceRecipe = sourceRecipe
        self.automaticCaptures = automaticCaptures
        self.installerSigner = installerSigner
        self.checkedAt = checkedAt
        self.recipe = recipe
        self.sourceFingerprint = sourceFingerprint
        self.installerSHA256 = installerSHA256
        self.hardwareKey = hardwareKey
        self.wine = wine
        self.graphics = graphics
        self.hasIcon = hasIcon
        self.captures = captures
        self.sharedCaptures = sharedCaptures
    }
}

extension Game {
    /// What sharing the game means: submitting the player's own recipe, or reporting how a
    /// community recipe ran.
    public enum ShareKind: Sendable { case submitRecipe, report }

    public var shareKind: ShareKind {
        isAuthored && submission == nil ? .submitRecipe : .report
    }
}

extension RecipeSubmission {
    /// The ID the recipe was submitted as (its file name): its configuration's, with a variant
    /// number when the community repository already had the configuration.
    public var recipeID: String? {
        guard recipePath.hasSuffix(".yaml"), let name = recipePath.split(separator: "/").last else { return nil }
        return String(name.dropLast(5))
    }
}

extension Game {
    /// The game after a submission: it records it, and its recipe takes the ID it was
    /// submitted as (a variant number, when the configuration was already published), so the
    /// library matches it with the catalogue.
    public func submitted(_ submission: RecipeSubmission) -> Game {
        var game = self
        game.submission = submission
        if let id = submission.recipeID, ConfigurationID.describes(id, game.recipe) {
            game.recipe.id = id
        }
        return game
    }
}
