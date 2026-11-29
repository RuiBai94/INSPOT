import Foundation
import InspoCore
import Testing
@testable import InspoAgentKit

private struct MockTransport: AgentHTTPTransport {
    let handler: @Sendable (String, String, [URLQueryItem], [String: String], Data?) throws -> (Int, Data)

    func send(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        headers: [String: String],
        body: Data?
    ) async throws -> (statusCode: Int, data: Data) {
        try handler(method, path, queryItems, headers, body)
    }
}

@Suite("InspoAgentKit Tests")
struct InspoAgentTests {

    @Test("AgentProtocol enforces strict loopback host validation")
    func loopbackValidation() {
        #expect(AgentProtocol.isLoopbackHost("127.0.0.1"))
        #expect(AgentProtocol.isLoopbackHost("127.0.0.1:41597"))
        #expect(AgentProtocol.isLoopbackHost("localhost"))
        #expect(AgentProtocol.isLoopbackHost("localhost:41597"))
        #expect(AgentProtocol.isLoopbackHost("::1"))
        #expect(!AgentProtocol.isLoopbackHost("0.0.0.0"))
        #expect(!AgentProtocol.isLoopbackHost("192.168.1.10"))
        #expect(!AgentProtocol.isLoopbackHost("evil.example.com"))
    }

    @Test("Discovery rejects non-loopback INSPO_API_HOST")
    func discoveryRejectsRemoteHost() {
        #expect(throws: AgentClientError.nonLoopbackHost("192.168.1.5")) {
            _ = try AgentConnectionSettings.discover(environment: [
                "INSPO_API_HOST": "192.168.1.5",
                "INSPO_AGENT_CONFIG": "/tmp/nonexistent-inspo-config.json"
            ])
        }
    }

    @Test("MCP initialize, ping, tools/list, and --read-only tool filtering work correctly")
    func mcpHandshakeAndReadOnlyFiltering() async throws {
        let mock = MockTransport { _, _, _, _, _ in (200, Data("{}".utf8)) }

        let defaultClient = AgentClient(settings: AgentConnectionSettings(readOnlyMode: false), transport: mock)
        let server = MCPServer(client: defaultClient, serverVersion: "1.0.0")

        // 1. initialize
        let initReq = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#
        let initResp = try #require(await server.handleMessageData(Data(initReq.utf8)))
        let initJSON = try #require(try JSONSerialization.jsonObject(with: initResp) as? [String: Any])
        let initResult = try #require(initJSON["result"] as? [String: Any])
        #expect(initResult["protocolVersion"] as? String == "2025-03-26")

        // 2. notification returns nil (no stdout reply)
        let notif = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
        #expect(await server.handleMessageData(Data(notif.utf8)) == nil)

        // 3. tools/list has all 9 tools including import
        let listReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#
        let listResp = try #require(await server.handleMessageData(Data(listReq.utf8)))
        let listJSON = try #require(try JSONSerialization.jsonObject(with: listResp) as? [String: Any])
        let tools = try #require((listJSON["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names.contains("inspot_search_assets"))
        #expect(names.contains("inspot_get_selection"))
        #expect(names.contains("inspot_find_similar"))
        #expect(names.contains("inspot_get_video_keyframes"))
        #expect(names.contains("inspot_export_assets"))
        #expect(names.contains("inspot_import_assets"))

        // 4. strict --read-only hides inspot_import_assets and blocks both current & legacy alias calls
        let roClient = AgentClient(settings: AgentConnectionSettings(readOnlyMode: true), transport: mock)
        let roServer = MCPServer(client: roClient, serverVersion: "1.0.0")
        let roNames = Set(roServer.toolDefinitions().compactMap { $0["name"] as? String })
        #expect(!roNames.contains("inspot_import_assets"))

        for toolName in ["inspot_import_assets", "insposhelf_import_assets"] {
            let importCall = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"\#(toolName)","arguments":{"paths":["/tmp/a.png"]}}}"#
            let importResp = try #require(await roServer.handleMessageData(Data(importCall.utf8)))
            let importJSON = try #require(try JSONSerialization.jsonObject(with: importResp) as? [String: Any])
            let importResult = try #require(importJSON["result"] as? [String: Any])
            #expect(importResult["isError"] as? Bool == true)
        }
    }

    @Test("CLI search forwards structured filters and outputs versioned JSON envelope")
    func cliSearchForwarding() async throws {
        let sample = AgentSearchResponseDTO(query: "poster", total: 0, offset: 0, limit: 15, hasMore: false, items: [])
        let envelope = AgentEnvelope.success(sample)
        let encoded = try JSONEncoder().encode(envelope)

        let mock = MockTransport { method, path, queryItems, _, _ in
            #expect(method == "GET")
            #expect(path == "/api/v1/assets/search")
            let map = Dictionary(uniqueKeysWithValues: queryItems.compactMap { item in
                item.value.map { (item.name, $0) }
            })
            #expect(map["q"] == "poster")
            #expect(map["kind"] == "image")
            #expect(map["color"] == "blue")
            #expect(map["limit"] == "15")
            return (200, encoded)
        }

        let output = await CLIController.run(
            arguments: ["inspo-agent", "search", "poster", "--kind", "image", "--color", "blue", "--limit", "15", "--compact"],
            transportOverride: mock,
            environment: ["INSPO_AGENT_CONFIG": "/tmp/nonexistent-inspo-config.json"]
        )

        #expect(output.exitCode == 0)
        #expect(output.stdout.contains("\"ok\":true"))
        #expect(output.stdout.contains("\"apiVersion\":\"1.0\""))
        #expect(output.stdout.contains("\"command\":\"search\""))
    }

    @Test("CLI config generates Codex TOML and Claude Code snippets")
    func cliConfigSnippets() async {
        let codex = await CLIController.run(arguments: ["inspo-agent", "config", "codex", "--compact"])
        #expect(codex.exitCode == 0)
        #expect(codex.stdout.contains("[mcp_servers.inspot]"))

        let claude = await CLIController.run(arguments: ["inspo-agent", "config", "claude-code", "--read-only", "--compact"])
        #expect(claude.exitCode == 0)
        #expect(claude.stdout.contains("claude mcp add --transport stdio inspot"))
        #expect(claude.stdout.contains("--read-only"))
    }
}
