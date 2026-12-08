import Foundation
import XCTest
@testable import DistillerCore

/// Direct3D wrappers and Vulkan drivers: sources that say how they're applied (`apply`), what
/// installing them checks, how a launch puts them to use, and recipes and trials that name them.
final class WrapperAndVulkanDriverTests: XCTestCase {
    var root: URL!
    var engine: DistillerEngine!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-wrappers-\(UUID().uuidString)")
        engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        engine.bottles.deletesToTrash = false
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    static let wrapperYAML = """
    schema: 2
    tag: dgvoodoo2
    kind: wrapper
    name: dgVoodoo2
    publisher: Dege
    homepage: https://github.com/dege-diosg/dgVoodoo2
    license: LicenseRef-dgVoodoo2
    watch:
      github_release:
        repository: dege-diosg/dgVoodoo2
        asset: '^dgVoodoo2_[0-9_]+\\.zip$'
        release: '^v?([0-9]+\\.[0-9]+\\.[0-9]+)$'
    provides:
      accepts: [ddraw, d3d8, d3d9]
      outputs: d3d11
    apply:
      dlls:
        - from: MS/x86
          to: syswow64
          files: [D3D8.dll, D3D9.dll, DDraw.dll]
        - from: MS/x64
          to: system32
          files: [D3D9.dll]
      config:
        - from: dgVoodoo.conf
          to: dgVoodoo/dgVoodoo.conf
          set:
            General.OutputAPI: d3d11_fl11_0
            DirectX.dgVoodooWatermark: 'false'
    versions:
      - version: '2.87.6'
        url: https://github.com/dege-diosg/dgVoodoo2/releases/download/2.87.6/dgVoodoo2_87_6.zip
        sha256: 9afa493396feec7108f42a2d97661eef96bbaac5addf0dfb5cfbc3001cd76a0a
    """

    static let vulkanYAML = """
    schema: 2
    tag: moltenvk
    kind: vulkan
    name: MoltenVK
    publisher: Khronos Group
    homepage: https://github.com/KhronosGroup/MoltenVK
    license: Apache-2.0
    watch:
      github_release:
        repository: KhronosGroup/MoltenVK
        asset: '^MoltenVK-macos\\.tar$'
        release: '^v([0-9]+\\.[0-9]+\\.[0-9]+)$'
    provides:
      arch: universal
    apply:
      icd: MoltenVK/dylib/macOS/MoltenVK_icd.json
    versions:
      - version: '1.4.2'
        url: https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-macos.tar
        sha256: f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e
    """

    var wrapperSource: ComponentSource { get throws { try ComponentSource.decode(yaml: Self.wrapperYAML) } }
    var vulkanSource: ComponentSource { get throws { try ComponentSource.decode(yaml: Self.vulkanYAML) } }

    // MARK: Sources

    func testSourcesSayHowTheyreApplied() throws {
        let wrapper = try wrapperSource
        XCTAssertEqual(wrapper.kind, .wrapper)
        XCTAssertEqual(wrapper.provides.outputs, "d3d11")
        XCTAssertEqual(wrapper.apply?.dllOverrides, ["d3d8": "n", "d3d9": "n", "ddraw": "n"])
        XCTAssertEqual(try vulkanSource.apply?.icd, "MoltenVK/dylib/macOS/MoltenVK_icd.json")
        XCTAssertEqual(try ComponentSource.decode(yaml: try wrapper.encoded()), wrapper, "Round trip")

        func problems(_ change: (inout ComponentSource) -> Void) throws -> [String] {
            var source = try wrapperSource
            change(&source)
            return source.problems
        }
        XCTAssertFalse(try problems { $0.apply?.dlls?[0].from = "../MS/x86" }.isEmpty, "Out of the download")
        XCTAssertFalse(try problems { $0.apply?.dlls?[0].from = "/usr/lib" }.isEmpty)
        XCTAssertFalse(try problems { $0.apply?.dlls?[0].files = ["run.exe"] }.isEmpty, "Only DLLs")
        XCTAssertFalse(try problems { $0.apply?.config?[0].to = "../../windows/win.ini" }.isEmpty, "Only into AppData")
        XCTAssertFalse(try problems { $0.apply?.config?[0].set = ["General.OutputAPI": "x\n[Evil]"] }.isEmpty, "One line")
        XCTAssertFalse(try problems { $0.apply?.dlls = nil }.isEmpty, "A wrapper puts DLLs in the bottle")
        XCTAssertFalse(try problems { $0.provides.outputs = "opengl" }.isEmpty)
        XCTAssertFalse(try problems { $0.apply?.icd = "x.json" }.isEmpty, "A wrapper has no Vulkan driver")
        XCTAssertFalse(try problems { $0.kind = .graphics; $0.provides.backend = .dxmt }.isEmpty, "Only wrappers and drivers apply")
        var vulkan = try vulkanSource
        vulkan.apply?.dlls = wrapper.apply?.dlls
        XCTAssertFalse(vulkan.problems.isEmpty, "A Vulkan driver only names its manifest")
    }

