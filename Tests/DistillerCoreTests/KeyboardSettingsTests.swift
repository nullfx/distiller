import Foundation
import XCTest
@testable import DistillerCore

/// ⌘ as Ctrl (and Option as Alt) in Windows programs: written into the bottle's user.reg, which
/// Wine's macOS driver reads when it starts.
final class KeyboardSettingsTests: XCTestCase {
    let header = """
    WINE REGISTRY Version 2
    ;; All keys relative to REGISTRY\\\\User\\\\S-1-5-21-0-0-0-1000

    #arch=win64

    [Software\\\\Wine\\\\Debug] 1795558146
    #time=1dd7c606c647da0
    "RelayFromExclude"="winex11.drv;winemac.drv"

    [Software\\\\Wine\\\\DllOverrides] 1795558133
    #time=1dd7c6064ad3854

    """
    let key = #"Software\Wine\Mac Driver"#
    let now = Date(timeIntervalSince1970: 1_795_560_000)

    func testAddsTheKeyWhenItIsMissing() {
        let result = UserRegistryFile.setting([("LeftCommandIsCtrl", "y"), ("RightCommandIsCtrl", "y")], key: key, in: header, now: now)
        XCTAssertTrue(result.hasPrefix(header), "Nothing else changes")
        XCTAssertTrue(result.hasSuffix(#"""
        [Software\\Wine\\Mac Driver] 1795560000
        #time=1dd7c64bcf92000
        "LeftCommandIsCtrl"="y"
        "RightCommandIsCtrl"="y"

        """#), result)
        XCTAssertEqual(UserRegistryFile.setting([("LeftCommandIsCtrl", "y"), ("RightCommandIsCtrl", "y")], key: key, in: result, now: now), result,
                       "Setting the same values again changes nothing")
    }

    func testUpdatesAndAddsValuesInAnExistingKey() {
        let existing = header + #"""
        [Software\\Wine\\Mac Driver] 1795558000
        #time=1dd7c6064ad3854
        "LeftCommandIsCtrl"="n"
        "RetinaMode"="y"

        [Software\\Wine\\X11 Driver] 1795558000

        """#
        let result = UserRegistryFile.setting([("LeftCommandIsCtrl", "y"), ("LeftOptionIsAlt", "n")], key: key, in: existing, now: now)
        XCTAssertTrue(result.contains(#"""
        [Software\\Wine\\Mac Driver] 1795558000
        #time=1dd7c6064ad3854
        "LeftCommandIsCtrl"="y"
        "RetinaMode"="y"
        "LeftOptionIsAlt"="n"

        [Software\\Wine\\X11 Driver] 1795558000
        """#), result)
        XCTAssertEqual(result.components(separatedBy: "Mac Driver]").count, 2, "One key, not a second")
    }

    func testWritesTheFileOnlyWhenItExistsAndChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-keyboard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("user.reg")
        XCTAssertFalse(try UserRegistryFile.set([("LeftCommandIsCtrl", "y")], key: key, in: file), "No bottle registry yet")
        try header.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(try UserRegistryFile.set([("LeftCommandIsCtrl", "y")], key: key, in: file))
        XCTAssertFalse(try UserRegistryFile.set([("LeftCommandIsCtrl", "y")], key: key, in: file))

        // The engine writes the player's settings: ⌘ as Ctrl unless turned off, Option as Alt only when on.
        let engine = try DistillerEngine(paths: DistillerPaths(root: root.appendingPathComponent("home"), storage: StorageSettings()), hardware: Macs.m3Pro)
        try header.write(to: file, atomically: true, encoding: .utf8)
        engine.applyKeyboardSettings(to: root)
        var text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains(#""LeftCommandIsCtrl"="y""#) && text.contains(#""RightCommandIsCtrl"="y""#))
        XCTAssertTrue(text.contains(#""LeftOptionIsAlt"="n""#))
        var settings = StorageSettings.load(fromSupportFolder: engine.paths.root)
        settings.commandAsCtrl = false
        settings.optionAsAlt = true
        try settings.save(toSupportFolder: engine.paths.root)
        engine.applyKeyboardSettings(to: root)
        text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains(#""LeftCommandIsCtrl"="n""#) && text.contains(#""RightOptionIsAlt"="y""#))
    }

    // MARK: DPI

    func testWritesAndRemovesADWORD() {
        let desktop = #"Control Panel\Desktop"#
        let added = UserRegistryFile.setting([("LogPixels", .dword(168))], key: desktop, in: header, now: now)
        XCTAssertTrue(added.contains("[Control Panel\\\\Desktop] 1795560000\n#time=1dd7c64bcf92000\n\"LogPixels\"=dword:000000a8\n"), added)
        let changed = UserRegistryFile.setting([("LogPixels", .dword(192))], key: desktop, in: added, now: now)
        XCTAssertTrue(changed.contains("\"LogPixels\"=dword:000000c0"))
        XCTAssertFalse(changed.contains("000000a8"))
        let removed = UserRegistryFile.setting([("LogPixels", .delete)], key: desktop, in: changed, now: now)
        XCTAssertFalse(removed.contains("LogPixels"), "Back to Wine's default")
        XCTAssertTrue(removed.contains("[Control Panel\\\\Desktop]"), "The key stays")
        XCTAssertEqual(UserRegistryFile.setting([("LogPixels", .delete)], key: desktop, in: header, now: now), header,
                       "Nothing to remove: no key is added")
    }

    func testABottlesDPIIsSavedAndWrittenBeforeLaunches() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-dpi-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        let bottle = Bottle(id: "game", name: "game", wine: "wine-staging@11.21", createdAt: Date())
        let prefix = engine.bottles.prefix(of: bottle)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        try engine.bottles.save(bottle)
        try header.write(to: prefix.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)
        let game = Game(id: "game", title: "Game", bottleID: bottle.id, recipe: Recipe(
            id: "game", game: GameInfo(title: "Game", slug: "game"),
            stack: StackSpec(runner: RunnerRequirement(family: "winehq"), graphics: .wined3d), launch: LaunchSpec(exe: #"C:\Game\game.exe"#)))

        XCTAssertEqual(try engine.setDPI(168, for: game).dpi, 168)
        XCTAssertEqual(try engine.bottles.bottle(id: bottle.id).dpi, 168, "Kept in bottle.json")
        XCTAssertTrue(try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8).contains("\"LogPixels\"=dword:000000a8"))
        XCTAssertThrowsError(try engine.setDPI(1000, for: game), "Beyond what Windows offers")
        XCTAssertThrowsError(try engine.setDPI(72, for: game))

        XCTAssertNil(try engine.setDPI(96, for: game).dpi, "96 is the default: nothing kept")
        XCTAssertFalse(try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8).contains("LogPixels"))

        // A bottle without a Distiller DPI keeps whatever it has (set with Wine's own tools).
        let fromWinecfg = UserRegistryFile.setting([("LogPixels", .dword(120))], key: #"Control Panel\Desktop"#, in: header, now: now)
        try fromWinecfg.write(to: prefix.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)
        engine.applyDPI(of: try engine.bottles.bottle(id: bottle.id), to: prefix)
        XCTAssertEqual(try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8), fromWinecfg, "Launches leave it alone")
    }
}
