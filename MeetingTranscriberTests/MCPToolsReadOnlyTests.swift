import XCTest
import MCP
@testable import MeetingTranscriber

final class MCPToolsReadOnlyTests: XCTestCase {

    func testReadOnlyCatalogExcludesWriteTools() {
        let names = Set(MCPTools.definitions(readOnly: true).map(\.name))
        XCTAssertFalse(names.contains("set_tags"))
        XCTAssertTrue(names.isSuperset(of: [
            "list_transcripts", "list_tags", "get_transcript", "get_summary", "get_live_transcript"
        ]))
    }

    func testReadOnlyCatalogOnlyHasToolsMarkedReadOnly() {
        for tool in MCPTools.definitions(readOnly: true) {
            XCTAssertEqual(tool.annotations.readOnlyHint, true, "\(tool.name) is not marked read-only")
        }
    }

    func testFullCatalogStillHasSetTags() {
        XCTAssertTrue(MCPTools.definitions(readOnly: false).contains { $0.name == "set_tags" })
    }

    func testUnknownProtocolVersionHeaderIsDropped() {
        let headers = MCPLocalServer.droppingUnsupportedProtocolVersion([
            "mcp-protocol-version": "2026-07-28",
            "Content-Type": "application/json"
        ])
        XCTAssertEqual(headers, ["Content-Type": "application/json"])
    }

    func testSupportedProtocolVersionHeaderIsKept() {
        let headers = ["MCP-Protocol-Version": "2025-11-25"]
        XCTAssertEqual(MCPLocalServer.droppingUnsupportedProtocolVersion(headers), headers)
    }

    func testReadOnlyHandlerRejectsWriteToolWithoutRunningIt() async {
        let result = await MCPTools.handle(
            name: "set_tags",
            arguments: ["id": .string("does-not-exist"), "tags": .array([.string("x")])],
            readOnly: true
        )
        XCTAssertEqual(result.isError, true)
        guard case .text(let text, _, _) = result.content.first else {
            return XCTFail("Expected a text error")
        }
        XCTAssertTrue(text.contains("read-only"), text)
    }
}