    func testVersionsFromReleaseTags() throws {
        let wrapper = try wrapperSource
        XCTAssertEqual(wrapper.version(of: "dgVoodoo2_87_6.zip", release: "2.87.6"), "2.87.6")
        XCTAssertEqual(wrapper.version(of: "dgVoodoo2_87_5.zip", release: "v2.87.5"), "2.87.5")
        XCTAssertNil(wrapper.version(of: "dgVoodoo2_87_6_dbg.zip", release: "2.87.6"), "The file must match too")
        let vulkan = try vulkanSource
        XCTAssertEqual(vulkan.version(of: "MoltenVK-macos.tar", release: "v1.4.2"), "1.4.2")
        XCTAssertNil(vulkan.version(of: "MoltenVK-macos.tar", release: "v1.4.2-rc1"), "No release candidates")
        // Without a release pattern, the file's name has the version, as before.
        let dxmt = try XCTUnwrap(ComponentSources.builtIn.first { $0.tag == "dxmt" })
        XCTAssertEqual(dxmt.version(of: "dxmt-v0.80-builtin.tar.gz", release: "v0.80"), "0.80")
    }

    // MARK: Settings files and Mach-O

    func testChangesSettingsInAnINIFileAndKeepsTheRest() {
        let text = "; dgVoodoo\r\nVersion = 0x287\r\n\r\n[General]\r\n; OutputAPI: \"d3d11_fl11_0\"\r\nOutputAPI                = bestavailable\r\nAdapters = all\r\n\r\n[DirectX]\r\ndgVoodooWatermark        = true\r\n"
        let changed = INISettings.setting(["General.OutputAPI": "d3d11_fl11_0", "DirectX.dgVoodooWatermark": "false",
                                           "directx.FastVideoMemoryAccess": "true", "Glide.3DfxWatermark": "false"], in: text)
        let lines = changed.components(separatedBy: "\r\n")
        XCTAssertTrue(lines.contains("OutputAPI                = d3d11_fl11_0"), "Changed in place, spacing kept")
        XCTAssertTrue(lines.contains("dgVoodooWatermark        = false"))
        XCTAssertTrue(lines.contains("; OutputAPI: \"d3d11_fl11_0\""), "Comments untouched")
        XCTAssertEqual(lines.firstIndex(of: "FastVideoMemoryAccess = true"), lines.firstIndex(of: "dgVoodooWatermark        = false")! + 1,
                       "A missing key goes at the end of its section")
        XCTAssertTrue(lines.contains("[Glide]") && lines.contains("3DfxWatermark = false"), "A missing section is added")
        XCTAssertFalse(changed.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "Line endings kept")
        XCTAssertEqual(INISettings.setting([:], in: text), text)
    }

    func testReadsMachOArchitectures() {
        func bigEndian(_ values: [UInt32]) -> Data { Data(values.flatMap { value in (0..<4).reversed().map { UInt8(value >> ($0 * 8) & 0xFF) } }) }
        let fat = bigEndian([0xCAFE_BABE, 2, 0x0100_0007, 3, 0x1000, 0x10, 12, 0x0100_000C, 0, 0x2000, 0x10, 14])
        XCTAssertEqual(MachOArchitectures.architectures(header: fat), [.x86_64, .arm64])
        let thinArm = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
        XCTAssertEqual(MachOArchitectures.architectures(header: thinArm), [.arm64])
        XCTAssertEqual(MachOArchitectures.architectures(header: Data("not a library".utf8)), [])
    }

