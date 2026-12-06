import Foundation

/// Whether a game in the library can be played right now.
public enum GameAvailability: Equatable, Sendable {
    case ready
    /// No program to launch has been chosen yet.
    case needsSetup
    /// Something it needs is missing, such as a disconnected drive. The text says what.
    case unavailable(String)

    public var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

/// Availability and icons for games in the library.
extension DistillerEngine {
    /// Checks the game's storage, bottle and program without starting anything. Cheap enough
    /// to run for every game whenever the library is shown or a drive comes or goes.
    public func availability(of game: Game) -> GameAvailability {
        if let missing = paths.unavailable.first {
            return .unavailable(missing.message)
        }
        guard let bottle = try? bottles.bottle(id: game.bottleID) else {
            return .unavailable("Its bottle (\(game.bottleID)) is missing from \(paths.bottles.path).")
        }
        let resolved = resolve(game.recipe, overrides: game.overrides)
        guard let exe = resolved.launch?.exe else { return .needsSetup }
        guard let link = try? BottlePath.resolve(exe, in: bottles.root(of: bottle)) else {
            return .unavailable("Its launch path \(exe) isn't valid.")
        }
        let program = link.followingSymlinks
        if FileManager.default.fileExists(atPath: program.path) {
            // Last, because a missing drive or folder is the more useful thing to say.
            do {
                _ = try chooseWine(for: resolved, bottle: bottle)
                return .ready
            } catch {
                return .unavailable(error.localizedDescription)
            }
        }
        if let drive = StorageVolume.volumeName(inVolumesPath: program), !FileManager.default.fileExists(atPath: "/Volumes/\(drive)") {
            return .unavailable("It's on “\(drive)”, which isn't connected. Connect the drive to play.")
        }
        if program.path != link.path {
            return .unavailable("Its folder \(program.deletingLastPathComponent().path) can't be found. It may have been moved or renamed.")
        }
        return .unavailable("Its program \(exe) is missing from the bottle.")
    }

    // MARK: Icons

    private func extractedIconURL(for game: Game) -> URL { paths.icons.appendingPathComponent("\(game.id).png") }
    private func customIconURL(for game: Game) -> URL { paths.icons.appendingPathComponent("\(game.id)-custom.png") }

