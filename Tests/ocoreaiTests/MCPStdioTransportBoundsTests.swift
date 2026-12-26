// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
import Darwin
import Foundation
import Testing

@testable import ocoreai

#if os(macOS)

private struct MCPTransportFixture {
    let transport: MCPStdioTransport
    let process: Process
}

private func makeTransportFixture(
    script: String, arguments: [String] = []
) async throws -> MCPTransportFixture {
    let transport = MCPStdioTransport()
    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    await transport.configurePipeMode(stdinPipe: stdinPipe, stdoutPipe: stdoutPipe)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", "-c", script] + arguments
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    stdinPipe.fileHandleForWriting.closeFile()
    stdoutPipe.fileHandleForWriting.closeFile()
    return MCPTransportFixture(transport: transport, process: process)
}

private func withTransportFixture<T>(
    script: String, arguments: [String] = [],
    _ body: (MCPStdioTransport) async throws -> T
) async throws -> T {
    let fixture = try await makeTransportFixture(script: script, arguments: arguments)
    do {
        let result = try await body(fixture.transport)
        await fixture.transport.close()
        await cleanupTransportFixture(fixture)
        return result
    } catch {
        await fixture.transport.close()
        await cleanupTransportFixture(fixture)
        throw error
    }
}

private func cleanupTransportFixture(_ fixture: MCPTransportFixture) async {
    if fixture.process.isRunning { kill(fixture.process.processIdentifier, SIGKILL) }
    let deadline = Date().addingTimeInterval(2)
    while fixture.process.isRunning, Date() < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

private func readLineEventually(_ transport: MCPStdioTransport) async throws -> String? {
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
        if let line = try await transport.readLine(), !line.isEmpty {
            return line
        }
        if await transport.isEnded() { return nil }
        try await Task.sleep(for: .milliseconds(5))
    }
    return nil
}

private func oversizedResult(
    script: String
) async throws -> (line: String?, error: Error?, ended: Bool) {
    try await withTransportFixture(
        script: script, arguments: ["\(MCPStdioTransport.maxLineBytes)"]
    ) { transport in
        do {
            let line = try await readLineEventually(transport)
            return (line, nil, await transport.isEnded())
        } catch {
            return (nil, error, await transport.isEnded())
        }
    }
}

@Suite("MCP — stdio transport bounds")
struct MCPStdioTransportBoundsTests {
    @Test("a line exactly at the ceiling is returned without its delimiter")
    func lineAtCeiling() async throws {
        let limit = MCPStdioTransport.maxLineBytes
        let expected = String(repeating: "a", count: limit)
        let script = """
            import sys
            n = int(sys.argv[1])
            sys.stdout.buffer.write(b'a' * n + b'\\nnext\\n')
            """
        let (first, second, end) = try await withTransportFixture(
            script: script, arguments: ["\(limit)"]
        ) { transport in
            let first = try await readLineEventually(transport)
            let second = try await readLineEventually(transport)
            let end = try await readLineEventually(transport)
            return (first, second, end)
        }
        #expect(first == expected, "the ceiling byte count is the line content")
        #expect(second == "next", "bytes after the delimiter remain for the next read")
        #expect(end == nil, "EOF follows the buffered lines")
    }

    @Test("an unterminated line exactly at the ceiling survives EOF")
    func unterminatedLineAtCeiling() async throws {
        let limit = MCPStdioTransport.maxLineBytes
        let expected = String(repeating: "a", count: limit)
        let script = """
            import sys
            n = int(sys.argv[1])
            sys.stdout.buffer.write(b'a' * n)
            """
        let line = try await withTransportFixture(
            script: script, arguments: ["\(limit)"]
        ) { transport in
            try await readLineEventually(transport)
        }
        #expect(line == expected, "EOF flushes a complete boundary-sized final line")
    }

    @Test("buffered lines and an EOF remainder keep their order")
    func bufferedLinesAndRemainder() async throws {
        let script = "import sys; sys.stdout.buffer.write(b'one\\ntwo\\nlast')"
        let lines = try await withTransportFixture(script: script) { transport in
            var result: [String?] = []
            for _ in 0 ..< 4 {
                result.append(try await readLineEventually(transport))
            }
            return result
        }
        #expect(lines.count == 4)
        #expect(lines[0] == "one")
        #expect(lines[1] == "two")
        #expect(lines[2] == "last", "EOF flushes the final unterminated line")
        #expect(lines[3] == nil)
    }

    @Test("an oversized line fails closed with or without a delimiter")
    func oversizedLinesFailClosed() async throws {
        let limit = MCPStdioTransport.maxLineBytes
        let scripts = [
            "import sys; n=int(sys.argv[1]); sys.stdout.buffer.write(b'a' * (n + 1))",
            "import sys; n=int(sys.argv[1]); sys.stdout.buffer.write(b'a' * (n + 1) + b'\\n')",
        ]
        for (index, script) in scripts.enumerated() {
            let result = try await oversizedResult(script: script)
            #expect(result.line == nil, "case \(index) must not return the oversized line")
            #expect(
                result.error as? MCPStdioTransportError
                    == .lineTooLong(limit: limit),
                "case \(index) must report the exact bound, got \(result.error as Any)")
            #expect(result.ended, "case \(index) must close the transport")
        }
    }

    @Test("an oversized handshake response is a protocol error", .timeLimit(.minutes(1)))
    func oversizedHandshakeIsProtocolError() async throws {
        let limit = MCPStdioTransport.maxLineBytes
        let script = """
            import sys
            import time
            print("oversized-stub-diagnostic", file=sys.stderr, flush=True)
            for line in sys.stdin:
                sys.stdout.buffer.write(b'a' * \(limit + 1) + b'\\n')
                sys.stdout.buffer.flush()
                time.sleep(30)
                break
            """
        let endpoint = MCPEndpoint(
            name: "oversized", stdioCommand: "python3", stdioArgs: ["-c", script],
            startupTimeoutSeconds: 5)
        let client = MCPStdioClient(endpoint: endpoint, transport: MCPStdioTransport())
        var captured: Error?
        do {
            try await client.connect()
        } catch {
            captured = error
        }
        await client.disconnect()

        guard let error = captured as? MCPClientError else {
            Issue.record("expected MCPClientError, got \(captured as Any)")
            return
        }
        guard case .protocolError(let detail, let stderr) = error else {
            Issue.record("expected .protocolError, got \(error)")
            return
        }
        #expect(detail.contains("\(limit)"), "the refusal names the enforced bound")
        #expect(
            stderr?.contains("oversized-stub-diagnostic") == true,
            "the child diagnostic survives the transport error")
    }
}

#endif
