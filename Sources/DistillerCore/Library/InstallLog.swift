import CryptoKit
import Foundation

/// How a bottle (or a launcher's game in it) got the way it is: what Distiller did to it, and
/// anything else run in it. A launcher set up from its recipe, and a game its launcher
/// installed, with nothing else run in the bottle since, are what a community check would
/// prove again, so a staged recipe's check can pass from the log (`InstallLog.provenance`).
/// A bottle made some other way (files copied in, a folder the player chose, programs run in
/// it by hand) needs the full check in a fresh bottle.
public struct InstallLog: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        /// Distiller installed it from its recipe (`DistillerEngine.install`).
        case installed
        /// Distiller rebuilt the bottle from the recipe.
        case rebuilt
        /// Distiller re-applied the recipe's Windows settings to the bottle.
        case reconfigured
        /// The launcher installed it (a launcher's game).
        case installedByLauncher = "installed_by_launcher"
        /// A program was run in the bottle by hand (`distiller run`): anything may have changed.
        case ranProgram = "ran_program"
    }

    public struct Event: Codable, Equatable, Sendable {
        public var date: Date
        public var action: Action
        /// `InstallLog.setupFingerprint` of the recipe it was set up with.
        public var setup: String?
        /// Set up only from the publisher's public installer (no file or folder of the player's).
        public var publicInstaller: Bool?
        /// The program run, for `ranProgram`.
        public var program: String?

        enum CodingKeys: String, CodingKey {
            case date, action, setup, program
            case publicInstaller = "public_installer"
        }

        public init(date: Date = Date(), action: Action, setup: String? = nil, publicInstaller: Bool? = nil, program: String? = nil) {
            self.date = date
            self.action = action
            self.setup = setup
            self.publicInstaller = publicInstaller
            self.program = program
        }
    }

    public var events: [Event]

    public init(events: [Event] = []) {
        self.events = events
    }

    /// What the log proves about a bottle set up with `recipe`.
    public enum Provenance: Equatable, Sendable {
        /// Set up by Distiller from this recipe's public installer, nothing else run since.
        case recipe
        /// Installed by its launcher, nothing else run since.
        case launcher
        /// Installed before Distiller kept logs (1.3), from a recipe with a public installer
        /// and nothing of the player's: taken to be from the recipe.
        case inferred
        /// Something the log can't vouch for (why, for the player).
        case unknown(String)

        public var isProven: Bool {
            switch self {
            case .recipe, .launcher, .inferred: return true
            case .unknown: return false
            }
        }
    }

    /// The setup part of a recipe: what's in the bottle (Wine, graphics, Windows settings,
    /// what's installed and from where), not how the game starts.
    public static func setupFingerprint(_ recipe: Recipe) -> String {
        struct Setup: Encodable {
            var stack: StackSpec
            var prefix: PrefixSpec?
            var install: [InstallStep]?
            var installer: PublicInstaller?
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(Setup(stack: recipe.stack, prefix: recipe.prefix, install: recipe.install, installer: recipe.game.installer))) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether everything a recipe installs comes from its publisher: a public installer, and
    /// no file or folder the player supplies (a download from the publisher's page is fine).
    public static func isPublic(_ recipe: Recipe) -> Bool {
        guard recipe.game.installer != nil else { return false }
        return !(recipe.install ?? []).contains { step in
            switch step {
            case .userFile, .userFolder: return true
            default: return false
            }
        }
    }

    /// What `log` (nil: kept before 1.3) proves about a bottle now set up with `recipe`.
    public static func provenance(of log: InstallLog?, recipe: Recipe, launcherGame: Bool = false) -> Provenance {
        guard let log, !log.events.isEmpty else {
            if launcherGame { return .launcher }
            return isPublic(recipe) ? .inferred : .unknown("it was set up before Distiller kept install logs, from files of your own")
        }
        guard let last = log.events.last(where: { $0.action != .ranProgram }) else {
            return .unknown("programs were run in its bottle by hand")
        }
        if let index = log.events.lastIndex(of: last), log.events[(index + 1)...].contains(where: { $0.action == .ranProgram }) {
            return .unknown("other programs were run in its bottle since it was set up")
        }
        switch last.action {
        case .installedByLauncher:
            return .launcher
        case .installed, .rebuilt, .reconfigured:
            guard last.publicInstaller == true else { return .unknown("it was set up from files or a folder of your own") }
            guard last.setup == setupFingerprint(recipe) else { return .unknown("its setup changed since Distiller set it up") }
            return .recipe
        case .ranProgram:
            return .unknown("programs were run in its bottle by hand")
        }
    }
}

extension Game {
    /// Adds `event` to the game's install log.
    public mutating func log(_ event: InstallLog.Event) {
        var log = installLog ?? InstallLog()
        log.events.append(event)
        // The latest are what count; keep the log short.
        if log.events.count > 50 { log.events.removeFirst(log.events.count - 50) }
        installLog = log
    }

    /// What its install log proves about it now.
    public var provenance: InstallLog.Provenance {
        InstallLog.provenance(of: installLog, recipe: recipe, launcherGame: launchedBy != nil)
    }
}
