import CryptoKit
import Foundation

/// A launcher stage (distiller-recipes `stages/<launcher slug>/<stage id>.yaml`): one way to
/// run a launcher that game recipes use by reference, like a GitHub Actions `uses:`.
///
/// - A **bottle** stage defines a bottle and the launcher installed in it (Steam, Battle.net):
///   its public installer, Wine and graphics, Windows settings, and how the launcher installs
///   and starts one of its games by ID. Every game that uses it shares that bottle, so only the
///   stage sets anything bottle-wide.
/// - A **launch** stage runs inside a bottle an earlier stage defined: a launcher a game comes
///   with (its program in the game's folder), with arguments that skip it when it can be.
///
/// Its ID is the launcher's slug and a hash of its content (`StageID`), so a changed stage is a
/// new stage. The JSON Schema in distiller-recipes (`schema/stage.schema.json`) is the reference.
public struct Stage: Codable, Equatable, Sendable {
    public static let supportedSchema = 1

    public enum Kind: String, Codable, Sendable {
        case bottle, launch
    }

    public struct Launcher: Codable, Equatable, Hashable, Sendable {
        public var title: String
        public var slug: String
        public var publisher: String?
        public var website: String?

        public init(title: String, slug: String, publisher: String? = nil, website: String? = nil) {
            self.title = title
            self.slug = slug
            self.publisher = publisher
            self.website = website
        }
    }

    /// How a bottle stage's launcher installs and starts one of its games. `{id}` in the
    /// arguments is the game's ID in the launcher (a recipe's `with: { id: … }`).
    public struct Games: Codable, Equatable, Sendable {
        /// A regular expression the launcher's game IDs match, such as `^[0-9]+$`.
        public var id: String
        /// The program that starts and installs games, when it isn't the launcher's own
        /// (`launch.exe`): Battle.net starts games through `Battle.net.exe`.
        public var program: String?
        /// Arguments to the launcher's program that install a game (`steam://install/{id}`).
        public var install: [String]?
        /// Arguments to the launcher's program that start a game (`-applaunch {id}`); the
        /// recipe's own launch arguments follow.
        public var launch: [String]

        public init(id: String, program: String? = nil, install: [String]? = nil, launch: [String]) {
            self.id = id
            self.program = program
            self.install = install
            self.launch = launch
        }
    }

    public var schema: Int
    public var id: String
    public var kind: Kind
    public var name: String?
    public var authors: [String]?
    public var notes: String?
    public var launcher: Launcher
    // A bottle stage's:
    public var installer: PublicInstaller?
    public var stack: StackSpec?
    public var prefix: PrefixSpec?
    public var install: [InstallStep]?
    public var env: [String: String]?
    public var launch: LaunchSpec?
    public var games: Games?
    // A launch stage's:
    /// The launcher's program, in the game's folder.
    public var program: String?
    public var args: [String]?
    public var skipArgs: [String]?

    enum CodingKeys: String, CodingKey {
        case schema, id, kind, name, authors, notes, launcher, installer, stack, prefix, install, env, launch, games, program, args
        case skipArgs = "skip_args"
    }

    public init(
        schema: Int = Stage.supportedSchema,
        id: String = "",
        kind: Kind,
        name: String? = nil,
        authors: [String]? = nil,
        notes: String? = nil,
        launcher: Launcher,
        installer: PublicInstaller? = nil,
        stack: StackSpec? = nil,
        prefix: PrefixSpec? = nil,
        install: [InstallStep]? = nil,
        env: [String: String]? = nil,
        launch: LaunchSpec? = nil,
        games: Games? = nil,
        program: String? = nil,
        args: [String]? = nil,
        skipArgs: [String]? = nil
    ) {
        self.schema = schema
        self.id = id
        self.kind = kind
        self.name = name
        self.authors = authors
        self.notes = notes
        self.launcher = launcher
        self.installer = installer
        self.stack = stack
        self.prefix = prefix
        self.install = install
        self.env = env
        self.launch = launch
        self.games = games
        self.program = program
        self.args = args
        self.skipArgs = skipArgs
    }

    /// `<launcher slug>/<stage id>`, as recipes name it in `uses:`.
    public var ref: String { "\(launcher.slug)/\(id)" }

    /// The stage with its ID made from its content.
    public func identified() throws -> Stage {
        var stage = self
        stage.id = try StageID.make(self)
        return stage
    }

    /// `arguments` with `{id}` replaced by the game's ID.
    public static func substitute(_ arguments: [String], gameID: String) -> [String] {
        arguments.map { $0.replacingOccurrences(of: "{id}", with: gameID) }
    }

