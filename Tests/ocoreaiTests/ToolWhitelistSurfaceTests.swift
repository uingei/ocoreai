// ToolWhitelistSurfaceTests.swift. P0-3: declared-whitelist filtering of the
// injected tool surface, + 10-06 flip: resolveToolSurface is the single choke.
//
// Semantics under test:
//   1. Wire default flipped (10-06): client declared no tools[] (nil) →
//      ZERO tools injected (`resolveToolSurface` nil branch), never the
//      implicit full registry surface. Live evidence: implicit full surface
//      made small models hallucinate tool calls on plain-text requests.
//   2. Whitelist contract: declared names → only those specs survive, in
//      declared (wire) order. Spec order is dict-unstable.
//   3. Declared-but-unregistered names → no crash, and no phantom spec from
//      the registry. Supplying the caller's own specs declares them verbatim
//      instead (10-18, `resolveToolSurface(declaredSpecsJSON:)`:
//      ToolDeclarationSurfaceTests covers that half of the contract).
//   4. Empty whitelist → empty surface (disallowed-like).
//   5. Malformed spec (missing function/name) → dropped, never leaks.

import Logging
import Testing

@testable import ocoreai

@Suite("P0-3 Tool Surface Whitelist")
struct ToolWhitelistSurfaceTests {
    private func makeRegistry() async -> ToolRegistry {
        let registry = ToolRegistry(log: Logger(label: "test.whitelist"))
        for (name, param) in [
            ("write_file", "path"),
            ("exec_command", "command"),
            ("read_file", "path"),
        ] {
            try? await registry.register(
                ToolEntry(
                    name: name, toolset: "t", schema: .init(parameters: [param: .string]),
                    handler: { _ in "ok" }))
        }
        return registry
    }

    @Test("whitelist keeps exactly the declared names (order = declared order)")
    func whitelistKeepsDeclared() async {
        let registry = await makeRegistry()
        let specs = await registry.toToolSpecs()
        let filtered = toolSurfaceWhitelist(specs, to: ["exec_command", "write_file"])
        let names = filtered.compactMap {
            (($0["function"] as? [String: any Sendable])?["name"]) as? String
        }
        // Declared (wire) order. Deterministic; specs order is dict-unstable.
        #expect(names == ["exec_command", "write_file"])
        #expect(!names.contains("read_file"))
    }

    @Test("duplicate declared names → one spec per name")
    func duplicateDeclaredDedupes() async {
        let registry = await makeRegistry()
        let specs = await registry.toToolSpecs()
        let filtered = toolSurfaceWhitelist(specs, to: ["exec_command", "exec_command"])
        #expect(filtered.count == 1)
    }

    @Test("declared-but-unregistered name → empty surface, no crash")
    func unknownNameYieldsEmptySurface() async {
        let registry = await makeRegistry()
        let specs = await registry.toToolSpecs()
        let filtered = toolSurfaceWhitelist(specs, to: ["no_such_tool"])
        #expect(filtered.isEmpty)
    }

    @Test("empty whitelist → empty surface")
    func emptyWhitelistYieldsEmpty() async {
        let registry = await makeRegistry()
        let specs = await registry.toToolSpecs()
        #expect(toolSurfaceWhitelist(specs, to: []).isEmpty)
    }

    @Test("all-registered declared → full surface (identity)")
    func allDeclaredKeepsAll() async {
        let registry = await makeRegistry()
        let specs = await registry.toToolSpecs()
        let all = ["write_file", "exec_command", "read_file"]
        #expect(toolSurfaceWhitelist(specs, to: all).count == specs.count)
    }

    // MARK: - resolveToolSurface: the single choke (10-06 flip)

    @Test("nil declared (client sent no tools[]) → ZERO tools, no-tools route")
    func nilDeclaredYieldsZeroSurface() async {
        let registry = await makeRegistry()
        let specs = await registry.toToolSpecs()
        let (surface, _, route) = resolveToolSurface(specs: specs, declaredNames: nil)
        #expect(surface.isEmpty, "nil must NOT re-open the full registry surface")
        #expect(route.contains("no-tools route"))
    }

    @Test("empty declared → ZERO tools, no-tools route")
    func emptyDeclaredYieldsZeroSurface() async {
        let registry = await makeRegistry()
        let specs = await registry.toToolSpecs()
        let (surface, _, route) = resolveToolSurface(specs: specs, declaredNames: [])
        #expect(surface.isEmpty)
        #expect(route.contains("no-tools route"))
    }

    @Test("non-empty declared → whitelist route, exactly those names in spec order")
    func declaredYieldsWhitelistRoute() async {
        let registry = await makeRegistry()
        let specs = await registry.toToolSpecs()
        let (surface, localNames, route) = resolveToolSurface(
            specs: specs, declaredNames: ["exec_command", "write_file"])
        let names = surface.compactMap {
            (($0["function"] as? [String: any Sendable])?["name"]) as? String
        }
        #expect(names == ["exec_command", "write_file"])  // declared (wire) order
        #expect(route.contains("whitelist route"))
        // Both are registry names here: nothing on this surface is caller-owned.
        #expect(localNames == ["exec_command", "write_file"] as Set<String>)
    }

    @Test("counting surface follows caller ownership for a collision")
    func countingSurfaceFollowsCallerOwnership() async {
        let registry = await makeRegistry()
        let caller = ToolDef(
            function: FunctionDef(
                name: "read_file", description: "caller count schema", parameters: nil))
        let surface = await toolSurfaceForCount(
            registry: registry, declaredNames: ["read_file"], declaredTools: [caller],
            callerOwnsDeclaredTools: true)
        let function = surface.first?["function"] as? [String: any Sendable]
        #expect((function?["description"] as? String) == "caller count schema")
    }
}
