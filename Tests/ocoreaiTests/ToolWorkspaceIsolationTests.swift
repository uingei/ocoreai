import Foundation
import Testing

@testable import ocoreai

@Suite("Tool workspace ownership", .serialized)
struct ToolWorkspaceIsolationTests {
    @Test("an explicit workspace overrides a changed process global")
    func explicitWorkspaceOverridesGlobal() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        SessionWorkspace.setDirectory("/tmp/global-b")
        let registry = ToolRegistry()
        try await registry.register(
            ToolEntry(
                name: "cwd", toolset: "test", schema: ToolSchema(),
                handler: { _ in SessionWorkspace.currentDirectory() ?? "nil" }))

        let result = try await registry.call(
            "cwd", arguments: "{}", workspaceDirectory: "/tmp/session-a")

        #expect(result == "/tmp/session-a")
        let fallback = try await registry.call("cwd", arguments: "{}")
        #expect(fallback == "/tmp/global-b")
    }

    @Test("concurrent calls keep their own workspace")
    func concurrentCallsKeepWorkspace() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        SessionWorkspace.setDirectory("/tmp/global")
        let registry = ToolRegistry()
        try await registry.register(
            ToolEntry(
                name: "cwd", toolset: "test", schema: ToolSchema(),
                handler: { _ in
                    await Task.yield()
                    return SessionWorkspace.currentDirectory() ?? "nil"
                }))

        var results: [String] = []
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await registry.call(
                    "cwd", arguments: "{}", workspaceDirectory: "/tmp/session-a")
            }
            group.addTask {
                try await registry.call(
                    "cwd", arguments: "{}", workspaceDirectory: "/tmp/session-b")
            }
            for try await result in group {
                results.append(result)
            }
        }

        #expect(Set(results) == ["/tmp/session-a", "/tmp/session-b"])
    }
}
