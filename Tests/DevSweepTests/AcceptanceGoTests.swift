import CryptoKit
import Foundation
import XCTest
@testable import DevSweep

final class AcceptanceGoTests: XCTestCase {
    private let fm = FileManager.default

    private func workspace() throws -> URL {
        let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = parent.appendingPathComponent("sample-accept.fixture", isDirectory: true).standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: parent) }
        return root
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func makeCache(_ root: URL) throws -> URL {
        let cache = root.appendingPathComponent("go-cache-v013", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: false)
        try write("This directory holds cached build artifacts from the Go build system.\nRun \"go clean -cache\".\n", to: cache.appendingPathComponent("README"))
        try write("1798251172", to: cache.appendingPathComponent("trim.txt"))
        for i in 0..<256 {
            try fm.createDirectory(at: cache.appendingPathComponent(String(format: "%02x", i)), withIntermediateDirectories: false)
        }
        let name = "ab" + String(repeating: "0", count: 62) + "-a"
        try write("cache", to: cache.appendingPathComponent("ab/" + name))
        return cache
    }

    private func makeBinary(_ path: URL, test: Bool = false, elf: Bool = false) throws {
        var bytes = [UInt8](repeating: 0, count: 32)
        if elf {
            bytes.replaceSubrange(0..<7, with: [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1])
            bytes[16] = 2
            bytes[18] = 62
        } else {
            bytes.replaceSubrange(0..<8, with: [0xcf, 0xfa, 0xed, 0xfe, 12, 0, 0, 1])
            bytes[12] = 2
            bytes[16] = 1
        }
        bytes += [0xff] + Array(" Go build ID: \"abcdefghijklmnop/1234\"".utf8)
        if test { bytes += Array("test.testlogfile test.v".utf8) }
        bytes += [UInt8](repeating: 0, count: 4096)
        try Data(bytes).write(to: path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }

    private func overlay(_ directory: URL) throws {
        let object = ["Replace": ["/project/a.go": directory.appendingPathComponent("a.go").path]]
        try JSONSerialization.data(withJSONObject: object).write(to: directory.appendingPathComponent("overlay.json"))
    }

    func testCacheRequiresCompleteKnownLayout() throws {
        let root = try workspace()
        let cache = try makeCache(root)
        XCTAssertEqual(AcceptanceGo.match(cache, in: root)?.kind, .goCache)
        XCTAssertTrue(AcceptanceGo.discover(in: root).contains { $0.path.path == cache.path })
        try write("unknown", to: cache.appendingPathComponent("ab/notes"))
        XCTAssertNil(AcceptanceGo.match(cache, in: root))
    }

    func testExecutableCacheEntryRequiresOneMatchingExecutable() throws {
        let root = try workspace()
        let cache = try makeCache(root)
        let data = Data("isolated cache payload".utf8)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let dir = cache.appendingPathComponent(String(hash.prefix(2)) + "/" + hash + "-d")
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        let binary = dir.appendingPathComponent("tool")
        try data.write(to: binary)
        XCTAssertNil(AcceptanceGo.match(cache, in: root))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        XCTAssertNotNil(AcceptanceGo.match(cache, in: root))
        let extra = dir.appendingPathComponent("notes")
        try write("keep", to: extra)
        XCTAssertNil(AcceptanceGo.match(cache, in: root))
        try fm.removeItem(at: extra)
        try write("changed", to: binary)
        XCTAssertNil(AcceptanceGo.match(cache, in: root))
    }

    func testCacheRejectsLinksDirectoriesAndWrongBucket() throws {
        let root = try workspace()
        let cache = try makeCache(root)
        let bucket = cache.appendingPathComponent("ab")
        let valid = bucket.appendingPathComponent("ab" + String(repeating: "0", count: 62) + "-a")
        let other = bucket.appendingPathComponent("ab" + String(repeating: "1", count: 62) + "-d")
        try fm.linkItem(at: valid, to: other)
        XCTAssertNil(AcceptanceGo.match(cache, in: root))
        try fm.removeItem(at: other)
        try fm.createSymbolicLink(at: other, withDestinationURL: valid)
        XCTAssertNil(AcceptanceGo.match(cache, in: root))
        try fm.removeItem(at: other)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        XCTAssertNil(AcceptanceGo.match(cache, in: root))
        try fm.removeItem(at: other)
        try write("x", to: bucket.appendingPathComponent("cd" + String(repeating: "2", count: 62) + "-a"))
        XCTAssertNil(AcceptanceGo.match(cache, in: root))
    }

    func testQARequiresBinaryGoEvidenceOverlayAndBuildLog() throws {
        let root = try workspace()
        let qa = root.appendingPathComponent("qa")
        try fm.createDirectory(at: qa, withIntermediateDirectories: false)
        let binary = qa.appendingPathComponent("sample")
        try makeBinary(binary)
        try overlay(qa)
        XCTAssertNil(AcceptanceGo.match(binary, in: root))
        try write("", to: qa.appendingPathComponent("build.log"))
        XCTAssertEqual(AcceptanceGo.match(binary, in: root)?.kind, .goBinary)
        try write("package main\n", to: binary)
        XCTAssertNil(AcceptanceGo.match(binary, in: root))
        try makeBinary(binary)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: binary.path)
        XCTAssertNil(AcceptanceGo.match(binary, in: root))
    }

    func testRootAndDebugTestsRequireGoTestingAndNearbyEvidence() throws {
        let root = try workspace()
        let test = root.appendingPathComponent("package.test")
        try makeBinary(test, test: true, elf: true)
        XCTAssertNil(AcceptanceGo.match(test, in: root))
        try write("", to: root.appendingPathComponent("compile12.log"))
        XCTAssertEqual(AcceptanceGo.match(test, in: root)?.kind, .goBinary)
        try makeBinary(test, test: false, elf: true)
        XCTAssertNil(AcceptanceGo.match(test, in: root))
        let debug = root.appendingPathComponent("debug45")
        try fm.createDirectory(at: debug, withIntermediateDirectories: false)
        let debugTest = debug.appendingPathComponent("package.test")
        try makeBinary(debugTest, test: true)
        try overlay(debug)
        XCTAssertNil(AcceptanceGo.match(debugTest, in: root))
        try write("", to: debug.appendingPathComponent("linux.log"))
        XCTAssertEqual(AcceptanceGo.match(debugTest, in: root)?.kind, .goBinary)
    }

    func testRejectsBareRootProgramAndSpoofedText() throws {
        let root = try workspace()
        let program = root.appendingPathComponent("sample")
        try makeBinary(program)
        XCTAssertNil(AcceptanceGo.match(program, in: root))
        let fake = root.appendingPathComponent("fake.test")
        try write("#!/bin/sh\n Go build ID: test.testlogfile test.v", to: fake)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        try write("", to: root.appendingPathComponent("compile1.log"))
        XCTAssertNil(AcceptanceGo.match(fake, in: root))
    }
}