    // MARK: Installing and applying

    /// A download laid out like the release, packed with tar (as Distiller unpacks zips too).
    func archive(_ files: [String: Data]) throws -> URL {
        let folder = root.appendingPathComponent("archive-\(UUID().uuidString)", isDirectory: true)
        for (path, data) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let archive = root.appendingPathComponent("\(UUID().uuidString).tar")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cf", archive.path, "-C", folder.path, "."]
        try tar.run()
        tar.waitUntilExit()
        return archive
    }

    func installWrapper() async throws -> InstalledComponent {
        let source = try wrapperSource
        let download = try archive([
            "MS/x86/D3D8.dll": Data("MZ d3d8 32".utf8), "MS/x86/D3D9.dll": Data("MZ d3d9 32".utf8), "MS/x86/DDraw.dll": Data("MZ ddraw".utf8),
            "MS/x64/D3D9.dll": Data("MZ d3d9 64".utf8),
            "dgVoodoo.conf": Data("[General]\r\nOutputAPI = bestavailable\r\n\r\n[DirectX]\r\ndgVoodooWatermark = true\r\n".utf8),
        ])
        let staging = root.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        return try await EnvironmentSetup(engine: engine).installAppliedArchive(download, source: source, version: source.versions[0], staging: staging)
    }

    func testAWrapperIsInstalledAndPutInTheBottle() async throws {
        let wrapper = try await installWrapper()
        XCTAssertEqual(wrapper.id, "dgvoodoo2@2.87.6")
        XCTAssertEqual(wrapper.manifest.kind, .wrapper)
        XCTAssertEqual(wrapper.manifest.outputs, "d3d11")
        XCTAssertEqual(engine.components.installed().first { $0.manifest.kind == .wrapper }?.manifest.apply, try wrapperSource.apply)

        // A bottle where Wine's own d3d9.dll is in place.
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let syswow64 = prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        try FileManager.default.createDirectory(at: syswow64, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: prefix.appendingPathComponent("drive_c/users/tester"), withIntermediateDirectories: true)
        try Data("wine builtin".utf8).write(to: syswow64.appendingPathComponent("d3d9.dll"))

        let extras = StackExtras(wrapper: wrapper)
        try extras.place(in: prefix, user: "tester")
        XCTAssertEqual(try Data(contentsOf: syswow64.appendingPathComponent("d3d9.dll")), Data("MZ d3d9 32".utf8))
        XCTAssertEqual(try Data(contentsOf: prefix.appendingPathComponent("drive_c/windows/system32/d3d9.dll")), Data("MZ d3d9 64".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: syswow64.appendingPathComponent("ddraw.dll").path))
        let config = try String(contentsOf: prefix.appendingPathComponent("drive_c/users/tester/AppData/Roaming/dgVoodoo/dgVoodoo.conf"), encoding: .utf8)
        XCTAssertTrue(config.contains("OutputAPI = d3d11_fl11_0\r\n"))
        XCTAssertTrue(config.contains("dgVoodooWatermark = false"))
        XCTAssertNoThrow(try extras.place(in: prefix, user: "tester"), "Again before the next launch: nothing to change")

        var environment = ["WINEDLLOVERRIDES": "dxgi=n,b;winemenubuilder.exe="]
        extras.apply(to: &environment)
        XCTAssertEqual(environment["WINEDLLOVERRIDES"], "d3d8=n;d3d9=n;ddraw=n;dxgi=n,b;winemenubuilder.exe=")
        XCTAssertNil(environment["VK_DRIVER_FILES"])
    }

