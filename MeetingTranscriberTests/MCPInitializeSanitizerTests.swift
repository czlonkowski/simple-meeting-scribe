import XCTest
import MCP
@testable import MeetingTranscriber

final class MCPInitializeSanitizerTests: XCTestCase {

    private let nestedExperimental = Data("""
        {"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25",\
        "capabilities":{"experimental":{"vendor/feature":{"enabled":true}},\
        "extensions":{"io.modelcontextprotocol/ui":{"mimeTypes":["text/html"]}}},\
        "clientInfo":{"name":"test-client","version":"1.0.0"}}}
        """.utf8)

    func testNestedExperimentalCapabilitiesAreRemovedAndParamsDecode() throws {
        let sanitized = MCPLocalServer.sanitizedInitializeBody(nestedExperimental)
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: sanitized) as? [String: Any])
        let params = try XCTUnwrap(message["params"] as? [String: Any])
        let capabilities = try XCTUnwrap(params["capabilities"] as? [String: Any])
        XCTAssertNil(capabilities["experimental"])
        XCTAssertNotNil(capabilities["extensions"])

        let paramsData = try JSONSerialization.data(withJSONObject: params)
        XCTAssertNoThrow(try JSONDecoder().decode(Initialize.Parameters.self, from: paramsData))
    }

    func testOtherRequestsPassThroughUnchanged() {
        let body = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"capabilities":{"experimental":{"a":{}}}}}"#.utf8)
        XCTAssertEqual(MCPLocalServer.sanitizedInitializeBody(body), body)
    }
}
