import Foundation
import Yams

/// Reading, checking and storing launcher stages, and turning a staged recipe between the form
/// it's shared in (no stack, prefix or install: its bottle stage's) and the form the library
/// keeps (with its bottle stage's stack and Windows settings filled in, and the launcher's
/// program to start).
public enum StagedRecipe {
    /// The stage with its checks: a supported schema, an ID that matches its content, and the
    /// fields its kind needs (and none it mustn't have).
    public static func validate(_ stage: Stage) throws {
        guard stage.schema == Stage.supportedSchema else {
            throw DistillerError.invalidRecipe("stage \(stage.id) uses schema \(stage.schema), but this version of Distiller reads \(Stage.supportedSchema).")
        }
        guard RecipePolicy.isValidSlug(stage.launcher.slug) else {
            throw DistillerError.invalidRecipe("launcher.slug \"\(stage.launcher.slug)\" must be 2–64 lowercase letters, digits or hyphens.")
        }
        guard StageID.isCurrent(stage) else {
            throw DistillerError.invalidRecipe("stage \(stage.id)'s ID doesn't match its content (it's \((try? StageID.make(stage)) ?? "?")).")
        }
        try RecipePolicy.checkEnv(stage.env)
        let scratch = URL(fileURLWithPath: "/distiller-validate/bottle", isDirectory: true)
        switch stage.kind {
        case .bottle:
            guard stage.installer != nil, stage.stack != nil, let launch = stage.launch, let games = stage.games else {
                throw DistillerError.invalidRecipe("bottle stage \(stage.id) needs its launcher's installer, a stack, how to start the launcher (launch) and how it starts its games (games).")
            }
            guard stage.program == nil, stage.args == nil, stage.skipArgs == nil else {
                throw DistillerError.invalidRecipe("bottle stage \(stage.id) has a launch stage's fields (program, args, skip_args).")
            }
            guard (try? NSRegularExpression(pattern: games.id)) != nil else {
                throw DistillerError.invalidRecipe("bottle stage \(stage.id)'s games.id isn't a regular expression.")
            }
            guard games.launch.contains(where: { $0.contains("{id}") }) else {
                throw DistillerError.invalidRecipe("bottle stage \(stage.id) must pass the game's {id} when it starts a game.")
            }
            try RecipePolicy.checkVerbs(stage.prefix?.winetricks ?? [])
            try RecipePolicy.checkDLLOverrides(stage.prefix?.dllOverrides)
            try RecipePolicy.checkRegistry(stage.prefix?.registry)
            _ = try BottlePath.resolve(launch.exe, in: scratch)
            // The install steps get the same checks as a recipe's.
            let asRecipe = Recipe(schema: Recipe.supportedSchema, id: "\(stage.launcher.slug)-check", game: GameInfo(title: stage.launcher.title, slug: stage.launcher.slug),
                                  stack: stage.stack!, prefix: stage.prefix, install: stage.install, launch: launch)
            try RecipeLoader.validate(asRecipe)
        case .launch:
            guard let program = stage.program else {
                throw DistillerError.invalidRecipe("launch stage \(stage.id) needs its launcher's program, in the game's folder.")
            }
            guard stage.installer == nil, stage.stack == nil, stage.prefix == nil, stage.install == nil, stage.launch == nil, stage.games == nil else {
                throw DistillerError.invalidRecipe("launch stage \(stage.id) can only add to its game's launch (program, args, skip_args, env); the bottle is its bottle stage's.")
            }
            try checkGamePath(program)
        }
    }

    /// A path inside a game's folder: no drive, no leading slash, no `..`.
    public static func checkGamePath(_ path: String) throws {
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard !path.isEmpty, path.count <= 300, !path.hasPrefix("/"), !path.hasPrefix("\\"), !path.hasPrefix("~"),
              path.range(of: "^[A-Za-z]:", options: .regularExpression) == nil,
              !parts.contains(where: { $0 == ".." || $0 == "." }) else {
            throw DistillerError.invalidRecipe("\"\(path)\" must be a path inside the game's folder, such as bin/Game.exe.")
        }
    }

    public static func decodeStage(yaml: String) throws -> Stage {
        let stage: Stage
        do {
            stage = try YAMLDecoder().decode(Stage.self, from: yaml)
        } catch let error as DecodingError {
            throw DistillerError.invalidRecipe(RecipeLoader.describe(error))
        }
        try validate(stage)
        return stage
    }

    public static func encodeStage(_ stage: Stage) throws -> String {
        try YAMLEncoder().encode(stage)
    }

    /// The checks a staged recipe gets with its stages: each exists, the first defines the
    /// bottle and no other does, the bottle stage takes the game's ID (one its launcher's IDs
    /// look like) and a launch stage only `skip`, which it must support.
    public static func check(_ recipe: Recipe, stages: [String: Stage]) throws {
        for (position, use) in (recipe.stages ?? []).enumerated() {
            guard use.isWellFormed else {
                throw DistillerError.invalidRecipe("stages[\(position)]: \"\(use.uses)\" isn't <launcher>/<stage id>.")
            }
            guard let stage = stages[use.uses] else {
                throw DistillerError.invalidRecipe("stages[\(position)]: stage \(use.uses) isn't available.")
            }
            switch (position, stage.kind) {
            case (0, .launch):
                throw DistillerError.invalidRecipe("stages[0]: \(stage.launcher.title) is a launch stage; the first stage defines the bottle.")
            case (1..., .bottle):
                throw DistillerError.invalidRecipe("stages[\(position)]: \(stage.launcher.title) defines a bottle; only the first stage can.")
            default:
                break
            }
            let inputs = use.with ?? StageUse.Inputs()
            if stage.kind == .bottle {
                guard inputs.skip == nil else { throw DistillerError.invalidRecipe("stages[\(position)]: skip is for launch stages.") }
                guard let id = inputs.id else {
                    throw DistillerError.invalidRecipe("stages[\(position)]: give the game's \(stage.launcher.title) ID (with: { id: … }).")
                }
                guard stage.accepts(gameID: id) else {
                    throw DistillerError.invalidRecipe("stages[\(position)]: \"\(id)\" isn't a \(stage.launcher.title) game ID.")
                }
            } else {
                guard inputs.id == nil else { throw DistillerError.invalidRecipe("stages[\(position)]: id is for the bottle stage.") }
                if inputs.skip == true, stage.skipArgs == nil {
                    throw DistillerError.invalidRecipe("stages[\(position)]: \(stage.launcher.title) can't be skipped.")
                }
            }
        }
    }

