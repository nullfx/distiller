import XCTest
@testable import DistillerCore

final class CommandLineToolTests: XCTestCase {
    private var folder: URL!
    private var tool: URL!
    private var link: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cli-\(UUID().uuidString)")
        let helpers = folder.appendingPathComponent("Distiller.app/Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        tool = helpers.appendingPathComponent("distiller")
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        link = folder.appendingPathComponent("bin/distiller")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func testFindsTheToolInTheApp() {
        XCTAssertEqual(CommandLineTool.bundledTool(in: folder.appendingPathComponent("Distiller.app"))?.path, tool.path)
        XCTAssertNil(CommandLineTool.bundledTool(in: folder.appendingPathComponent("Missing.app")))
    }

    func testStatusOfEachKindOfLink() throws {
        XCTAssertEqual(CommandLineTool.status(tool: tool, link: link), .notInstalled)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)

        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)
        XCTAssertEqual(CommandLineTool.status(tool: tool, link: link), .installed)

        let other = folder.appendingPathComponent("Old/Distiller.app/Contents/Helpers/distiller")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        XCTAssertEqual(CommandLineTool.status(tool: tool, link: link), .broken(target: other.path))
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: other)
        XCTAssertEqual(CommandLineTool.status(tool: tool, link: link), .otherDistiller(target: other.path))

        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
        XCTAssertEqual(CommandLineTool.status(tool: tool, link: link), .other(description: "a link to /usr/bin/true"))

        try FileManager.default.removeItem(at: link)
        try Data("someone else's".utf8).write(to: link)
        XCTAssertFalse(CommandLineTool.status(tool: tool, link: link).isDistillersOwn)
    }

    func testInstallsAndUninstallsInAWritableFolder() async throws {
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await CommandLineTool.install(tool: tool, link: link)
        XCTAssertEqual(CommandLineTool.status(tool: tool, link: link), .installed)
        try await CommandLineTool.uninstall(tool: tool, link: link)
        XCTAssertEqual(CommandLineTool.status(tool: tool, link: link), .notInstalled)
    }

    func testLeavesSomeoneElsesFileAlone() async throws {
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: link)
        do {
            try await CommandLineTool.uninstall(tool: tool, link: link)
            XCTFail("removed a file that isn't Distiller's")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path))
    }

    func testQuotesShellWords() {
        XCTAssertEqual(CommandLineTool.quoted("/Volumes/My Games/Distiller.app"), "'/Volumes/My Games/Distiller.app'")
        XCTAssertEqual(CommandLineTool.quoted("it's"), #"'it'\''s'"#)
        let command = CommandLineTool.installCommand(tool: URL(fileURLWithPath: "/Applications/Distiller.app/Contents/Helpers/distiller"),
                                                     link: URL(fileURLWithPath: "/usr/local/bin/distiller"))
        XCTAssertEqual(command, "/bin/mkdir -p '/usr/local/bin' && /bin/ln -sfn '/Applications/Distiller.app/Contents/Helpers/distiller' '/usr/local/bin/distiller'")
    }

    func testReadsPathHelperOutput() {
        let output = #"PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"; export PATH;"# + "\n"
        XCTAssertEqual(CommandLineTool.pathEntries(fromPathHelper: output), ["/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
        XCTAssertEqual(CommandLineTool.pathEntries(fromPathHelper: "nothing"), [])
    }
}
