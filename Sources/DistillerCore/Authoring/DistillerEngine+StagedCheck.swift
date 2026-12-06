import Foundation

extension DistillerEngine {
    /// The full community check for a launcher's game, for when its install logs can't vouch
    /// for it (`StagedCheck`): a bottle copied from elsewhere, programs run in it by hand. In a
    /// new test bottle, Distiller sets the launcher up from its bottle stage alone (its public
    /// installer, Wine and Windows settings), then starts it asking it to install the game.
    /// The player signs in, lets the launcher install the game, starts it, captures
    /// screenshots and says whether it reached its login or menu, in the same panel as any
    /// check (`prompts`). It passes with the game's staged recipe. The test bottle is removed
    /// unless `keepBottle`.
    @discardableResult
    public func runStagedCommunityCheck(
        for game: Game,
        prompts: CommunityCheckPrompts,
        keepBottle: Bool = false,
        progress: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> Game {
        try paths.requireAvailable(.bottles)
        try paths.requireAvailable(.wine)
        let (recipe, stages) = try stagedRecipe(for: game)
        guard let first = recipe.stages?.first, let bottleStage = stages[first.uses], let gameID = first.with?.id else {
            throw DistillerError.invalidRecipe("\(game.title)'s recipe doesn't name its launcher's stage.")
        }
        let launcherRecipe = try bottleStage.launcherRecipe()
        guard InstallLog.isPublic(launcherRecipe), launcherRecipe.game.installer?.url != nil else {
            throw DistillerError.invalidRecipe("\(bottleStage.launcher.title)'s setup has to install it from its publisher's installer link, with nothing of your own, for a check in a new bottle.")
        }
        for stage in stages.values { try stageStore.save(stage) }

        let resolved = resolve(launcherRecipe)
        let stack = try selectStack(for: resolved)
        progress("Creating a test bottle")
        let bottle = try await bottles.makeBottle(name: game.title + Self.communityCheckBottleSuffix, wine: stack.wine, runner: runner)
        let root = bottles.root(of: bottle)
        try? String(ProcessInfo.processInfo.processIdentifier).write(to: root.appendingPathComponent(Self.communityCheckOwnerFile), atomically: true, encoding: .utf8)
        var succeeded = false
        defer {
            if !keepBottle || !succeeded { try? FileManager.default.removeItem(at: root) }
        }

        // The launcher, exactly as its stage sets it up.
        progress("Setting up \(bottleStage.launcher.title) from its installer")
        _ = try await installer.install(resolved, in: bottle, wine: stack.wine, graphics: stack.graphics, supplied: UserSupplied()) { step in
            progress(step.message)
        }
        let prefix = bottles.prefix(of: bottle)
        if let graphics = stack.graphics { try GraphicsPlacer.installPrefixDLLs(graphics, prefix: prefix) }
        guard let launch = resolved.launch else { throw DistillerError.invalidRecipe("\(bottleStage.launcher.title)'s stage doesn't say how to start it.") }
        let program = try BottlePath.resolve(bottleStage.games?.program ?? launch.exe, in: root).followingSymlinks
        guard FileManager.default.fileExists(atPath: program.path) else {
            throw DistillerError.setupFailed("\(bottleStage.launcher.title)'s installer finished, but \(launch.exe) isn't in the test bottle.")
        }
        let environment = WineEnvironment.build(prefix: prefix, wine: stack.wine, graphics: stack.graphics, resolved: resolved)
        // Started asking it to install the game, where it can; otherwise as it is, and the
        // player installs the game in it.
        let arguments = bottleStage.installArguments(gameID: gameID) ?? (launch.args ?? [])
        progress("Starting \(bottleStage.launcher.title). Sign in, let it install \(game.title), start the game, then say so in the Community Check panel.")
        let startedAt = Date().addingTimeInterval(-2)
        let launcherProcess = try runner.launch(
            program: program.path, arguments: arguments, wine: stack.wine, environment: environment,
            workingDirectory: program.deletingLastPathComponent(), logName: "check-\(bottleStage.launcher.slug)"
        )
        let session = CommunityCheckSession(
            title: game.title, startedAt: startedAt,
            suggestedProgramName: recipe.launch?.program.map { ($0.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent },
            driveC: prefix.appendingPathComponent("drive_c", isDirectory: true),
            wine: stack.wine, environment: environment, runner: runner, installer: launcherProcess
        )
        let outcome = await prompts.session(session)
        progress("Stopping everything in the test bottle")
        try? await runner.killAll(wine: stack.wine, environment: environment)
        session.terminateStarted()

        let chosen: ProgramInBottle
        let screenshots: [Data]
        let automatic: [Data]
        switch outcome {
        case .works(let program, let captures, let automaticCaptures):
            chosen = program
            screenshots = captures
            automatic = automaticCaptures
        case .doesNotWork:
            throw DistillerError.setupFailed("The community check didn't pass: \(game.title) didn't reach its login or menu. The recipe can't be submitted until it does.")
        case .cancelled:
            throw DistillerError.setupFailed("The community check was cancelled.")
        }
        var (icon, captures, automaticCaptures) = try saveCheckMedia(
            for: game, program: chosen, screenshots: screenshots, automatic: automatic, prefix: prefix, since: startedAt)
        // The program chosen may be the launcher's own (Steam's icon); the library's icon is
        // the game's, read from its own program.
        if let libraryIcon = iconURL(for: game), let data = try? Data(contentsOf: libraryIcon), let gameIcon = CommunityMedia.icon(from: data) {
            try gameIcon.write(to: communityMediaFolder(for: game).appendingPathComponent(CommunityMedia.iconFile), options: .atomic)
            icon = gameIcon
        }

        var check = CommunityCheckResult(
            checkedAt: Date(),
            recipe: recipe,
            sourceFingerprint: CommunityCheck.fingerprint(game.recipe),
            installerSHA256: "",
            hardwareKey: hardware.hardwareKey,
            wine: stack.wine.manifest.composedFrom?.first ?? stack.wine.id,
            graphics: stack.graphics?.id,
            hasIcon: icon != nil ? true : nil,
            captures: captures.isEmpty ? nil : captures,
            sharedCaptures: CommunityCheck.defaultSharedCaptures(captures, automatic: automaticCaptures),
            automaticCaptures: automaticCaptures.isEmpty ? nil : automaticCaptures,
            sourceRecipe: game.recipe
        )
        check.fromInstallLog = nil
        var updated = (try? library.game(id: game.id)) ?? game
        updated.communityCheck = check
        try library.upsert(updated)
        succeeded = true
        if keepBottle { try? "kept".write(to: root.appendingPathComponent(Self.communityCheckOwnerFile), atomically: true, encoding: .utf8) }
        progress(keepBottle ? "Passed. The test bottle is kept at \(root.path)." : "Passed. The test bottle was removed.")
        return updated
    }
}
