import Foundation

/// What adding a staged recipe (a game a launcher installs) did.
public enum StagedInstall: Equatable, Sendable {
    /// The launcher already has the game: its entry now has the recipe's own options.
    case alreadyInstalled(Game)
    /// The launcher was asked to install it; it appears under the launcher once installed.
    case requested(launcher: Game)
    /// The launcher can't be asked to (Battle.net): the player installs it there.
    case installInLauncher(launcher: Game)
    /// No launcher in the library runs as the recipe's bottle stage says: set it up first
    /// (`Stage.launcherRecipe`), then add the recipe again.
    case needsLauncher(Stage)
}

extension LauncherKind {
    /// Who the launcher is, for the bottle stages Distiller makes from a library entry.
    public var stageLauncher: Stage.Launcher {
        switch self {
        case .steam: return Stage.Launcher(title: "Steam", slug: "steam", publisher: "Valve", website: "https://store.steampowered.com")
        case .battlenet: return Stage.Launcher(title: "Battle.net", slug: "battle-net", publisher: "Blizzard Entertainment", website: "https://battle.net")
        }
    }

    /// How the launcher installs and starts its games, for its bottle stages. `launcherExe` is
    /// the launcher's program in the bottle.
    public func stageGames(launcherExe: String) -> Stage.Games {
        switch self {
        case .steam:
            return Stage.Games(id: "^[0-9]+$", install: ["steam://install/{id}"], launch: ["-applaunch", "{id}"])
        case .battlenet:
            return Stage.Games(id: "^[A-Za-z0-9_]+$", program: BattleNetLibrary.gameClient(launcherExe: launcherExe), launch: ["--exec=launch {id}"])
        }
    }

    /// The game's ID as the launcher's stage takes it (Battle.net: its launch code, `WoW`).
    public func stageGameID(_ gameID: String) -> String {
        switch self {
        case .steam: return gameID
        case .battlenet: return BattleNetLibrary.launchCode(for: gameID)
        }
    }

    /// Whether a stage's game ID is this library game's.
    public func matches(stageGameID: String, gameID: String) -> Bool {
        stageGameID == gameID || stageGameID.lowercased() == self.stageGameID(gameID).lowercased()
    }
}

extension Stage {
    /// The library recipe that sets up a bottle stage's launcher, as any other recipe is
    /// installed: from its public installer, with the stage's Wine and Windows settings.
    public func launcherRecipe() throws -> Recipe {
        guard kind == .bottle, let stack, let launch else {
            throw DistillerError.invalidRecipe("\(launcher.title)'s stage \(id) doesn't set up a bottle.")
        }
        var recipe = Recipe(
            id: launcher.slug,
            name: name,
            authors: authors,
            notes: notes,
            game: GameInfo(title: launcher.title, slug: launcher.slug, publisher: launcher.publisher, website: launcher.website, installer: installer),
            stack: stack,
            prefix: prefix,
            install: install,
            env: env,
            launch: launch
        )
        recipe.schema = max(Recipe.baseSchema, recipe.requiredSchema)
        return ConfigurationID.assigned(recipe)
    }
}

extension DistillerEngine {
    public var stageStore: StageStore { StageStore(paths: paths) }

    /// The bottle stage a launcher's library entry is: its Wine, graphics and Windows settings
    /// and how it was installed, as it is now. Starts from the stage it was set up from (who
    /// the launcher is, how it starts games), so an unchanged launcher keeps that stage's ID.
    public func bottleStage(for launcher: Game) throws -> Stage {
        guard let kind = launcherKind(of: launcher) else {
            throw DistillerError.setupFailed("\(launcher.title) isn't a launcher Distiller knows.")
        }
        let recipe = launcher.recipe
        guard let launch = recipe.launch else { throw DistillerError.setupFailed("\(launcher.title) has no program to start.") }
        var stage = launcher.stage.flatMap { stageStore.stage($0) }
            ?? Stage(kind: .bottle, launcher: kind.stageLauncher, games: kind.stageGames(launcherExe: launch.exe))
        stage.installer = recipe.game.installer ?? stage.installer
        stage.stack = recipe.stack
        stage.prefix = recipe.prefix
        stage.install = recipe.install
        stage.env = recipe.env
        stage.launch = launch
        stage.name = stage.name ?? recipe.name
        return try stage.identified()
    }