    /// The arguments to the bottle stage's launcher that start the game `gameID`.
    public func launchArguments(gameID: String) -> [String] {
        Self.substitute(games?.launch ?? [], gameID: gameID)
    }

    /// The arguments to the bottle stage's launcher that install the game `gameID`, if it says.
    public func installArguments(gameID: String) -> [String]? {
        games?.install.map { Self.substitute($0, gameID: gameID) }
    }

    /// Whether `gameID` is one of this bottle stage's launcher's game IDs.
    public func accepts(gameID: String) -> Bool {
        guard let pattern = games?.id else { return false }
        return gameID.range(of: pattern, options: .regularExpression) != nil
    }
}

/// One stage a recipe uses: `uses: <launcher slug>/<stage id>`, with the game's ID in the
/// launcher (bottle stages) or whether to skip it (launch stages).
public struct StageUse: Codable, Equatable, Hashable, Sendable {
    public struct Inputs: Codable, Equatable, Hashable, Sendable {
        public var id: String?
        public var skip: Bool?

        public init(id: String? = nil, skip: Bool? = nil) {
            self.id = id
            self.skip = skip
        }
    }

    public var uses: String
    public var with: Inputs?

    public init(uses: String, with: Inputs? = nil) {
        self.uses = uses
        self.with = with
    }

    public var launcherSlug: String { String(uses.split(separator: "/").first ?? "") }
    public var stageID: String { String(uses.split(separator: "/").last ?? "") }

    /// `<launcher slug>/<launcher slug>-<8 or 12 hex>`.
    public var isWellFormed: Bool {
        let parts = uses.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, RecipePolicy.isValidSlug(String(parts[0])) else { return false }
        return StageID.parse(String(parts[1]), slug: String(parts[0])) != nil
    }
}

/// A stage's ID: its launcher's slug and the first 8 hex characters of the SHA-256 of its
/// canonical content, without `id`, `name`, `notes` and `authors`. Must compute exactly what
/// distiller-recipes' `scripts/configuration_id.py` (`stage_id`) does; both check
/// `configuration-id-vectors.json`.
public enum StageID {
    static let descriptive: Set<String> = ["id", "name", "notes", "authors"]

    public static func make(_ stage: Stage, length: Int = ConfigurationID.shortLength) throws -> String {
        "\(stage.launcher.slug)-\(try digest(stage).prefix(length))"
    }

    public static func digest(_ stage: Stage) throws -> String {
        SHA256.hash(data: Data(try canonicalContent(stage).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The canonical text of the stage's content (what's hashed).
    public static func canonicalContent(_ stage: Stage) throws -> String {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stage))
        guard var content = object as? [String: Any] else { throw DistillerError.invalidRecipe("a stage didn't encode as an object.") }
        for key in descriptive { content.removeValue(forKey: key) }
        return try canonical(content)
    }

    /// JSON with no spaces, object keys sorted by Unicode code point, strings in UTF-8 with
    /// only `"`, `\` and control characters escaped (`\b \f \n \r \t`, others as `\u00xx`),
    /// integers in decimal, `true`, `false` and `null`: what Python's
    /// `json.dumps(…, ensure_ascii=False)` writes for each string.
    public static func canonical(_ value: Any) throws -> String {
        switch value {
        case is NSNull:
            return "null"
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            guard CFNumberIsFloatType(number) == false else { throw DistillerError.invalidRecipe("a stage can't contain fractions.") }
            return number.stringValue
        case let string as String:
            return quoted(string)
        case let array as [Any]:
            return "[" + (try array.map(canonical).joined(separator: ",")) + "]"
        case let object as [String: Any]:
            let keys = object.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) { $0.value < $1.value } }
            return "{" + (try keys.map { "\(quoted($0)):\(try canonical(object[$0]!))" }.joined(separator: ",")) + "}"
        default:
            throw DistillerError.invalidRecipe("a stage contains a value that can't be hashed (\(type(of: value))).")
        }
    }

    static func quoted(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// The hash part of a stage ID for the launcher's slug, or nil if it isn't `<slug>-<hash>`.
    public static func parse(_ id: String, slug: String) -> String? {
        let prefix = slug + "-"
        guard id.hasPrefix(prefix) else { return nil }
        let hash = String(id.dropFirst(prefix.count))
        guard hash.count == ConfigurationID.shortLength || hash.count == ConfigurationID.longLength,
              hash.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return nil }
        return hash
    }

    /// Whether the stage's ID is the one its content makes.
    public static func isCurrent(_ stage: Stage) -> Bool {
        guard let hash = parse(stage.id, slug: stage.launcher.slug), let digest = try? digest(stage) else { return false }
        return digest.hasPrefix(hash)
    }
}
