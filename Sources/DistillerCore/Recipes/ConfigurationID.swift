import CryptoKit
import Foundation

/// A recipe's ID, made from what defines it, never typed: the game's slug and a short hash of
/// its configuration, the Wine distribution and pinned version, the graphics layer and pinned
/// version, the winetricks components it installs and its `target`.
///
///     <slug>-<8 hex>          guild-wars-2-3f9a1c07
///     <slug>-<8 hex>-<n>      a variant (n ≥ 2): the same configuration with other settings
///
/// A staged recipe (a game a launcher installs) takes Wine, graphics and winetricks from its
/// bottle stage and adds a `stages=` line naming the stages it uses, so the same game under two
/// Steam setups is two configurations. Recipes without stages keep the seed they had.
///
/// The same configuration made on any Mac gets the same ID. Two different configurations of a
/// game that share the first 8 hex characters use 12. This must compute exactly what the
/// recipes repository's `scripts/configuration_id.py` does; both check
/// `configuration-id-vectors.json` (a copy is in the tests' fixtures).
public enum ConfigurationID {
    public static let seedVersion = 1
    public static let shortLength = 8
    public static let longLength = 12

    /// Every winetricks component the recipe installs (the prefix's and its winetricks steps,
    /// not hardware overlays'), lowercased, once each, sorted.
    public static func winetricks(_ recipe: Recipe) -> [String] {
        winetricks(prefix: recipe.prefix, install: recipe.install)
    }

    /// A bottle stage's winetricks components, as for a recipe.
    public static func winetricks(_ stage: Stage) -> [String] {
        winetricks(prefix: stage.prefix, install: stage.install)
    }

    static func winetricks(prefix: PrefixSpec?, install: [InstallStep]?) -> [String] {
        var verbs = Set((prefix?.winetricks ?? []).map { $0.lowercased() })
        for step in install ?? [] {
            if case .winetricks(let list) = step { verbs.formUnion(list.map { $0.lowercased() }) }
        }
        return verbs.sorted()
    }

    static func targetText(_ target: RecipeTarget?) -> String {
        guard let target else { return "" }
        var parts: [String] = []
        if let value = target.minMemoryGB { parts.append("min_memory_gb:\(value)") }
        if let value = target.maxMemoryGB { parts.append("max_memory_gb:\(value)") }
        if let tiers = target.chipTier, !tiers.isEmpty {
            let order = { (tier: String) in RecipeTarget.tiers.firstIndex(of: tier) ?? RecipeTarget.tiers.count }
            parts.append("chip_tier:" + Set(tiers).sorted { order($0) < order($1) }.joined(separator: "|"))
        }
        if let value = target.minGPUCores { parts.append("min_gpu_cores:\(value)") }
        return parts.joined(separator: ",")
    }

    /// The text that's hashed: fixed lines, so both implementations hash the same bytes. A
    /// staged recipe's Wine, graphics and winetricks are its bottle stage's: from `stages` (by
    /// `<slug>/<id>`) when given, else from the recipe itself, as the library keeps it
    /// (`StagedRecipe.resolved` copies them in).
    public static func seed(_ recipe: Recipe, stages: [String: Stage]? = nil) -> String {
        let uses = (recipe.stages ?? []).map(\.uses)
        var stack = recipe.stack
        var verbs = winetricks(recipe)
        if let first = uses.first, let bottle = stages?[first], let bottleStack = bottle.stack {
            stack = bottleStack
            verbs = winetricks(bottle)
        }
        let runner = stack.runner
        var lines = [
            "distiller-configuration \(seedVersion)",
            "game=\(recipe.game.slug)",
            "wine=\(runner.source ?? runner.family)",
            "wine_version=\(runner.version ?? "")",
            "graphics=\(stack.graphics.rawValue)",
            "graphics_version=\(stack.graphicsVersion ?? "")",
            "winetricks=\(verbs.joined(separator: ","))",
            "target=\(targetText(recipe.target))",
        ]
        // A Direct3D wrapper and a Vulkan driver (schema 6) change the configuration; recipes
        // without them keep their IDs.
        for (key, tag, version) in [("wrapper", stack.wrapper, stack.wrapperVersion), ("vulkan_driver", stack.vulkanDriver, stack.vulkanDriverVersion)] {
            if let tag, !tag.isEmpty { lines.append("\(key)=\(tag)" + (version.map { "@\($0)" } ?? "")) }
        }
        if !uses.isEmpty { lines.append("stages=\(uses.joined(separator: ","))") }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func digest(_ recipe: Recipe, stages: [String: Stage]? = nil) -> String {
        SHA256.hash(data: Data(seed(recipe, stages: stages).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The configuration's ID (without a variant number).
    public static func make(_ recipe: Recipe, length: Int = shortLength, stages: [String: Stage]? = nil) -> String {
        "\(recipe.game.slug)-\(digest(recipe, stages: stages).prefix(length))"
    }

    /// The hash part and the variant (1 for the configuration itself) of an ID for the game's
    /// slug, or nil if it isn't `<slug>-<hash>[-<n>]`.
    public static func parse(_ id: String, slug: String) -> (hash: String, variant: Int)? {
        let prefix = slug + "-"
        guard id.hasPrefix(prefix) else { return nil }
        let parts = id.dropFirst(prefix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { return nil }
        let hash = String(parts[0])
        guard hash.count == shortLength || hash.count == longLength,
              hash.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return nil }
        guard parts.count == 2 else { return (hash, 1) }
        let number = String(parts[1])
        guard let variant = Int(number), variant >= 2, !number.hasPrefix("0"), number.allSatisfy(\.isNumber) else { return nil }
        return (hash, variant)
    }

    /// The configuration an ID belongs to: the ID without its variant number.
    public static func base(_ id: String, slug: String) -> String? {
        parse(id, slug: slug).map { "\(slug)-\($0.hash)" }
    }

    public static func variant(_ id: String, slug: String) -> Int? {
        parse(id, slug: slug)?.variant
    }

    /// `<base>` for variant 1, `<base>-<n>` otherwise.
    public static func id(base: String, variant: Int) -> String {
        variant <= 1 ? base : "\(base)-\(variant)"
    }

    /// Whether `id` is the recipe's own configuration (any variant of it).
    public static func describes(_ id: String, _ recipe: Recipe, stages: [String: Stage]? = nil) -> Bool {
        guard let parsed = parse(id, slug: recipe.game.slug) else { return false }
        return digest(recipe, stages: stages).hasPrefix(parsed.hash)
    }

    /// The recipe with its configuration ID: unchanged when its ID already names its
    /// configuration (a variant, or the 12-character form after a collision), else the
    /// configuration's 8-character ID. Called whenever a recipe is made or its setup changes.
    public static func assigned(_ recipe: Recipe) -> Recipe {
        guard !describes(recipe.id, recipe) else { return recipe }
        var recipe = recipe
        recipe.id = make(recipe)
        return recipe
    }

    /// The pattern of an ID in links and file names (slug, hash, optional variant).
    public static func isWellFormed(_ id: String) -> Bool {
        id.count <= 82 && id.range(of: #"^[a-z0-9][a-z0-9-]{1,63}-[0-9a-f]{8}([0-9a-f]{4})?(-[1-9][0-9]*)?$"#, options: .regularExpression) != nil
    }
}