    /// The icon to show: one the player chose, else the one read from the game's program.
    public func iconURL(for game: Game) -> URL? {
        [customIconURL(for: game), extractedIconURL(for: game)].first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func hasCustomIcon(_ game: Game) -> Bool {
        FileManager.default.fileExists(atPath: customIconURL(for: game).path)
    }

    /// Reads the icon from the game's launch program and saves it. Returns nil when the program
    /// can't be reached (for example, its drive is disconnected) or has no icon; an icon
    /// saved earlier is kept in that case.
    @discardableResult
    public func refreshIcon(for game: Game) -> URL? {
        // Needs only the program file, not a Wine build that can run it.
        guard paths.unavailable.isEmpty,
              let bottle = try? bottles.bottle(id: game.bottleID),
              let exe = game.launchedBy?.program ?? resolve(game.recipe, overrides: game.overrides).launch?.exe,
              let program = try? BottlePath.resolve(exe, in: bottles.root(of: bottle)).followingSymlinks,
              let ico = PEIcon.ico(fromExecutable: program),
              let png = PEIcon.png(fromImageData: ico) else { return nil }
        let url = extractedIconURL(for: game)
        do {
            try FileManager.default.createDirectory(at: paths.icons, withIntermediateDirectories: true)
            try png.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// Uses an image (PNG, JPEG, .icns, .ico, …) or another program's icon (.exe) for the game.
    public func setCustomIcon(for game: Game, from source: URL) throws {
        let data = try Data(contentsOf: source)
        let imageData = source.pathExtension.lowercased() == "exe" ? PEIcon.ico(fromExecutableData: data) : data
        guard let imageData, let png = PEIcon.png(fromImageData: imageData) else {
            throw DistillerError.invalidRecipe("no icon or image could be read from \(source.lastPathComponent).")
        }
        try FileManager.default.createDirectory(at: paths.icons, withIntermediateDirectories: true)
        try png.write(to: customIconURL(for: game), options: .atomic)
    }

    /// Goes back to the icon read from the game's program.
    public func removeCustomIcon(for game: Game) throws {
        let url = customIconURL(for: game)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// Removes the game's icons, for when it leaves the library.
    public func removeIcons(for game: Game) {
        try? FileManager.default.removeItem(at: extractedIconURL(for: game))
        try? FileManager.default.removeItem(at: customIconURL(for: game))
        try? FileManager.default.removeItem(at: communityMediaFolder(for: game))
    }

    // MARK: Community check pictures

    /// Replaces the icon a submission shares (the community check's) with one from an image
    /// (PNG, JPEG, .icns, .ico, …) or a program's icon (.exe), such as the game's own when the
    /// check read the launcher's.
    @discardableResult
    public func setCommunityCheckIcon(for game: Game, from source: URL) throws -> Game {
        var updated = (try? library.game(id: game.id)) ?? game
        guard var check = updated.communityCheck else {
            throw DistillerError.setupFailed("Run the community check first: the icon goes with it.")
        }
        let data = try Data(contentsOf: source)
        let imageData = source.pathExtension.lowercased() == "exe" ? PEIcon.ico(fromExecutableData: data) : data
        guard let imageData, let png = PEIcon.png(fromImageData: imageData) ?? (source.pathExtension.lowercased() == "png" ? data : nil),
              let icon = CommunityMedia.icon(from: png) else {
            throw DistillerError.invalidRecipe("no icon or image could be read from \(source.lastPathComponent).")
        }
        let media = communityMediaFolder(for: updated)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try icon.write(to: media.appendingPathComponent(CommunityMedia.iconFile), options: .atomic)
        check.hasIcon = true
        updated.communityCheck = check
        try library.upsert(updated)
        return updated
    }

    func communityMediaFolder(for game: Game) -> URL {
        paths.communityMedia.appendingPathComponent(game.id, isDirectory: true)
    }

    /// The icon saved by the game's last passing community check, if it saved one.
    public func communityCheckIcon(for game: Game) -> URL? {
        guard game.communityCheck?.hasIcon == true else { return nil }
        let url = communityMediaFolder(for: game).appendingPathComponent(CommunityMedia.iconFile)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Every screenshot captured during the game's last passing community check, in order.
    public func communityCheckCaptures(for game: Game) -> [(name: String, url: URL)] {
        let folder = communityMediaFolder(for: game)
        return (game.communityCheck?.captures ?? []).compactMap { name in
            guard !name.contains("/"), !name.hasPrefix(".") else { return nil }
            let url = folder.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? (name, url) : nil
        }
    }

    /// The captures the player chose to share, cover first.
    public func sharedCommunityScreenshots(for game: Game) -> [URL] {
        let captures = communityCheckCaptures(for: game)
        return (game.communityCheck?.sharedCaptures ?? []).compactMap { name in captures.first { $0.name == name }?.url }
    }

    /// Adds screenshots taken while playing the game with its checked recipe (the Submit
    /// window's Capture Screenshots) to its community check's captures, after the earlier
    /// ones, up to `CommunityMedia.maxCaptures` in all. When nothing is chosen to share yet, or
    /// only automatic captures are, the default choice is made again.
    @discardableResult
    public func addCommunityCaptures(_ screenshots: [Data], automatic: [Data] = [], to game: Game) throws -> Game {
        var updated = (try? library.game(id: game.id)) ?? game
        guard CommunityCheck.isCurrent(updated), var check = updated.communityCheck else {
            throw DistillerError.setupFailed("Run the community check for \(game.title) first. Screenshots are shared with it.")
        }
        let folder = communityMediaFolder(for: updated)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var captures = check.captures ?? []
        var automaticCaptures = check.automaticCaptures ?? []
        var number = 1
        for (data, isAutomatic) in screenshots.map({ ($0, false) }) + automatic.map({ ($0, true) }) {
            guard captures.count < CommunityMedia.maxCaptures else { break }
            guard let jpeg = CommunityMedia.screenshot(from: data) else { continue }
            while captures.contains(CommunityMedia.captureFile(number))
                    || FileManager.default.fileExists(atPath: folder.appendingPathComponent(CommunityMedia.captureFile(number)).path) {
                number += 1
            }
            let name = CommunityMedia.captureFile(number)
            try jpeg.write(to: folder.appendingPathComponent(name), options: .atomic)
            captures.append(name)
            if isAutomatic { automaticCaptures.append(name) }
        }
        check.captures = captures.isEmpty ? nil : captures
        check.automaticCaptures = automaticCaptures.isEmpty ? nil : automaticCaptures
        let shared = check.sharedCaptures ?? []
        if shared.allSatisfy(automaticCaptures.contains) {
            check.sharedCaptures = CommunityCheck.defaultSharedCaptures(captures, automatic: automaticCaptures)
        }
        updated.communityCheck = check
        try library.upsert(updated)
        return updated
    }

    /// Removes one of the community check's captures (its file too).
    @discardableResult
    public func removeCommunityCapture(_ name: String, from game: Game) throws -> Game {
        var updated = (try? library.game(id: game.id)) ?? game
        guard var check = updated.communityCheck, check.captures?.contains(name) == true else { return updated }
        if !name.contains("/"), !name.hasPrefix(".") {
            try? FileManager.default.removeItem(at: communityMediaFolder(for: updated).appendingPathComponent(name))
        }
        func without(_ list: [String]?) -> [String]? {
            let kept = (list ?? []).filter { $0 != name }
            return kept.isEmpty ? nil : kept
        }
        check.captures = without(check.captures)
        check.sharedCaptures = without(check.sharedCaptures)
        check.automaticCaptures = without(check.automaticCaptures)
        updated.communityCheck = check
        try library.upsert(updated)
        return updated
    }

    /// Chooses which captures to share and in what order (the first is the cover). Unknown
    /// names are dropped and at most `CommunityMedia.maxSharedScreenshots` are kept.
    @discardableResult
    public func setSharedScreenshots(_ names: [String], for game: Game) throws -> Game {
        var updated = (try? library.game(id: game.id)) ?? game
        guard var check = updated.communityCheck else { return updated }
        let known = Set(check.captures ?? [])
        var chosen: [String] = []
        for name in names where known.contains(name) && !chosen.contains(name) { chosen.append(name) }
        check.sharedCaptures = Array(chosen.prefix(CommunityMedia.maxSharedScreenshots))
        updated.communityCheck = check
        try library.upsert(updated)
        return updated
    }
}