    /// The library entry of the launcher that runs as `stage` says: set up from it, or with
    /// the same content now.
    public func launcherEntry(forBottleStage stage: Stage) -> Game? {
        let entries = launchers()
        if let entry = entries.first(where: { $0.stage == stage.ref }), (try? bottleStage(for: entry).id) == stage.id { return entry }
        return entries.first { (try? bottleStage(for: $0).id) == stage.id }
    }

    /// A launcher game as it's shared: a staged recipe naming its launcher's bottle stage (and
    /// any launch stages it was added with), with only its own options; and the stages, by
    /// `<slug>/<id>`. Its ID is its configuration's (`ConfigurationID.make(_:stages:)`).
    public func stagedRecipe(for game: Game) throws -> (recipe: Recipe, stages: [String: Stage]) {
        guard let link = game.launchedBy, let launcher = try? library.game(id: link.launcherID) else {
            throw DistillerError.setupFailed("\(game.title) isn't a game a launcher in the library installed.")
        }
        let bottle = try bottleStage(for: launcher)
        var stages = [bottle.ref: bottle]
        var uses = [StageUse(uses: bottle.ref, with: StageUse.Inputs(id: link.kind.stageGameID(link.gameID)))]
        let split = launchStages(of: game)
        for (use, stage) in split.stages {
            stages[stage.ref] = stage
            uses.append(use)
        }
        let options = split.options
        var recipe = game.recipe
        recipe.stages = uses
        recipe.game = GameInfo(title: game.title, slug: game.recipe.game.slug)
        // Its own environment: what isn't the launcher's.
        let own = (recipe.env ?? [:]).filter { launcher.recipe.env?[$0.key] != $0.value }
        recipe.env = own.isEmpty ? nil : own
        recipe.overlays = nil
        var launch = LaunchSpec(exe: "", args: options.isEmpty ? nil : options)
        if let program = link.program, let folder = installFolder(of: game), program.lowercased().hasPrefix(folder.lowercased()) {
            launch.program = String(program.dropFirst(folder.count)).replacingOccurrences(of: "\\", with: "/")
        }
        recipe.launch = launch.program == nil && launch.args == nil ? nil : launch
        recipe = StagedRecipe.shared(recipe)
        recipe.schema = recipe.sharedSchemaVersion
        if !ConfigurationID.describes(recipe.id, recipe, stages: stages) {
            recipe.id = ConfigurationID.make(recipe, stages: stages)
        }
        return (recipe, stages)
    }

    /// A launcher game's own launch stages (a launcher it comes with), from the library's
    /// store, and the player's own launch options: its launch arguments without the
    /// launcher's part (`-applaunch <id>`) and the launch stages' (which follow it).
    public func launchStages(of game: Game) -> (stages: [(use: StageUse, stage: Stage)], options: [String]) {
        guard let link = game.launchedBy else { return ([], game.recipe.launch?.args ?? []) }
        var options: [String]
        switch link.kind {
        case .steam: options = Self.steamOptions(appID: link.gameID, in: game.recipe.launch?.args)
        case .battlenet: options = []
        }
        var found: [(use: StageUse, stage: Stage)] = []
        for use in (game.recipe.stages ?? []).dropFirst() {
            guard let stage = stageStore.stage(use.uses), stage.kind == .launch else { continue }
            found.append((use, stage))
            let added = use.with?.skip == true ? (stage.skipArgs ?? []) : (stage.args ?? [])
            if !added.isEmpty, options.starts(with: added) { options.removeFirst(added.count) }
        }
        return (found, options)
    }

