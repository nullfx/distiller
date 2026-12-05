import XCTest
@testable import DistillerCore

/// Configuration IDs must match distiller-recipes' scripts/configuration_id.py byte for byte:
/// `Fixtures/configuration-id-vectors.json` is that repository's
/// `scripts/configuration-id-vectors.json` (made by `python scripts/configuration_id.py --vectors`).
final class ConfigurationIDTests: XCTestCase {
    struct Vectors: Decodable {
        struct Case: Decodable {
            var recipe: [String: AnyJSON]
            var seed: String
            var id: String
            var longID: String
            enum CodingKeys: String, CodingKey { case recipe, seed, id, longID = "long_id" }
        }
        var seedVersion: Int
        var cases: [Case]
        enum CodingKeys: String, CodingKey { case seedVersion = "seed_version", cases }
    }

    /// A vector's partial recipe as a full one (the seed reads none of the added fields).
    func recipe(_ partial: [String: AnyJSON]) throws -> Recipe {
        var object = partial.mapValues(\.value)
        var game = object["game"] as? [String: Any] ?? [:]
        game["title"] = "Title"
        object["game"] = game
        object["schema"] = 4
        object["id"] = "placeholder"
        return try JSONDecoder().decode(Recipe.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testMatchesTheRecipesRepository() throws {
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: fixtureURL("configuration-id-vectors", "json")))
        XCTAssertEqual(vectors.seedVersion, ConfigurationID.seedVersion)
        XCTAssertGreaterThanOrEqual(vectors.cases.count, 5)
        for item in vectors.cases {
            let recipe = try recipe(item.recipe)
            XCTAssertEqual(ConfigurationID.seed(recipe), item.seed)
            XCTAssertEqual(ConfigurationID.make(recipe), item.id)
            XCTAssertEqual(ConfigurationID.make(recipe, length: ConfigurationID.longLength), item.longID)
        }
    }

    func testSameConfigurationSameID() throws {
        var a = try loadFixtureRecipe("d3dmetal")
        var b = a
        b.prefix?.winetricks = (a.prefix?.winetricks ?? []).reversed().map { $0.uppercased() }
        b.stack.runner.minVersion = "99.0"
        b.launch?.args = ["-other"]
        b.env = ["DXVK_HUD": "1"]
        b.name = "Another name"
        XCTAssertEqual(ConfigurationID.make(a), ConfigurationID.make(b), "Order, case, min_version, launch, env and name aren't the configuration")
        a.stack.graphics = .dxmt
        XCTAssertNotEqual(ConfigurationID.make(a), ConfigurationID.make(b))
        b.target = RecipeTarget(maxMemoryGB: 8)
        XCTAssertNotEqual(ConfigurationID.make(b), ConfigurationID.make(try loadFixtureRecipe("d3dmetal")))
    }

    func testParsesIDs() {
        XCTAssertEqual(ConfigurationID.parse("portal-2-0123abcd", slug: "portal-2")?.variant, 1)
        XCTAssertEqual(ConfigurationID.parse("portal-2-0123abcd-12", slug: "portal-2")?.variant, 12)
        XCTAssertEqual(ConfigurationID.parse("portal-2-0123abcd4567", slug: "portal-2")?.hash, "0123abcd4567")
        XCTAssertEqual(ConfigurationID.base("portal-2-0123abcd-2", slug: "portal-2"), "portal-2-0123abcd")
        for bad in ["portal-2-0123abc", "portal-0123abcd", "portal-2-0123abcd-1", "portal-2-0123abcd-x", "portal-2-0123abcd0", "portal-2-0123abcd-02", "dxvk"] {
            XCTAssertNil(ConfigurationID.parse(bad, slug: "portal-2"), bad)
        }
        XCTAssertTrue(ConfigurationID.isWellFormed("portal-2-0123abcd-2"))
        XCTAssertFalse(ConfigurationID.isWellFormed("dxvk"))
    }

    func testAssignedKeepsVariantsAndReplacesTypedIDs() throws {
        var recipe = try loadFixtureRecipe("d3dmetal")
        recipe.id = "d3dmetal"
        let assigned = ConfigurationID.assigned(recipe)
        XCTAssertEqual(assigned.id, ConfigurationID.make(recipe), "A typed ID becomes the configuration's")
        var variant = assigned
        variant.id += "-3"
        XCTAssertEqual(ConfigurationID.assigned(variant).id, variant.id, "A variant of its own configuration keeps its number")
        variant.stack.graphics = .dxvk
        XCTAssertEqual(ConfigurationID.assigned(variant).id, ConfigurationID.make(variant), "Another configuration gets its own ID, without the old variant number")
    }

    func testTargets() {
        let small = RecipeTarget(maxMemoryGB: 8)
        XCTAssertTrue(small.matches(Macs.m1Air))
        XCTAssertFalse(small.matches(Macs.m3Pro))
        let big = RecipeTarget(minMemoryGB: 16, chipTier: ["Pro", "Max"], minGPUCores: 16)
        XCTAssertTrue(big.matches(Macs.m3Pro))
        XCTAssertFalse(big.matches(Macs.m4NoRosetta), "Base chip")
        XCTAssertEqual(small.summary, "Macs with 8 GB of memory or less")
        XCTAssertEqual(ConfigurationID.targetText(RecipeTarget(maxMemoryGB: 8, chipTier: ["Pro", "Base"], minGPUCores: 8)), "max_memory_gb:8,chip_tier:Base|Pro,min_gpu_cores:8")
    }
}

/// Just enough JSON to read the vectors' partial recipes.
struct AnyJSON: Decodable {
    let value: Any
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let object = try? container.decode([String: AnyJSON].self) { value = object.mapValues(\.value) }
        else if let array = try? container.decode([AnyJSON].self) { value = array.map(\.value) }
        else if let bool = try? container.decode(Bool.self) { value = bool }
        else if let int = try? container.decode(Int.self) { value = int }
        else if let string = try? container.decode(String.self) { value = string }
        else { value = NSNull() }
    }
}
