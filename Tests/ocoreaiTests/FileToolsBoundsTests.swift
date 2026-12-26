// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
import Foundation
import Testing

@testable import ocoreai

@Suite("FileTools — bounded reads", .serialized)
struct FileToolsBoundsTests {
    private func withTempDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("filetools-bounds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    @Test("read and content search enforce their exact byte ceilings")
    func exactReadAndSearchCeilings() throws {
        try withTempDirectory { directory in
            let readURL = directory.appendingPathComponent("read.txt")
            try Data(repeating: 0x61, count: FileTools.maxReadBytes).write(to: readURL)
            let read = try FileTools.read(path: readURL.path)
            #expect(read.contains(String(repeating: "a", count: FileTools.maxReadBytes)))

            let largeReadURL = directory.appendingPathComponent("large-read.txt")
            try Data(repeating: 0x61, count: FileTools.maxReadBytes + 1).write(to: largeReadURL)
            #expect(throws: ToolError.self) {
                try FileTools.read(path: largeReadURL.path)
            }
            do {
                _ = try FileTools.read(path: largeReadURL.path)
            } catch {
                #expect(error.localizedDescription.contains("file too large"))
                #expect(error.localizedDescription.contains("\(FileTools.maxReadBytes + 1) bytes"))
            }

            let searchURL = directory.appendingPathComponent("search.txt")
            var exact = Data("needle".utf8)
            exact.append(Data(repeating: 0x78, count: FileTools.maxSearchFileBytes - exact.count))
            try exact.write(to: searchURL)
            let hit = try FileTools.search(
                path: directory.path, pattern: "needle", target: "content")
            #expect(hit.contains(searchURL.path))

            let largeSearchURL = directory.appendingPathComponent("large-search.txt")
            var large = Data("needle".utf8)
            large.append(
                Data(repeating: 0x78, count: FileTools.maxSearchFileBytes + 1 - large.count))
            try large.write(to: largeSearchURL)
            let miss = try FileTools.search(
                path: directory.path, pattern: "needle", target: "content")
            #expect(!miss.contains(largeSearchURL.path))
        }
    }

    @Test("edit inputs refuse files beyond the read ceiling without writing")
    func editInputsRefuseOversize() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("large.txt")
            let original = Data(repeating: 0x61, count: FileTools.maxReadBytes + 1)
            try original.write(to: url)

            do {
                _ = try FileTools.editFile(
                    path: url.path, oldString: "not-present", newString: "x")
                Issue.record("edit_file accepted an oversized input")
            } catch {
                #expect(error is ToolError)
                #expect(error.localizedDescription.contains("file too large"))
            }
            do {
                _ = try FileTools.editLines(
                    path: url.path, startLine: 99, endLine: 99, newText: "")
                Issue.record("edit_lines accepted an oversized input")
            } catch {
                #expect(error is ToolError)
                #expect(error.localizedDescription.contains("file too large"))
            }
            #expect(try Data(contentsOf: url) == original, "a refused edit changed the file")
        }
    }

    @Test("binary detection keeps its 1024-byte prefix contract")
    func binaryDetectionUsesPrefix() throws {
        try withTempDirectory { directory in
            let lateNUL = directory.appendingPathComponent("late-nul.txt")
            var data = Data(repeating: 0x78, count: 1024)
            data.append(0)
            try data.write(to: lateNUL)
            #expect(FileTools.isBinary(lateNUL) == false)

            let earlyNUL = directory.appendingPathComponent("early-nul.txt")
            var prefixed = Data([0x78, 0x78, 0])
            prefixed.append(Data(repeating: 0x78, count: 2048))
            try prefixed.write(to: earlyNUL)
            #expect(FileTools.isBinary(earlyNUL) == true)
        }
    }

    @Test("file tools no longer call the unbounded whole-file API")
    func noUnboundedWholeFileReads() throws {
        let root = try repoRoot()
        let source = codeOnly(
            try String(
                contentsOf: root.appendingPathComponent("Sources/ocoreai/Tools/FileTools.swift"),
                encoding: .utf8))
        let unbounded = occurrences(of: "Data(contentsOf:", in: source)
        #expect(unbounded == 0, "whole-file reads remain: \(unbounded)")
        let bounded = occurrences(of: "readBoundedData(", in: source)
        #expect(
            bounded >= 4,
            "scan premise broken: bounded reads are not used at every file boundary: \(bounded)")
    }

    private func repoRoot() throws -> URL {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0 ..< 8 {
            if FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("Package.swift").path)
            {
                return directory
            }
            directory = directory.deletingLastPathComponent()
        }
        throw CocoaError(.fileNoSuchFile)
    }

    private func codeOnly(_ source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
                return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("/*")
                    && !trimmed.hasPrefix("*")
            }
            .joined(separator: "\n")
    }

    private func occurrences(of needle: String, in haystack: String) -> Int {
        var count = 0
        var remainder = haystack[...]
        while let range = remainder.range(of: needle) {
            count += 1
            remainder = remainder[range.upperBound...]
        }
        return count
    }
}