    func testAWrapperMustHaveEveryFileItNames() async throws {
        var source = try wrapperSource
        source.apply?.dlls?[0].files.append("D3DImm.dll")
        let download = try archive(["MS/x86/D3D8.dll": Data(), "MS/x86/D3D9.dll": Data(), "MS/x86/DDraw.dll": Data(),
                                    "MS/x64/D3D9.dll": Data(), "dgVoodoo.conf": Data()])
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        do {
            _ = try await EnvironmentSetup(engine: engine).installAppliedArchive(download, source: source, version: source.versions[0], staging: staging)
            XCTFail("D3DImm.dll isn't in the download")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("D3DImm.dll"))
        }
    }

    func vulkanArchive(_ cpu: UInt32) throws -> URL {
        let fat = Data([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 1] + withUnsafeBytes(of: cpu.bigEndian, Array.init) + [UInt8](repeating: 0, count: 16))
        let manifest = #"{"file_format_version":"1.0.0","ICD":{"library_path":"./libMoltenVK.dylib","api_version":"1.4.0","is_portability_driver":true}}"#
        return try archive(["MoltenVK/dylib/macOS/libMoltenVK.dylib": fat, "MoltenVK/dylib/macOS/MoltenVK_icd.json": Data(manifest.utf8)])
    }

    func testAVulkanDriverIsOfferedAsARegularDriver() async throws {
        let source = try vulkanSource
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        let driver = try await EnvironmentSetup(engine: engine).installAppliedArchive(try vulkanArchive(0x0100_0007), source: source,
                                                                                      version: source.versions[0], staging: staging)
        let extras = StackExtras(vulkan: driver)
        let file = try XCTUnwrap(extras.vulkanDriverFile)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual((json["ICD"] as? [String: Any])?["is_portability_driver"] as? Bool, false,
                       "The loader hides portability drivers from programs that don't ask for them")
        var environment = ["VK_DRIVER_FILES": "/wine/share/vulkan/icd.d/MoltenVK_icd.json"]
        extras.apply(to: &environment)
        XCTAssertEqual(environment["VK_DRIVER_FILES"], file.path, "Instead of the Wine build's")
        XCTAssertEqual(environment["VK_ICD_FILENAMES"], file.path)

        do {
            _ = try await EnvironmentSetup(engine: engine).installAppliedArchive(try vulkanArchive(0x0100_000C), source: source,
                                                                                 version: ComponentSource.Version(version: "9.9", url: source.versions[0].url, sha256: source.versions[0].sha256),
                                                                                 staging: root.appendingPathComponent("staging2", isDirectory: true))
            XCTFail("An arm64-only driver can't load into Wine under Rosetta")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("x86_64"))
        }
    }

    func testATrialWithAVulkanDriverNamesItOnce() {
        let trial = GameTrial(id: "t", bottleID: "b", wine: "sikarugir@10.0_8", family: "sikarugir", graphics: .dxvk,
                              vulkanDriver: "moltenvk@1.4.2", method: .sameBottle)
        XCTAssertEqual(trial.label, "sikarugir 10.0_8 + DXVK + MoltenVK 1.4.2", "Not DXVK + MoltenVK + MoltenVK 1.4.2")
        let plain = GameTrial(id: "t", bottleID: "b", wine: "sikarugir@10.0_8", family: "sikarugir", graphics: .dxvk, method: .sameBottle)
        XCTAssertEqual(plain.label, "sikarugir 10.0_8 + \(GraphicsBackend.dxvk.displayName)")
    }

    // MARK: Recipes, plans and trials

    func recipe(graphics: GraphicsBackend = .dxmt, wrapper: String? = "dgvoodoo2", vulkan: String? = nil) -> Recipe {
        Recipe(id: "gw", game: GameInfo(title: "Guild Wars", slug: "guild-wars"),
               stack: StackSpec(runner: RunnerRequirement(family: "winehq"), graphics: graphics, wrapper: wrapper, vulkanDriver: vulkan),
               launch: LaunchSpec(exe: #"C:\Games\Guild Wars\Gw.exe"#))
    }

    func testARecipeWithAWrapperIsSchema6() throws {
        var recipe = recipe()
        XCTAssertEqual(recipe.requiredSchema, 6)
        XCTAssertEqual(recipe.sharedSchemaVersion, 6, "Older versions refuse it rather than run without it")
        recipe.stack.wrapper = nil
        XCTAssertEqual(recipe.sharedSchemaVersion, Recipe.sharedSchema)

        let yaml = """
        schema: 4
        id: guild-wars-de854400
        game: { title: Guild Wars, slug: guild-wars }
        stack: { runner: { family: crossover }, graphics: dxmt, wrapper: dgvoodoo2, wrapper_version: '2.87.6' }
        launch: { exe: 'C:\\Games\\Guild Wars\\Gw.exe' }
        """
        XCTAssertThrowsError(try RecipeLoader.decode(yaml: yaml), "A wrapper needs schema 6")
        let six = try RecipeLoader.decode(yaml: yaml.replacingOccurrences(of: "schema: 4", with: "schema: 6"))
        XCTAssertEqual(six.stack.wrapper, "dgvoodoo2")
        XCTAssertEqual(six.stack.wrapperVersion, "2.87.6")
        XCTAssertEqual(ConfigurationID.make(six), "guild-wars-de854400", "The repository's vector")
    }

    func testThePlanGetsAWrapperAndTheLaunchNeedsItsOutput() async throws {
        _ = try engine.saveCatalogue(JSONEncoder().encode(ComponentCatalogue(components: ComponentSources.builtIn + [try wrapperSource, try vulkanSource])))
        let plan = engine.componentPlan(for: recipe(graphics: .dxvk, vulkan: "moltenvk"))
        XCTAssertEqual(plan.needs.first { $0.kind == .wrapper }?.download?.version.version, "2.87.6")
        XCTAssertEqual(plan.needs.first { $0.kind == .vulkan }?.download?.source.tag, "moltenvk")
        XCTAssertThrowsError(try engine.stackExtras(for: recipe().stack), "Not installed yet")

        _ = try await installWrapper()
        XCTAssertEqual(engine.componentPlan(for: recipe()).needs.first { $0.kind == .wrapper }?.state, .installed("dgVoodoo2 2.87.6"))
        XCTAssertEqual(try engine.stackExtras(for: recipe().stack).wrapper?.id, "dgvoodoo2@2.87.6")
        XCTAssertTrue(GraphicsBackend.d3dmetal.provides("d3d12"))
        XCTAssertFalse(GraphicsBackend.dxmt.provides("d3d12"), "Only D3DMetal provides Direct3D 12")
        XCTAssertTrue(GraphicsBackend.wined3d.provides("d3d11"))
    }

    func testATrialCanUseAWrapper() async throws {
        let wine = ComponentManifest(id: "wine-staging", kind: .wine, version: "11.21", displayName: "Wine Staging 11.21", arch: .x86_64, family: "winehq")
        let wineDirectory = engine.components.directory(for: wine)
        try FileManager.default.createDirectory(at: wineDirectory.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try engine.components.writeManifest(wine, in: wineDirectory)
        _ = try await installWrapper()
        let bottle = Bottle(id: "guild-wars", name: "guild-wars", wine: "wine-staging@11.21", createdAt: Date())
        try FileManager.default.createDirectory(at: engine.bottles.prefix(of: bottle), withIntermediateDirectories: true)
        try engine.bottles.save(bottle)
        let game = Game(id: "guild-wars", title: "Guild Wars", bottleID: bottle.id, recipe: recipe(graphics: .wined3d, wrapper: nil))
        try engine.library.upsert(game)

        let choice = try XCTUnwrap(engine.trialWines().first { $0.id == "wine-staging@11.21" })
        XCTAssertTrue(engine.trialExtras(.wrapper).contains { $0.id == "dgvoodoo2" }, "The newest")
        XCTAssertTrue(engine.trialExtras(.wrapper).contains { $0.id == "dgvoodoo2@2.87.6" && $0.isInstalled })
        let trial = try await engine.createTrial(for: game, wine: choice, graphics: .wined3d, wrapper: "dgvoodoo2")
        XCTAssertEqual(trial.wrapper, "dgvoodoo2@2.87.6", "The version it installed")
        XCTAssertTrue(trial.label.hasSuffix("+ dgVoodoo2 2.87.6"))
        let played = engine.trialGame(game, trial)
        XCTAssertEqual(played.recipe.stack.wrapper, "dgvoodoo2")
        XCTAssertEqual(played.recipe.stack.wrapperVersion, "2.87.6")
        XCTAssertEqual(played.recipe.schema, 6)
        XCTAssertEqual(engine.extraIDs(for: played), ["dgvoodoo2@2.87.6"], "Recordings of it are kept apart")
        XCTAssertNil(engine.extraIDs(for: game))

        let used = try engine.useTrial(game, trial)
        XCTAssertEqual(used.recipe.stack.wrapper, "dgvoodoo2")
        XCTAssertNoThrow(try RecipeLoader.validate(used.recipe), "Its schema follows")
    }
}