    /// Sets the launchers a launcher's game runs through after its own (such as the launcher
    /// a game comes with, started by Steam), and the player's own launch options. Their
    /// arguments go after the launcher's, in order: each stage's, or its skip arguments.
    @discardableResult
    public func setLaunchStages(_ chain: [(stage: Stage, skip: Bool)], options: [String]? = nil, for game: Game) throws -> Game {
        guard let link = game.launchedBy, let launcher = try? library.game(id: link.launcherID) else {
            throw DistillerError.setupFailed("\(game.title) isn't a game a launcher in the library installed.")
        }
        for (stage, skip) in chain {
            guard stage.kind == .launch else { throw DistillerError.invalidRecipe("\(stage.launcher.title) defines a bottle; only a launcher inside the game's bottle can follow \(link.kind.displayName).") }
            if skip, stage.skipArgs == nil { throw DistillerError.invalidRecipe("\(stage.launcher.title) has no arguments to skip it with.") }
            try stageStore.save(stage)
        }
        var updated = (try? library.game(id: game.id)) ?? game
        let own = options ?? launchStages(of: updated).options
        let bottle = try bottleStage(for: launcher)
        let stageArgs = chain.flatMap { $0.skip ? ($0.stage.skipArgs ?? []) : ($0.stage.args ?? []) }
        updated.recipe.stages = chain.isEmpty ? nil
            : [StageUse(uses: bottle.ref, with: StageUse.Inputs(id: link.kind.stageGameID(link.gameID)))]
              + chain.map { StageUse(uses: $0.stage.ref, with: $0.skip ? StageUse.Inputs(skip: true) : nil) }
        let args = Self.launchArguments(kind: link.kind, gameID: link.gameID, recipeArgs: stageArgs + own)
        if updated.recipe.launch == nil { updated.recipe.launch = LaunchSpec(exe: launcher.recipe.launch?.exe ?? "") }
        updated.recipe.launch?.args = args.isEmpty ? nil : args
        updated.recipe.schema = max(Recipe.baseSchema, updated.recipe.requiredSchema)
        updated.recipe = ConfigurationID.assigned(updated.recipe)
        try library.upsert(updated)
        return updated
    }

    /// The game's folder on the Mac, where its launcher installed it.
    public func installFolderURL(of game: Game) -> URL? {
        guard let folder = installFolder(of: game), let bottle = try? bottles.bottle(id: game.bottleID) else { return nil }
        return try? BottlePath.resolve(folder, in: bottles.root(of: bottle))
    }

    /// The folder a launcher installed the game to (Windows path ending in `\`): as linked, or
    /// as the launcher says (entries made before 1.3 didn't keep a Steam game's).
    func installFolder(of game: Game) -> String? {
        guard let link = game.launchedBy else { return nil }
        if let folder = link.folder { return folder }
        guard let launcher = try? library.game(id: link.launcherID), let kind = launcherKind(of: launcher),
              let bottle = try? bottles.bottle(id: launcher.bottleID),
              let clientExe = resolve(launcher.recipe, overrides: launcher.overrides).launch?.exe else { return gameFolder(of: link) }
        let root = bottles.root(of: bottle)
        let item = installedGames(kind: kind, clientExe: clientExe, root: root).first { $0.gameID == link.gameID }
        return item.flatMap { Self.windowsPath(of: $0.folder, root: root) } ?? gameFolder(of: link)
    }

    /// Adds a staged recipe: in the bottle of the launcher that runs as its bottle stage says.
    /// If that launcher has the game, its entry gets the recipe's own options (and stages) at
    /// once; otherwise the launcher is asked to install it and the options are kept until it
    /// appears. With no such launcher in the library, says which bottle stage to set up first.
    /// `request` starts the install in the launcher (tests replace it).
    public func installStagedRecipe(
        _ recipe: Recipe,
        stages: [String: Stage],
        request: ((_ launcher: Game, _ program: String, _ arguments: [String]) throws -> Void)? = nil
    ) throws -> StagedInstall {
        try StagedRecipe.check(recipe, stages: stages)
        guard let first = recipe.stages?.first, let bottle = stages[first.uses], let stageGameID = first.with?.id else {
            throw DistillerError.invalidRecipe("\(recipe.game.title)'s recipe doesn't name its launcher's stage.")
        }
        for stage in stages.values { try stageStore.save(stage) }
        guard var launcher = launcherEntry(forBottleStage: bottle), let kind = launcherKind(of: launcher),
              let launcherExe = resolve(launcher.recipe, overrides: launcher.overrides).launch?.exe else {
            return .needsLauncher(bottle)
        }
        if launcher.stage != bottle.ref {
            launcher.stage = bottle.ref
            try library.upsert(launcher)
        }
        // What the launcher's own arguments are followed by: the launch stages', then the recipe's.
        var pending = recipe
        let bottleArgs = bottle.launchArguments(gameID: stageGameID)
        pending.launch = LaunchSpec(exe: launcherExe, args: Array(StagedRecipe.launchArguments(recipe, stages: stages).dropFirst(bottleArgs.count)),
                                    program: recipe.launch?.program)
        pending.env = StagedRecipe.environment(recipe, stages: stages.filter { $0.key != bottle.ref })
        if pending.env?.isEmpty == true { pending.env = nil }
        pending = try StagedRecipe.resolved(pending, stages: stages)
        pending.launch?.exe = launcherExe
        try savePendingLauncherGame(pending, gameID: stageGameID, launcherID: launcher.id)
        syncLauncherGames()
        if let game = library.load().first(where: { $0.launchedBy?.launcherID == launcher.id && kind.matches(stageGameID: stageGameID, gameID: $0.launchedBy?.gameID ?? "") }) {
            return .alreadyInstalled(game)
        }
        guard let arguments = bottle.installArguments(gameID: stageGameID) else { return .installInLauncher(launcher: launcher) }
        let program = bottle.games?.program ?? launcherExe
        if let request {
            try request(launcher, program, arguments)
        } else {
            _ = try run(program: program, arguments: arguments, inBottle: launcher.bottleID, logged: false)
        }
        return .requested(launcher: launcher)
    }
}