    /// The library's form of a staged recipe: its bottle stage's stack and Windows settings
    /// (every winetricks component the stage installs in `prefix.winetricks`, so the
    /// configuration ID needs nothing else), and the launcher's program to start. Its own
    /// launch arguments, environment and game program stay as they are; the launcher's and any
    /// launch stages' arguments are added when it starts (`launchArguments`).
    public static func resolved(_ recipe: Recipe, stages: [String: Stage]) throws -> Recipe {
        try check(recipe, stages: stages)
        guard let first = recipe.stages?.first, let bottle = stages[first.uses], let stack = bottle.stack, let launcher = bottle.launch else {
            return recipe
        }
        var result = recipe
        result.stack = stack
        var prefix = bottle.prefix ?? PrefixSpec()
        let verbs = ConfigurationID.winetricks(bottle)
        prefix.winetricks = verbs.isEmpty ? nil : verbs
        result.prefix = prefix
        result.install = nil
        result.game.installer = nil
        var launch = recipe.launch ?? LaunchSpec(exe: "")
        launch.exe = launcher.exe
        launch.workingDir = nil
        result.launch = launch
        return result
    }

    /// The form a staged recipe is shared in: no stack, prefix, install or installer (they're
    /// its bottle stage's), and no launcher program (the bottle stage says it).
    public static func shared(_ recipe: Recipe) -> Recipe {
        guard recipe.isStaged else { return recipe }
        var result = recipe
        result.stack = .inherited
        result.prefix = nil
        result.install = nil
        result.game.installer = nil
        if var launch = result.launch {
            launch.exe = ""
            launch.workingDir = nil
            result.launch = launch.program == nil && (launch.args ?? []).isEmpty ? nil : launch
        }
        result.overlays = result.overlays?.map { overlay in
            var overlay = overlay
            overlay.stack = nil
            overlay.registry = nil
            overlay.winetricks = nil
            overlay.appendWinetricks = nil
            overlay.dllOverrides = nil
            return overlay
        }
        return result
    }

    /// What the bottle stage's launcher is started with to run the game: its arguments for
    /// the game, each launch stage's (or its skip arguments), then the recipe's own.
    public static func launchArguments(_ recipe: Recipe, stages: [String: Stage]) -> [String] {
        var arguments: [String] = []
        for (position, use) in (recipe.stages ?? []).enumerated() {
            guard let stage = stages[use.uses] else { continue }
            if position == 0 {
                arguments += stage.launchArguments(gameID: use.with?.id ?? "")
            } else if use.with?.skip == true {
                arguments += stage.skipArgs ?? []
            } else {
                arguments += stage.args ?? []
            }
        }
        return arguments + (recipe.launch?.args ?? [])
    }

    /// The environment the game runs with: the bottle stage's, then each launch stage's, then
    /// the recipe's own (later ones win).
    public static func environment(_ recipe: Recipe, stages: [String: Stage]) -> [String: String] {
        var env: [String: String] = [:]
        for use in recipe.stages ?? [] {
            env.merge(stages[use.uses]?.env ?? [:]) { _, new in new }
        }
        return env.merging(recipe.env ?? [:]) { _, new in new }
    }
}

/// The launcher stages the library's games use, kept as files
/// (`<support>/Stages/<launcher slug>/<stage id>.yaml`), exactly as published or as Distiller
/// made them, so games can start and be shared without the network.
public struct StageStore: Sendable {
    public let root: URL

    public init(paths: DistillerPaths) {
        root = paths.stages
    }

    public init(root: URL) {
        self.root = root
    }

    func file(for ref: String) -> URL? {
        let use = StageUse(uses: ref)
        guard use.isWellFormed else { return nil }
        return root.appendingPathComponent(use.launcherSlug, isDirectory: true).appendingPathComponent("\(use.stageID).yaml")
    }

    public func stage(_ ref: String) -> Stage? {
        guard let url = file(for: ref), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return try? StagedRecipe.decodeStage(yaml: text)
    }

    /// Every stage `recipe` uses that's here, by `<slug>/<id>`.
    public func stages(for recipe: Recipe) -> [String: Stage] {
        var found: [String: Stage] = [:]
        for use in recipe.stages ?? [] {
            if let stage = stage(use.uses) { found[use.uses] = stage }
        }
        return found
    }

    /// Keeps `stage` (checked first); `yaml` is its file as published, if it came from there.
    @discardableResult
    public func save(_ stage: Stage, yaml: String? = nil) throws -> URL {
        try StagedRecipe.validate(stage)
        guard let url = file(for: stage.ref) else { throw DistillerError.invalidRecipe("stage \(stage.ref) has an unexpected ID.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (yaml ?? StagedRecipe.encodeStage(stage)).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public func all() -> [Stage] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return folders.flatMap { folder in
            ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "yaml" }
                .compactMap { stage("\(folder.lastPathComponent)/\($0.deletingPathExtension().lastPathComponent)") }
        }
        .sorted { $0.ref < $1.ref }
    }
}