/// Whether a launcher's game can be shared without running the community check again: its
/// launcher's bottle was set up from the bottle stage's recipe (public installer, nothing
/// else run in it), the launcher installed the game, and the game has run with this setup.
public struct StagedCheck: Equatable, Sendable {
    /// The launcher's part: how its bottle got the way it is.
    public var launcher: InstallLog.Provenance
    /// The game's part: installed by its launcher, nothing else run since.
    public var game: InstallLog.Provenance
    /// When it last ran (through its launcher), if it has.
    public var lastPlayed: Date?

    /// Everything a check would prove is in the log: no check needed.
    public var passes: Bool { launcher.isProven && game.isProven && lastPlayed != nil }

    /// Why it doesn't pass, for the player.
    public var problems: [String] {
        var problems: [String] = []
        if case .unknown(let why) = launcher { problems.append("The launcher can't be vouched for: \(why).") }
        if case .unknown(let why) = game { problems.append("The game can't be vouched for: \(why).") }
        if lastPlayed == nil { problems.append("The game hasn't been played with this setup yet.") }
        return problems
    }
}

extension DistillerEngine {
    /// What the install logs say about sharing a launcher's game (`StagedCheck`).
    public func stagedCheck(for game: Game) throws -> StagedCheck {
        guard let link = game.launchedBy, let launcher = try? library.game(id: link.launcherID) else {
            throw DistillerError.setupFailed("\(game.title) isn't a game a launcher in the library installed.")
        }
        return StagedCheck(launcher: launcher.provenance, game: game.provenance, lastPlayed: game.lastPlayedAt)
    }
}

extension DistillerEngine {
    /// Records a launcher game's community check from its install logs (`StagedCheck`): what a
    /// run in a fresh bottle would prove, they already show. The result holds its staged
    /// recipe, keeps screenshots captured earlier, and takes the game's icon from the library.
    @discardableResult
    public func passCheckFromInstallLog(for game: Game) throws -> Game {
        let check = try stagedCheck(for: game)
        guard check.passes else {
            throw DistillerError.setupFailed(check.problems.joined(separator: " "))
        }
        let (recipe, stages) = try stagedRecipe(for: game)
        // Kept, so submitting has them (and the launcher's entry names its stage).
        for stage in stages.values { try stageStore.save(stage) }
        if let bottleRef = recipe.stages?.first?.uses, let link = game.launchedBy, var launcher = try? library.game(id: link.launcherID), launcher.stage != bottleRef {
            launcher.stage = bottleRef
            try library.upsert(launcher)
        }
        var updated = (try? library.game(id: game.id)) ?? game
        let bottle = try bottles.bottle(id: updated.bottleID)
        let previous = updated.communityCheck
        let media = communityMediaFolder(for: updated)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        var hasIcon = false
        if let iconURL = iconURL(for: updated), let data = try? Data(contentsOf: iconURL), let icon = CommunityMedia.icon(from: data) {
            try icon.write(to: media.appendingPathComponent(CommunityMedia.iconFile), options: .atomic)
            hasIcon = true
        }
        var result = CommunityCheckResult(
            checkedAt: Date(), recipe: recipe, sourceFingerprint: CommunityCheck.fingerprint(updated.recipe),
            installerSHA256: "", hardwareKey: hardware.hardwareKey, wine: bottle.wine, graphics: updated.recipe.stack.graphics.rawValue,
            hasIcon: hasIcon, captures: previous?.captures, sharedCaptures: previous?.sharedCaptures, automaticCaptures: previous?.automaticCaptures,
            sourceRecipe: updated.recipe
        )
        result.fromInstallLog = true
        updated.communityCheck = result
        try library.upsert(updated)
        return updated
    }
}
