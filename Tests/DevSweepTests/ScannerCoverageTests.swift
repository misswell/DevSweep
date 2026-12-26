import Foundation
import XCTest
@testable import DevSweep

final class ScannerCoverageTests: XCTestCase {
    private let fileManager = FileManager.default

    func testFixedScannerFindsNewDeveloperCaches() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expectedPaths = [
            ".npm/_npx",
            ".bundle/cache",
            ".node-gyp",
            "Library/Application Support/Code/CachedExtensionVSIXs"
        ]
        for relativePath in expectedPaths {
            try createAllocatedCache(at: home.appendingPathComponent(relativePath))
        }

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
        let scannedPaths = Set(report.items.map(\.path))

        for relativePath in expectedPaths {
            XCTAssertTrue(scannedPaths.contains(home.appendingPathComponent(relativePath).standardizedFileURL))
        }
    }

    func testScannerFindsAgentCachesAndLogsWithoutTouchingAgentState() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expectedPaths = [
            ".codex/logs_2.sqlite",
            ".cache/opencode",
            ".local/share/opencode/log",
            "Library/Caches/opencode",
            "Library/Application Support/opencode/log",
            ".claude/debug-logs",
            "Library/Caches/goose-updater"
        ]
        for relativePath in expectedPaths {
            let path = home.appendingPathComponent(relativePath)
            if path.pathExtension == "sqlite" {
                try createAllocatedFile(at: path)
            } else {
                try createAllocatedCache(at: path)
            }
        }

        // Codex keeps goals, memories, queue, and thread history alongside logs;
        // those databases are agent state and must never be cleanup candidates.
        for database in [
            "goals_1.sqlite", "memories_1.sqlite", "queue_1.sqlite",
            "state_5.sqlite", "thread_history_1.sqlite"
        ] {
            try createAllocatedFile(at: home.appendingPathComponent(".codex/\(database)"))
        }
        try createAllocatedCache(at: home.appendingPathComponent(".local/share/opencode/data"))
        try createAllocatedCache(at: home.appendingPathComponent(".claude/projects"))
        try createAllocatedCache(at: home.appendingPathComponent(
            "Library/Application Support/Code/User/globalStorage/saoudrizwan.claude-dev"
        ))

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
        let agentItems = report.items.filter { $0.category == "AI Agent" }
        let scannedPaths = Set(agentItems.map(\.path))
        let allScannedPaths = Set(report.items.map(\.path))

        for relativePath in expectedPaths {
            XCTAssertTrue(
                scannedPaths.contains(home.appendingPathComponent(relativePath).standardizedFileURL),
                "missing agent cleanup candidate: \(relativePath)"
            )
        }
        XCTAssertEqual(agentItems.count, expectedPaths.count)

        let logsItem = agentItems.first { $0.path == home.appendingPathComponent(".codex/logs_2.sqlite") }
        XCTAssertEqual(logsItem?.risk, .review)
        XCTAssertFalse(logsItem?.isSelected ?? true)
        XCTAssertEqual(
            agentItems.first { $0.path == home.appendingPathComponent(".cache/opencode") }?.risk,
            .safe
        )
        XCTAssertEqual(
            agentItems.first { $0.path == home.appendingPathComponent("Library/Caches/opencode") }?.risk,
            .safe
        )
        XCTAssertEqual(
            agentItems.first { $0.path == home.appendingPathComponent(".claude/debug-logs") }?.risk,
            .review
        )
        XCTAssertEqual(
            agentItems.first { $0.path == home.appendingPathComponent("Library/Caches/goose-updater") }?.risk,
            .review
        )

        let excludedPaths = [
            ".codex/goals_1.sqlite", ".codex/memories_1.sqlite", ".codex/queue_1.sqlite",
            ".codex/state_5.sqlite", ".codex/thread_history_1.sqlite",
            ".local/share/opencode/data", ".claude/projects",
            "Library/Application Support/Code/User/globalStorage/saoudrizwan.claude-dev"
        ].map { home.appendingPathComponent($0).standardizedFileURL }
        for path in excludedPaths {
            XCTAssertFalse(allScannedPaths.contains(path), "agent state must not be scanned: \(path.path)")
        }
    }

    func testScannerFindsAgentCachesInConfiguredEnvironmentHomes() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let codexHome = home.appendingPathComponent("custom-codex")
        let xdgCacheHome = home.appendingPathComponent("custom-xdg-cache")
        let xdgDataHome = home.appendingPathComponent("custom-xdg-data")
        let claudeConfig = home.appendingPathComponent("custom-claude")
        try createAllocatedFile(at: codexHome.appendingPathComponent("logs_2.sqlite"))
        try createAllocatedCache(at: xdgCacheHome.appendingPathComponent("opencode"))
        try createAllocatedCache(at: xdgDataHome.appendingPathComponent("opencode/log"))
        try createAllocatedCache(at: claudeConfig.appendingPathComponent("debug-logs"))

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: [
                "CODEX_HOME": codexHome.path,
                "XDG_CACHE_HOME": xdgCacheHome.path,
                "XDG_DATA_HOME": xdgDataHome.path,
                "CLAUDE_CONFIG_DIR": claudeConfig.path
            ]
        )
        let scannedPaths = Set(report.items.filter { $0.category == "AI Agent" }.map(\.path))

        XCTAssertTrue(scannedPaths.contains(codexHome.appendingPathComponent("logs_2.sqlite")))
        XCTAssertTrue(scannedPaths.contains(xdgCacheHome.appendingPathComponent("opencode")))
        XCTAssertTrue(scannedPaths.contains(xdgDataHome.appendingPathComponent("opencode/log")))
        XCTAssertTrue(scannedPaths.contains(claudeConfig.appendingPathComponent("debug-logs")))

    }

    func testFixedScannerFindsAuditedToolchainAndIDECaches() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expectedRisks: [String: RiskLevel] = [
            ".nvm/.cache": .safe,
            ".volta/cache": .safe,
            ".sonar/cache": .safe,
            "Library/Caches/pnpm": .safe,
            "Library/Caches/com.apple.dt.instruments": .safe,
            "Library/Caches/com.apple.dt.SourceKitService": .safe,
            "Library/Caches/com.apple.dt.XcodePreviews": .safe,
            ".cache/org.swift.swiftpm": .safe,
            ".swiftpm/cache": .safe,
            ".swiftpm/repositories": .review,
            ".cocoapods/repos": .review,
            ".sbt/boot": .review,
            ".ivy2/cache": .review,
            ".coursier/cache": .review,
            ".cache/metals": .review,
            "Library/Application Support/Code/GPUCache": .safe,
            "Library/Application Support/Lingma/CachedExtensionVSIXs": .safe,
            "Library/Application Support/Trae CN/CachedData": .safe,
            "Library/Application Support/Trae CN/CachedProfilesData": .safe,
            "Library/Application Support/Windsurf/GPUCache": .safe,
            "Library/Caches/Zed": .safe,
            "Library/Application Support/ai.opencode.desktop/Cache": .safe,
            "Library/Application Support/Nova/Caches": .safe
        ]
        for relativePath in expectedRisks.keys {
            try createAllocatedCache(at: home.appendingPathComponent(relativePath))
        }

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
        let scannedItems = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path, $0) })

        for (relativePath, expectedRisk) in expectedRisks {
            let path = home.appendingPathComponent(relativePath).standardizedFileURL
            XCTAssertEqual(scannedItems[path]?.risk, expectedRisk, relativePath)
        }
    }

    func testDynamicScannerFindsRelocatedToolCaches() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expectedRisks: [String: RiskLevel] = [
            "relocated/nvm/.cache": .safe,
            "relocated/volta/cache": .safe,
            "relocated/sonar/cache": .safe,
            "relocated/coursier-cache": .review,
            "relocated/cocoapods-cache": .review,
            "relocated/cocoapods-repos": .review
        ]
        for relativePath in expectedRisks.keys {
            try createAllocatedCache(at: home.appendingPathComponent(relativePath))
        }

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: [
                "NVM_DIR": "relocated/nvm",
                "VOLTA_HOME": "relocated/volta",
                "SONAR_USER_HOME": "relocated/sonar",
                "COURSIER_CACHE": "relocated/coursier-cache",
                "CP_CACHE_DIR": "relocated/cocoapods-cache",
                "CP_REPOS_DIR": "relocated/cocoapods-repos"
            ]
        )
        let scannedItems = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path, $0) })

        for (relativePath, expectedRisk) in expectedRisks {
            let path = home.appendingPathComponent(relativePath).standardizedFileURL
            XCTAssertEqual(scannedItems[path]?.risk, expectedRisk, relativePath)
        }
    }

    func testDynamicScannerDerivesCocoaPodsReposFromCustomHome() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let repos = home.appendingPathComponent("relocated/cocoapods-home/repos")
        try createAllocatedCache(at: repos)

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: ["CP_HOME_DIR": "relocated/cocoapods-home"]
        )

        let item = report.items.first { $0.path == repos.standardizedFileURL }
        XCTAssertEqual(item?.risk, .review)
    }

    func testFixedScannerFindsScriptInspiredApplicationCaches() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expectedPaths = [
            "Library/Caches/Microsoft Edge",
            "Library/Caches/Firefox",
            "Library/Application Support/Google/GoogleUpdater/crx_cache",
            "Library/Containers/com.apple.mediaanalysisd/Data/Library/Caches",
            "Movies/JianyingPro/User Data/Cache",
            "Library/Caches/Google"
        ]
        for relativePath in expectedPaths {
            try createAllocatedCache(at: home.appendingPathComponent(relativePath))
        }

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in }
        )
        let scannedPaths = Set(report.items.map(\.path))

        for relativePath in expectedPaths {
            XCTAssertTrue(scannedPaths.contains(home.appendingPathComponent(relativePath).standardizedFileURL))
        }
    }

    func testAmbiguousProjectArtifactsRequireMatchingProjectMarkers() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let composer = root.appendingPathComponent("composer")
        let dotnet = root.appendingPathComponent("dotnet")
        let xcode = root.appendingPathComponent("xcode")
        let ordinary = root.appendingPathComponent("ordinary")
        for directory in [composer, dotnet, xcode, ordinary] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data().write(to: composer.appendingPathComponent("composer.json"))
        try Data().write(to: dotnet.appendingPathComponent("Example.csproj"))
        try fileManager.createDirectory(at: xcode.appendingPathComponent("Example.xcodeproj"), withIntermediateDirectories: true)

        XCTAssertEqual(CacheScanner.generatedRule(for: composer.appendingPathComponent("vendor"))?.category, "PHP 项目")
        XCTAssertEqual(CacheScanner.generatedRule(for: dotnet.appendingPathComponent("bin"))?.category, ".NET 项目")
        XCTAssertEqual(CacheScanner.generatedRule(for: dotnet.appendingPathComponent("obj"))?.category, ".NET 项目")
        XCTAssertEqual(CacheScanner.generatedRule(for: xcode.appendingPathComponent("DerivedData"))?.category, "Apple 项目")
        XCTAssertEqual(CacheScanner.generatedRule(for: composer.appendingPathComponent("build"))?.category, "项目生成物")

        XCTAssertNil(CacheScanner.generatedRule(for: ordinary.appendingPathComponent("vendor")))
        XCTAssertNil(CacheScanner.generatedRule(for: ordinary.appendingPathComponent("bin")))
        XCTAssertNil(CacheScanner.generatedRule(for: ordinary.appendingPathComponent("obj")))
        XCTAssertNil(CacheScanner.generatedRule(for: ordinary.appendingPathComponent("DerivedData")))
        XCTAssertNil(CacheScanner.generatedRule(for: ordinary.appendingPathComponent("build")))
    }

    // MARK: - 项目内模型缓存

    private func makeHuggingFaceModel(at repository: URL) throws {
        try fileManager.createDirectory(
            at: repository.appendingPathComponent(".cache/huggingface/download"),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: repository.appendingPathComponent("config.json"))
        try createAllocatedFile(at: repository.appendingPathComponent("model.safetensors"))
    }

    /// `tools/models/cache/<model>` 比普通项目生成物更深，默认扫描深度
    /// （4 层）必须为模型容器放宽，同时仍按内容而不是目录名识别。
    func testNestedProjectModelCacheIsDetectedWithoutDeepScan() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let cache = root.appendingPathComponent("workspace/ml/tools/models/cache")
        try makeHuggingFaceModel(at: cache.appendingPathComponent("siglip2-base-patch16-256"))

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: false,
            home: root.appendingPathComponent("empty-home"),
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )

        let item = report.items.first { $0.path == cache.standardizedFileURL }
        XCTAssertEqual(item?.category, "AI/ML")
        XCTAssertEqual(item?.risk, .review)
        XCTAssertFalse(item?.isSelected ?? true)
        XCTAssertTrue(item?.note.contains("重新下载") ?? false)
    }

    func testPlainCacheDirectoryIsNotTreatedAsModelCache() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let cache = root.appendingPathComponent("cache")
        try createAllocatedCache(at: cache)
        try Data("{}".utf8).write(to: cache.appendingPathComponent("config.json"))

        XCTAssertNil(CacheScanner.generatedRule(for: cache))

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: false,
            home: root.appendingPathComponent("empty-home"),
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
        XCTAssertFalse(report.items.contains { $0.path == cache.standardizedFileURL })
    }

    func testModelCacheRuleRequiresModelEvidence() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let configOnly = root.appendingPathComponent("config-only/models")
        try fileManager.createDirectory(at: configOnly, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: configOnly.appendingPathComponent("config.json"))
        XCTAssertNil(CacheScanner.generatedRule(for: configOnly))

        let weightsOnly = root.appendingPathComponent("weights-only/cache")
        try createAllocatedFile(at: weightsOnly.appendingPathComponent("model.safetensors"))
        XCTAssertNil(CacheScanner.generatedRule(for: weightsOnly))

        let huggingFace = root.appendingPathComponent("hf/checkpoints")
        try fileManager.createDirectory(
            at: huggingFace.appendingPathComponent(".cache/huggingface"),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: huggingFace.appendingPathComponent("config.json"))
        XCTAssertEqual(CacheScanner.generatedRule(for: huggingFace)?.category, "AI/ML")

        let localModels = root.appendingPathComponent("local/models")
        try fileManager.createDirectory(at: localModels, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: localModels.appendingPathComponent("config.json"))
        try createAllocatedFile(at: localModels.appendingPathComponent("weights.safetensors"))
        XCTAssertEqual(CacheScanner.generatedRule(for: localModels)?.category, "AI/ML")
    }

    // MARK: - cargo target 拆分

    private func makeCargoTarget(in root: URL) throws -> (project: URL, target: URL, debug: URL) {
        let project = root.appendingPathComponent("rust-app")
        let target = project.appendingPathComponent("target")
        let debug = target.appendingPathComponent("debug")
        try fileManager.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: project.appendingPathComponent("Cargo.toml"))
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)
            .write(to: target.appendingPathComponent("CACHEDIR.TAG"))
        try Data("{}".utf8).write(to: target.appendingPathComponent(".rustc_info.json"))
        return (project, target, debug)
    }

    /// cargo 在 target/ 写入 CACHEDIR.TAG，不能因此把整个 target 当成
    /// 「其他开发缓存 / 可直接清理」；必须仍按 Rust 项目处理。
    func testCargoTargetKeepsRustRuleDespiteCachedirTag() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let (_, target, _) = try makeCargoTarget(in: root)

        let rule = CacheScanner.generatedRule(for: target)
        XCTAssertEqual(rule?.category, "Rust / Tauri 项目")
        XCTAssertEqual(rule?.risk, .review)
    }

    /// 同名 target 的 Maven 目录必须按 JVM 处理，不能被误标成 Rust。
    func testMavenTargetIsClassifiedAsJVM() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let module = root.appendingPathComponent("module")
        let target = module.appendingPathComponent("target")
        try fileManager.createDirectory(
            at: target.appendingPathComponent("classes"),
            withIntermediateDirectories: true
        )
        try Data("<project/>".utf8).write(to: module.appendingPathComponent("pom.xml"))

        let rule = CacheScanner.generatedRule(for: target)
        XCTAssertEqual(rule?.category, "JVM")
        XCTAssertEqual(rule?.risk, .review)
        XCTAssertTrue(CacheScanner.isJavaTargetDirectory(target))
    }

    /// cargo target 必须拆成 artifact 级条目（deps / incremental / build / ...），
    /// 而不是只报一个巨大的 target 条目。
    func testCargoTargetIsSplitIntoArtifactLevelItems() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let (_, target, debug) = try makeCargoTarget(in: root)

        for artifact in ["deps", "incremental", "build", ".fingerprint", "examples"] {
            try createAllocatedCache(at: debug.appendingPathComponent(artifact))
        }
        // 交叉编译：target/<triple>/<profile>/deps
        try createAllocatedCache(
            at: target.appendingPathComponent("aarch64-apple-darwin/release/deps")
        )
        // 根级 cargo doc
        try createAllocatedCache(at: target.appendingPathComponent("doc"))

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: true,
            home: root.appendingPathComponent("home"),
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
        let paths = Set(report.items.map(\.path))

        // target 根条目不应再出现，取而代之的是 artifact 级条目。
        XCTAssertFalse(paths.contains(target.standardizedFileURL))
        XCTAssertTrue(paths.contains(debug.appendingPathComponent("deps").standardizedFileURL))
        XCTAssertTrue(paths.contains(debug.appendingPathComponent("incremental").standardizedFileURL))
        XCTAssertTrue(paths.contains(debug.appendingPathComponent("build").standardizedFileURL))
        XCTAssertTrue(paths.contains(debug.appendingPathComponent(".fingerprint").standardizedFileURL))
        XCTAssertTrue(paths.contains(debug.appendingPathComponent("examples").standardizedFileURL))
        XCTAssertTrue(paths.contains(
            target.appendingPathComponent("aarch64-apple-darwin/release/deps").standardizedFileURL
        ))
        XCTAssertTrue(paths.contains(target.appendingPathComponent("doc").standardizedFileURL))

        let byPath = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path, $0) })
        XCTAssertEqual(byPath[debug.appendingPathComponent("incremental").standardizedFileURL]?.risk, .safe)
        XCTAssertEqual(byPath[target.appendingPathComponent("doc").standardizedFileURL]?.risk, .safe)
        XCTAssertEqual(byPath[debug.appendingPathComponent("deps").standardizedFileURL]?.risk, .review)

        // 显示名要能区分 profile 和交叉编译三元组。
        XCTAssertEqual(
            byPath[debug.appendingPathComponent("deps").standardizedFileURL]?.name,
            "deps · debug · rust-app"
        )
        XCTAssertEqual(
            byPath[target.appendingPathComponent("aarch64-apple-darwin/release/deps").standardizedFileURL]?.name,
            "deps · aarch64-apple-darwin/release · rust-app"
        )
    }

    /// Sizqo: after deps/incremental have gone, large static libraries and the
    /// runnable binary directly in debug must still appear, without the parent.
    @MainActor
    func testCargoProfileLooseOutputsAreScannedAndCanJoinQuickClean() throws {
        let root = try temporaryDirectory().resolvingSymlinksInPath()
        defer { try? fileManager.removeItem(at: root) }
        let (_, target, debug) = try makeCargoTarget(in: root)
        try createAllocatedCache(at: debug.appendingPathComponent(".fingerprint"))
        let outputs = [debug.appendingPathComponent("libsizqo_lib.a"),
                       debug.appendingPathComponent("libsizqo_lib.rlib"),
                       debug.appendingPathComponent("sizqo"),
                       target.appendingPathComponent("aarch64-apple-darwin/release/libdemo.a")]
        for output in outputs { try createAllocatedFile(at: output) }
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outputs[2].path)
        let unrelated = debug.appendingPathComponent("notes.txt")
        try createAllocatedFile(at: unrelated)
        let report = CacheScanner.scan(
            projectRoots: [root], deepScan: true, home: root.appendingPathComponent("home"),
            includeSystemCaches: false, progress: { _ in }, environment: [:]
        )
        let suite = "CargoOutputs-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DevSweepStore(defaults: defaults)
        for output in outputs {
            let item = try XCTUnwrap(report.items.first { $0.path == output.standardizedFileURL }, output.path)
            XCTAssertEqual(item.risk, .review)
            XCTAssertFalse(item.isSelected)
            XCTAssertEqual(item.expectedFileIdentity?.kind, .regular)
            XCTAssertEqual(store.addToQuickClean([item]).added, 1)
        }
        XCTAssertFalse(report.items.contains { $0.path == debug || $0.path == target || $0.path == unrelated })
        XCTAssertTrue(store.quickCleanEntries.allSatisfy(\.isCargoBuildFile))
        let freshItems = QuickCleanInspector.executableItems(for: store.quickCleanEntries)
        XCTAssertEqual(Set(freshItems.map(\.path)), Set(outputs))
        XCTAssertTrue(freshItems.allSatisfy { $0.kind == .trash })
        XCTAssertNotNil(CacheScanner.cargoProfileLockPath(forArtifact: outputs[0]))
        XCTAssertNil(CacheScanner.cargoBuildFileProfile(for: unrelated))
    }

    func testNewCargoBuildLockProtectsLooseOutputsAndDeletion() throws {
        let root = try temporaryDirectory().resolvingSymlinksInPath()
        defer { try? fileManager.removeItem(at: root) }
        let (_, target, debug) = try makeCargoTarget(in: root)
        let output = debug.appendingPathComponent("libsizqo.a")
        try createAllocatedFile(at: output)
        let item = CacheItem(category: "Rust / Tauri 项目", name: "libsizqo.a", path: output, size: 1_100_000, risk: .review)
        let lock = debug.appendingPathComponent(".cargo-build-lock")
        fileManager.createFile(atPath: lock.path, contents: Data())
        let descriptor = open(lock.path, O_RDWR)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { flock(descriptor, LOCK_UN); close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        let report = CacheScanner.scan(
            projectRoots: [root], deepScan: true, home: root.appendingPathComponent("home"),
            includeSystemCaches: false, progress: { _ in }, environment: [:]
        )
        XCTAssertEqual(report.items.first { $0.path == output }?.risk, .manual)
        let cleanup = CacheCleaner.clean([item], context: DeletionContext(
            whitelistedPaths: [], projectRoots: [root], allowedPaths: [output]
        ))
        XCTAssertEqual(cleanup.failures.count, 1)
        XCTAssertTrue(cleanup.removed.isEmpty)
        XCTAssertTrue(fileManager.fileExists(atPath: output.path))
        XCTAssertTrue(CacheScanner.cargoLockPaths(forArtifact: output).contains(target.appendingPathComponent(".cargo-build-lock")))
    }

    func testElectronDistributionIsCountedOnceThroughNodeModules() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let modules = root.appendingPathComponent("solo-office/node_modules")
        let electronDist = modules.appendingPathComponent("electron/dist")
        try createAllocatedCache(at: electronDist)
        try Data("{}".utf8).write(to: modules.deletingLastPathComponent().appendingPathComponent("package.json"))
        let report = CacheScanner.scan(
            projectRoots: [root], deepScan: true, home: root.appendingPathComponent("home"),
            includeSystemCaches: false, progress: { _ in }, environment: [:]
        )
        let items = report.items.filter { $0.path.path == modules.path }
        XCTAssertEqual(items.count, 1, report.items.map(\.path.path).joined(separator: "\n"))
        XCTAssertFalse(report.items.contains { $0.path.path == electronDist.path })
        XCTAssertEqual(items.first?.risk, .review)
        XCTAssertEqual(items.first?.isSelected, false)
    }

    /// target 下的自定义输出目录（例如 macos-package）不能在拆分后消失。
    func testCargoTargetKeepsCustomOutputDirectories() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let (_, target, _) = try makeCargoTarget(in: root)
        try createAllocatedCache(at: target.appendingPathComponent("debug/deps"))
        let package = target.appendingPathComponent("macos-package")
        try createAllocatedCache(at: package)

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: true,
            home: root.appendingPathComponent("home"),
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
        let item = report.items.first { $0.path == package.standardizedFileURL }
        XCTAssertEqual(item?.category, "Rust / Tauri 项目")
        XCTAssertEqual(item?.risk, .review)
    }

    /// 构建进行中（cargo 持有 .cargo-lock）时，cargo artifact 必须禁止清理。
    func testCargoArtifactsAreProtectedWhileBuildHoldsLock() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let (_, _, debug) = try makeCargoTarget(in: root)
        try createAllocatedCache(at: debug.appendingPathComponent("incremental"))
        let lock = debug.appendingPathComponent(".cargo-lock")
        try Data().write(to: lock)

        // 模拟 cargo 持有构建锁：本进程用 flock 锁住 .cargo-lock。
        let descriptor = open(lock.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: true,
            home: root.appendingPathComponent("home"),
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
        let item = report.items.first {
            $0.path == debug.appendingPathComponent("incremental").standardizedFileURL
        }
        XCTAssertEqual(item?.risk, .manual)
        XCTAssertEqual(item?.statusTitle, "正在构建")
        XCTAssertFalse(item?.isSelected ?? true)

        // 删除侧 TOCTOU：构建锁仍被持有，清理必须被拒绝。
        let cleanup = CacheCleaner.clean(
            [item!],
            context: DeletionContext(
                whitelistedPaths: [],
                projectRoots: [root],
                allowedPaths: [item!.path]
            )
        )
        XCTAssertTrue(cleanup.removed.isEmpty)
        XCTAssertEqual(cleanup.failures.count, 1)
        XCTAssertTrue(cleanup.failures.first?.1.contains("cargo 正在构建") ?? false)
    }

    /// 删除侧要按 artifact 路径反推出 cargo 的锁文件位置，
    /// 交叉编译（target/<triple>/<profile>）和根级 doc/package 都要覆盖。
    func testCargoArtifactPathDerivesLockLocationSafely() {
        let expected: [(String, Bool)] = [
            ("/a/b/target/debug/deps", true),
            ("/a/b/target/debug/incremental", true),
            ("/a/b/target/debug/.fingerprint", true),
            ("/a/b/target/aarch64-apple-darwin/release/deps", true),
            ("/a/b/target/wasm32-unknown-unknown/debug/incremental", true),
            ("/a/b/target/doc", true),
            ("/a/b/target/package", true),
            // 反例：不能把普通目录误判成 cargo 目标
            ("/a/b/notarget/debug/deps", false),
            ("/a/b/target/random-dir", false),
            ("/a/b/target/debug", false),
            ("/a/node_modules/deps", false),
            ("/a/b/target/x/y/z/deps", false)
        ]
        for (path, shouldResolve) in expected {
            let resolved = CacheScanner.cargoProfileLockPath(forArtifact: URL(fileURLWithPath: path))
            XCTAssertEqual(resolved != nil, shouldResolve, "unexpected result for \(path)")
        }

        // 交叉编译的锁文件应指向 profile 目录本身。
        XCTAssertEqual(
            CacheScanner.cargoProfileLockPath(
                forArtifact: URL(fileURLWithPath: "/a/b/target/aarch64-apple-darwin/release/deps")
            )?.path,
            "/a/b/target/aarch64-apple-darwin/release/.cargo-lock"
        )
    }

    /// 批量测量必须在同一批参数里对硬链接去重，否则拆分后总大小会被重复累加。
    func testBatchSizeMeasurementDeduplicatesHardLinks() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let first = root.appendingPathComponent("deps")
        let second = root.appendingPathComponent("incremental")
        try fileManager.createDirectory(at: first, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: second, withIntermediateDirectories: true)

        let shared = first.appendingPathComponent("shared.bin")
        try Data(repeating: 0xA5, count: 2_100_000).write(to: shared)
        try fileManager.linkItem(at: shared, to: second.appendingPathComponent("shared.bin"))
        try Data(repeating: 0xA5, count: 1_100_000)
            .write(to: second.appendingPathComponent("own.bin"))

        let measured = StorageMeasurementService.measure([first, second])
        let firstSize = try XCTUnwrap(measured[first.standardizedFileURL.path]).allocatedBytes
        let secondSize = try XCTUnwrap(measured[second.standardizedFileURL.path]).allocatedBytes
        let total = firstSize + secondSize

        // 两个目录合计约 3.2 MB；若硬链接被重复计算会接近 5.3 MB。
        XCTAssertGreaterThan(firstSize, 0)
        XCTAssertGreaterThan(secondSize, 0)
        XCTAssertLessThan(total, 4_000_000, "hardlinked file must not be counted twice")
        XCTAssertGreaterThan(total, 3_000_000)
    }

    func testNewProjectArtifactRulesCoverModernToolchains() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        XCTAssertNotNil(CacheScanner.generatedRule(for: root.appendingPathComponent(".terragrunt-cache")))
        XCTAssertNotNil(CacheScanner.generatedRule(for: root.appendingPathComponent(".astro")))
        XCTAssertNotNil(CacheScanner.generatedRule(for: root.appendingPathComponent("zig-out")))

        let android = root.appendingPathComponent("android/app")
        try fileManager.createDirectory(at: android, withIntermediateDirectories: true)
        try Data().write(to: android.appendingPathComponent("build.gradle"))
        XCTAssertEqual(CacheScanner.generatedRule(for: android.appendingPathComponent(".cxx"))?.category, "Android 项目")
        XCTAssertNil(CacheScanner.generatedRule(for: root.appendingPathComponent(".cxx")))
    }

    func testScannerMatchesCustomXcodeDerivedDataDirectoriesBySignature() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(
            at: root.appendingPathComponent("CCRBar.xcodeproj"),
            withIntermediateDirectories: true
        )
        let workspaceRoot = root.appendingPathComponent("WorkspaceProject")
        try fileManager.createDirectory(
            at: workspaceRoot.appendingPathComponent("Workspace.xcworkspace"),
            withIntermediateDirectories: true
        )

        let releaseBuild = root.appendingPathComponent("build-release-0.1.5")
        try createAllocatedCache(at: releaseBuild.appendingPathComponent("ModuleCache.noindex"))
        try createAllocatedCache(at: releaseBuild.appendingPathComponent("Index.noindex"))
        try fileManager.createDirectory(
            at: releaseBuild.appendingPathComponent("Build/Products/Release/CCRBar.app"),
            withIntermediateDirectories: true
        )

        let platformReleaseBuild = root.appendingPathComponent("build-release-device")
        try createAllocatedCache(at: platformReleaseBuild.appendingPathComponent("Build"))
        try createAllocatedCache(at: platformReleaseBuild.appendingPathComponent("Index.noindex"))
        try fileManager.createDirectory(
            at: platformReleaseBuild.appendingPathComponent("Build/Products/Release-iphoneos/CCRBar.app"),
            withIntermediateDirectories: true
        )

        let archivedBuild = root.appendingPathComponent("build-release-archive")
        try createAllocatedCache(at: archivedBuild.appendingPathComponent("Build"))
        try createAllocatedCache(at: archivedBuild.appendingPathComponent("Logs"))
        try fileManager.createDirectory(
            at: archivedBuild.appendingPathComponent("Build/Archives/2026-09-02/CCRBar.xcarchive"),
            withIntermediateDirectories: true
        )

        let packagedBuild = root.appendingPathComponent("build-release-package")
        try createAllocatedCache(at: packagedBuild.appendingPathComponent("Build"))
        try createAllocatedCache(at: packagedBuild.appendingPathComponent("Logs"))
        try createAllocatedFile(at: packagedBuild.appendingPathComponent("CCRBar-0.1.7-macos.zip"))

        let workspaceBuild = workspaceRoot.appendingPathComponent("build-workspace")
        try createAllocatedCache(at: workspaceBuild.appendingPathComponent("Build"))
        try createAllocatedCache(at: workspaceBuild.appendingPathComponent("ModuleCache.noindex"))

        let testBuild = root.appendingPathComponent("build-tests-stop8")
        try createAllocatedCache(at: testBuild.appendingPathComponent("Build"))
        try createAllocatedCache(at: testBuild.appendingPathComponent("Logs"))

        let misleadingBuild = root.appendingPathComponent("build-output")
        try createAllocatedCache(at: misleadingBuild)

        let weakBuild = root.appendingPathComponent("build-weak")
        try createAllocatedCache(at: weakBuild.appendingPathComponent("Build"))

        let outsideProject = root.appendingPathComponent("ordinary")
        let outsideBuild = outsideProject.appendingPathComponent("build-release-0.1.5")
        try createAllocatedCache(at: outsideBuild.appendingPathComponent("ModuleCache.noindex"))
        try createAllocatedCache(at: outsideBuild.appendingPathComponent("Index.noindex"))

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: false,
            home: root.appendingPathComponent("empty-home"),
            includeSystemCaches: false,
            progress: { _ in }
        )

        let items = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path, $0) })
        XCTAssertEqual(items[releaseBuild.standardizedFileURL]?.category, "Apple 项目")
        XCTAssertEqual(items[releaseBuild.standardizedFileURL]?.risk, .review)
        XCTAssertFalse(items[releaseBuild.standardizedFileURL]?.isSelected ?? true)
        XCTAssertEqual(items[testBuild.standardizedFileURL]?.category, "Apple 项目")
        XCTAssertTrue(items[platformReleaseBuild.standardizedFileURL]?.note.contains("Release 产物") ?? false)
        XCTAssertTrue(items[archivedBuild.standardizedFileURL]?.note.contains("Release 产物") ?? false)
        XCTAssertTrue(items[packagedBuild.standardizedFileURL]?.note.contains("Release 产物") ?? false)
        XCTAssertEqual(items[workspaceBuild.standardizedFileURL]?.category, "Apple 项目")
        XCTAssertNil(items[misleadingBuild.standardizedFileURL])
        XCTAssertNil(items[weakBuild.standardizedFileURL])
        XCTAssertNil(items[outsideBuild.standardizedFileURL])
    }

    func testScannerMatchesVersionedProjectReleasesAndInstallers() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        try Data("{}".utf8).write(to: root.appendingPathComponent("package.json"))

        let releaseDirectory = root.appendingPathComponent("release-v2.5.6/final-assets")
        try createAllocatedCache(at: releaseDirectory)
        let releaseRoot = releaseDirectory.deletingLastPathComponent()

        let outputDirectory = root.appendingPathComponent("output")
        try createAllocatedCache(at: outputDirectory)

        let installer = root.appendingPathComponent("OctoShrink-2.5.24.pkg")
        try createAllocatedFile(at: installer)

        let unversionedInstaller = root.appendingPathComponent("OctoShrink-latest.pkg")
        try createAllocatedFile(at: unversionedInstaller)

        let misleadingRelease = root.appendingPathComponent("release-v2.5.7")
        try createAllocatedCache(at: misleadingRelease.appendingPathComponent("notes"))

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: false,
            home: root.appendingPathComponent("empty-home"),
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )

        let items = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path, $0) })
        XCTAssertEqual(items[releaseRoot.standardizedFileURL]?.category, "项目生成物")
        XCTAssertEqual(items[releaseRoot.standardizedFileURL]?.risk, .review)
        XCTAssertFalse(items[releaseRoot.standardizedFileURL]?.isSelected ?? true)
        XCTAssertEqual(items[outputDirectory.standardizedFileURL]?.category, "项目生成物")
        XCTAssertEqual(items[installer.standardizedFileURL]?.category, "项目生成物")
        XCTAssertEqual(items[installer.standardizedFileURL]?.risk, .review)
        XCTAssertFalse(items[installer.standardizedFileURL]?.isSelected ?? true)
        XCTAssertNil(items[unversionedInstaller.standardizedFileURL])
        XCTAssertNil(items[misleadingRelease.standardizedFileURL])
    }

    func testProjectLogsRequireAProjectMarker() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let service = root.appendingPathComponent("service")
        let nestedApp = service.appendingPathComponent("app")
        let ordinary = root.appendingPathComponent("ordinary")
        try fileManager.createDirectory(at: nestedApp, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: ordinary, withIntermediateDirectories: true)
        try Data().write(to: service.appendingPathComponent("pom.xml"))

        let nacos = root.appendingPathComponent("nacos")
        try fileManager.createDirectory(at: nacos.appendingPathComponent("conf"), withIntermediateDirectories: true)
        try Data().write(to: nacos.appendingPathComponent("conf/application.properties"))

        let directRule = CacheScanner.generatedRule(for: service.appendingPathComponent("logs"))
        let nestedRule = CacheScanner.generatedRule(for: nestedApp.appendingPathComponent("log"))

        XCTAssertEqual(directRule?.category, "项目日志")
        XCTAssertEqual(directRule?.risk, .review)
        XCTAssertEqual(nestedRule?.category, "项目日志")
        XCTAssertEqual(CacheScanner.generatedRule(for: nacos.appendingPathComponent("logs"))?.category, "项目日志")
        XCTAssertNil(CacheScanner.generatedRule(for: ordinary.appendingPathComponent("logs")))
    }

    func testDeepScanFindsNestedApplicationLogs() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let service = root.appendingPathComponent("company/product/service")
        let logs = service.appendingPathComponent("app/logs")
        try fileManager.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data().write(to: service.appendingPathComponent("pom.xml"))
        try Data(repeating: 0xA5, count: 1_100_000).write(to: logs.appendingPathComponent("service.log"))

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: true,
            home: root.appendingPathComponent("empty-home"),
            includeSystemCaches: false,
            progress: { _ in }
        )

        XCTAssertTrue(report.items.contains { $0.path == logs.standardizedFileURL && $0.category == "项目日志" })
    }

    func testScannerFindsNestedSoftwareUpdateResidues() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expectedPaths = [
            "Library/Caches/Mozilla/updates/0/update.mar",
            "Library/Caches/SomeUpdater/staging/update.zip",
            "Library/Caches/TencentDocs/downloads/TencentDocs-9.9.9.zip"
        ]
        for relativePath in expectedPaths {
            let file = home.appendingPathComponent(relativePath)
            try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0xA5, count: 1_100_000).write(to: file)
        }

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in }
        )
        let scannedPaths = Set(report.items.map(\.path))

        for relativePath in expectedPaths {
            XCTAssertTrue(scannedPaths.contains(home.appendingPathComponent(relativePath).standardizedFileURL))
        }
    }

    func testScannerFindsUpdateResiduesAcrossCommonUserLocations() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expectedPaths = [
            "Library/Application Support/Acme/Updater/staging/Acme-2.0.dmg",
            "Library/Application Support/Acme/Updater/downloads/archive.tar",
            "Library/Containers/com.acme.app/Data/Library/Application Support/Squirrel/pending/update.pkg",
            "Library/Containers/com.acme.app/Data/Library/HTTPStorages/Updater/pending/update.delta",
            "Library/Group Containers/group.acme/Library/Caches/Sparkle/downloads/release.zip",
            "Library/Group Containers/group.acme/Library/HTTPStorages/Sparkle/downloads/release.patch",
            "Library/HTTPStorages/com.acme/updates/update.patch"
        ]
        for relativePath in expectedPaths {
            let file = home.appendingPathComponent(relativePath)
            try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0xA5, count: 1_100_000).write(to: file)
        }

        let unrelatedArchive = home.appendingPathComponent("Library/Application Support/Acme/Documents/archive.zip")
        try fileManager.createDirectory(at: unrelatedArchive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xA5, count: 1_100_000).write(to: unrelatedArchive)
        let misleadingArchive = home.appendingPathComponent("Library/Application Support/Acme/customer-update.zip")
        try Data(repeating: 0xA5, count: 1_100_000).write(to: misleadingArchive)
        let partialDownload = home.appendingPathComponent("Library/Application Support/Acme/Updater/pending/App.download")
        try createAllocatedCache(at: partialDownload)

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in }
        )
        let scannedPaths = Set(report.items.map(\.path))

        for relativePath in expectedPaths {
            XCTAssertTrue(scannedPaths.contains(home.appendingPathComponent(relativePath).standardizedFileURL))
        }
        XCTAssertTrue(scannedPaths.contains(partialDownload.standardizedFileURL))
        XCTAssertFalse(scannedPaths.contains(unrelatedArchive.standardizedFileURL))
        XCTAssertFalse(scannedPaths.contains(misleadingArchive.standardizedFileURL))
    }

    func testScannerFindsCachesInCustomChromiumProfiles() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expectedPaths = [
            "Documents/chrome/Default/Cache",
            "Documents/chrome2/Profile 1/Code Cache"
        ]
        for relativePath in expectedPaths {
            try createAllocatedCache(at: home.appendingPathComponent(relativePath))
        }

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in }
        )
        let scannedPaths = Set(report.items.map(\.path))

        for relativePath in expectedPaths {
            XCTAssertTrue(scannedPaths.contains(home.appendingPathComponent(relativePath).standardizedFileURL))
        }
    }

    func testDependencyStoreRisksAndCustomDenoRootAreConservative() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expectedRisks: [String: RiskLevel] = [
            ".cargo/registry/cache": .safe,
            ".cargo/registry/index": .safe,
            ".cargo/registry/src": .review,
            ".cargo/git/checkouts": .review,
            ".cargo/git/db": .review,
            ".nuget/packages": .review,
            ".pub-cache": .review,
            "custom-deno": .review
        ]
        for relativePath in expectedRisks.keys {
            try createAllocatedCache(at: home.appendingPathComponent(relativePath))
        }

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: ["DENO_DIR": "custom-deno"]
        )
        let scannedItems = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path, $0) })

        for (relativePath, expectedRisk) in expectedRisks {
            let item = scannedItems[home.appendingPathComponent(relativePath).standardizedFileURL]
            XCTAssertEqual(item?.risk, expectedRisk, relativePath)
            if expectedRisk == .review {
                XCTAssertFalse(item?.isSelected ?? true, relativePath)
            }
        }
    }

    func testArtifactContainerCannotBecomeProjectRoot() throws {
        let base = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: base) }

        let nodeModules = base.appendingPathComponent("node_modules")
        let dist = nodeModules.appendingPathComponent("fake-package/dist")
        try fileManager.createDirectory(at: dist, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: nodeModules.appendingPathComponent("fake-package/package.json"))
        try Data(repeating: 0xA5, count: 1_100_000).write(to: dist.appendingPathComponent("bundle.js"))

        // 一定要用独立的 home：这里以前复用 base，而 `temporaryDirectory()` 在
        // macOS 上就在 ~/Library/Developer/CoreSimulator/Devices 里面，真实扫描会
        // 把该目录当成模拟器数据源码，测试结果随本机环境变化。
        let home = base.appendingPathComponent("home")
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)

        // 模拟器 Runtime 属于系统状态，与「项目生成物容器」无关；这里注入空清单，
        // 让测试只断言它要断言的规则，不随本机装了哪些 Runtime 变化。
        let report = CacheScanner.scan(
            projectRoots: [nodeModules],
            deepScan: true,
            home: home,
            includeSystemCaches: false,
            simulatorRuntimeLister: EmptySimulatorRuntimeListing(),
            progress: { _ in },
            environment: [:]
        )

        // 该测试只关心「生成物容器不会被当成项目根」。Time Machine 快照是真实
        // 机器状态、与项目扫描无关，因此过滤掉它们再断言（本机可能装有快照）。
        let projectItems = report.items.filter { $0.kind != .timeMachineSnapshot }
        XCTAssertTrue(projectItems.isEmpty, "items: \(projectItems.map(\.path))")
        XCTAssertTrue(report.diagnostics.contains { $0.reason.contains("生成物容器") },
                      "diagnostics: \(report.diagnostics.map(\.reason))")
    }

    func testNormalNodeProjectStillFindsNodeModules() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        try Data("{}".utf8).write(to: root.appendingPathComponent("package.json"))
        try createAllocatedCache(at: root.appendingPathComponent("node_modules"))

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: true,
            home: root.appendingPathComponent("home"),
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )

        let item = report.items.first { $0.path == root.appendingPathComponent("node_modules") }
        XCTAssertEqual(item?.risk, .review)
        XCTAssertFalse(item?.isSelected ?? true)
    }

    func testMonorepoMarkersAllowNestedProjectArtifacts() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }

        try Data("packages:\n  - apps/*\n".utf8).write(to: root.appendingPathComponent("pnpm-workspace.yaml"))
        let app = root.appendingPathComponent("apps/web")
        try fileManager.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: app.appendingPathComponent("package.json"))
        try createAllocatedCache(at: app.appendingPathComponent(".next"))

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: true,
            home: root.appendingPathComponent("home"),
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )

        let item = report.items.first { $0.path == app.appendingPathComponent(".next") }
        XCTAssertEqual(item?.category, "Node.js 项目")
        XCTAssertEqual(item?.risk, .safe)
    }

    func testCachedirTagRequiresExactSignatureAndRegularFile() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let valid = root.appendingPathComponent("valid")
        let invalid = root.appendingPathComponent("invalid")
        let symlink = root.appendingPathComponent("symlink")
        let empty = root.appendingPathComponent("empty")
        for directory in [valid, invalid, symlink, empty] {
            try createAllocatedCache(at: directory)
        }

        let signature = "Signature: 8a477f597d28d172789f06886806bc55\n"
        try Data(signature.utf8).write(to: valid.appendingPathComponent("CACHEDIR.TAG"))
        try Data("Signature: invalid\n".utf8).write(to: invalid.appendingPathComponent("CACHEDIR.TAG"))
        try fileManager.createSymbolicLink(
            at: symlink.appendingPathComponent("CACHEDIR.TAG"),
            withDestinationURL: valid.appendingPathComponent("CACHEDIR.TAG")
        )
        try Data().write(to: empty.appendingPathComponent("CACHEDIR.TAG"))

        XCTAssertTrue(CacheScanner.hasValidCacheDirectoryTag(valid))
        XCTAssertFalse(CacheScanner.hasValidCacheDirectoryTag(invalid))
        XCTAssertFalse(CacheScanner.hasValidCacheDirectoryTag(symlink))
        XCTAssertFalse(CacheScanner.hasValidCacheDirectoryTag(empty))
    }

    func testCachedirTagProvidesCacheEvidenceForProjectDirectory() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let cache = root.appendingPathComponent("generated-cache")
        try createAllocatedCache(at: cache)
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)
            .write(to: cache.appendingPathComponent("CACHEDIR.TAG"))

        let report = CacheScanner.scan(
            projectRoots: [root],
            deepScan: true,
            home: root.appendingPathComponent("home"),
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
        let item = report.items.first { $0.path == cache.standardizedFileURL }
        XCTAssertEqual(item?.category, "其他开发缓存")
        XCTAssertEqual(item?.risk, .safe)
    }

    func testAIWorktreeCanBeScannedWithoutTreatingAgentRootAsArtifact() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }
        let worktrees = home.appendingPathComponent(".codex/worktrees")
        let project = worktrees.appendingPathComponent("project")
        try fileManager.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
        try createAllocatedCache(at: project.appendingPathComponent("node_modules"))

        let report = CacheScanner.scan(
            projectRoots: [worktrees],
            deepScan: true,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )

        XCTAssertTrue(report.items.contains { $0.path == project.appendingPathComponent("node_modules") })
        XCTAssertFalse(report.items.contains { $0.path == home.appendingPathComponent(".codex") })
        XCTAssertFalse(report.items.contains { $0.path == worktrees })
    }

    func testDangerousProjectRootIsIgnoredInsteadOfScanningWholeDisk() throws {
        let fakeHome = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: fakeHome) }

        let report = CacheScanner.scan(
            projectRoots: [URL(fileURLWithPath: "/")],
            deepScan: true,
            home: fakeHome,
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )

        XCTAssertTrue(report.scannedRoots.isEmpty)
        XCTAssertFalse(report.items.contains { $0.path.path == "/" })
    }

    func testNewDatabaseAPICICachesAreScopedToExplicitLeaves() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }
        let expected: [(String, String, RiskLevel)] = [
            ("Library/Caches/com.sequel-ace.sequel-ace", "数据库工具", .safe),
            ("Library/Caches/com.navicat.test", "数据库工具", .safe),
            ("Library/Caches/com.dbeaver.test", "数据库工具", .safe),
            ("Library/Caches/com.postmanlabs.mac", "API / 调试工具", .safe),
            ("Library/Caches/com.github.GitHubDesktop", "开发工具", .safe),
            ("Library/Caches/SentryCrash", "开发工具", .review),
            (".cache/gitlab-runner", "CI/CD", .safe),
            (".tnpm/_cacache", "包管理器", .safe)
        ]
        for (relativePath, _, _) in expected {
            try createAllocatedCache(at: home.appendingPathComponent(relativePath))
        }
        try createAllocatedCache(at: home.appendingPathComponent("Library/Application Support/Postman"))

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            progress: { _ in },
            environment: [:]
        )
        let items = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path, $0) })
        for (relativePath, category, risk) in expected {
            let item = items[home.appendingPathComponent(relativePath).standardizedFileURL]
            XCTAssertEqual(item?.category, category, relativePath)
            XCTAssertEqual(item?.risk, risk, relativePath)
        }
        XCTAssertFalse(report.items.contains { $0.path == home.appendingPathComponent("Library/Application Support/Postman") })
    }

    private func temporaryDirectory() throws -> URL {
        let url = fileManager.temporaryDirectory.appendingPathComponent("DevSweepTests-\(UUID().uuidString)")
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Electron / Chromium 系的 `Application Support/<App>/{Cache,Code Cache,GPUCache,...}`
    /// 只能按目录名动态发现；同时必须跳过可能持有离线数据/登录态的目录，以及已经
    /// 由专门规则覆盖的 IDE 宿主。这个测试把「发现什么」和「绝不发现什么」都钉住。
    func testElectronAppSupportCachesAreDiscoveredButSensitiveDirsSkipped() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let support = home.appendingPathComponent("Library/Application Support")
        let discovered = [
            "SomeChat/Code Cache",
            "SomeChat/GPUCache",
            "NetDisk/Cache",
            "NetDisk/DawnGraphiteCache",
            "FooClient/session/Code Cache",
            "BarApp/ShaderCache"
        ]
        let mustNotDiscover = [
            // 可能持有离线数据或登录态，绝不当纯缓存清掉。
            "SomeChat/Local Storage",
            "SomeChat/IndexedDB",
            "SomeChat/databases",
            "SomeChat/Service Worker",
            "SomeChat/Session Storage",
            // 系统托管目录。
            "CloudDocs/Cache",
            "com.apple.sharedfilelist/Cache"
        ]
        for relative in discovered + mustNotDiscover {
            try createAllocatedCache(at: support.appendingPathComponent(relative))
        }

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            simulatorRuntimeLister: EmptySimulatorRuntimeListing(),
            progress: { _ in },
            environment: [:]
        )
        let paths = Set(report.items.map { $0.path.standardizedFileURL.path })

        for relative in discovered {
            let url = support.appendingPathComponent(relative).standardizedFileURL
            XCTAssertTrue(paths.contains(url.path), "应发现 \(relative)")
            XCTAssertEqual(report.items.first { $0.path.standardizedFileURL.path == url.path }?.category,
                           "应用缓存", relative)
        }
        for relative in mustNotDiscover {
            let url = support.appendingPathComponent(relative).standardizedFileURL
            XCTAssertFalse(paths.contains(url.path), "不应发现 \(relative)")
        }

        // IDE 宿主（Code / Cursor）已有专门的固定规则。动态发现必须跳过它们，
        // 否则同一路径会出现两条（一条 IDE、一条应用缓存）。这里只钉「不会重复」。
        for relative in ["Code/Cache", "Cursor/GPUCache"] {
            let url = support.appendingPathComponent(relative).standardizedFileURL
            let matches = report.items.filter { $0.path.standardizedFileURL.path == url.path }
            XCTAssertLessThanOrEqual(matches.count, 1, "\(relative) 不能被重复列入")
            XCTAssertFalse(matches.contains { $0.category == "应用缓存" },
                           "\(relative) 不应由动态发现归入应用缓存")
        }
    }

    func testScopedProfilesFindCacheLeavesAndKeepAccountData() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }
        let recognized = [
            "Library/Application Support/TDAppDesktop/users/123/Cache",
            "Library/Application Support/微信开发者工具/Partitions/simulator_0/Code Cache",
            "Library/Application Support/微信开发者工具/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/WeappCache/WeappCompileCache",
            "Library/Application Support/aDrive/Partitions/adrive/Cache",
            "Library/Application Support/WXWorkLocal/Partitions/webview/GPUCache",
            "Library/Application Support/Citro Labs/ego lite/Profile 12/Cache",
            "Library/Caches/Citro Labs/ego lite/Profile 12/Code Cache",
            "Library/Caches/Codex/Default/Code Cache",
            "Library/Caches/com.tencent.workbuddy.mac.BundleMigration/downloads",
            "Library/Caches/com.tencent.workbuddy.mac.BundleMigration/extracted",
            "Library/Application Support/Adobe/ExtensibilityLibrary/Log",
            ".local/share/mimocode/log"
        ]
        let excluded = [
            "Library/Application Support/TDAppDesktop/users/123/Service Worker/CacheStorage",
            "Library/Application Support/TDAppDesktop/users/123/IndexedDB",
            "Library/Application Support/TDAppDesktop/users/other/Cache",
            "Library/Application Support/aDrive/Partitions/adrive/Local Storage",
            "Library/Application Support/UnknownApp/Partitions/default/Cache",
            "Library/Application Support/微信开发者工具/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/WeappCache/WeappApiMock",
            "Library/Caches/com.tencent.workbuddy.mac.BundleMigration/backups"
        ]
        for relative in recognized + excluded {
            try createAllocatedCache(at: home.appendingPathComponent(relative))
        }
        let linkedLeaf = home.appendingPathComponent("Library/Application Support/TDAppDesktop/users/123/GPUCache")
        try fileManager.createSymbolicLink(at: linkedLeaf, withDestinationURL: home.appendingPathComponent(excluded[0]))

        let disk = home.appendingPathComponent(".colima/_lima/_disks/colima-work/datadisk")
        let package = home.appendingPathComponent("Library/Application Support/Adobe/com.adobe.ARMDC.ARM/AcrobatSCADCUpd12345.pkg")
        let unrelatedPackage = package.deletingLastPathComponent().appendingPathComponent("my-document.pkg")
        for path in [disk, package, unrelatedPackage] {
            try fileManager.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 42, count: 2 * 1024 * 1024).write(to: path)
        }

        let report = CacheScanner.scan(
            projectRoots: [], deepScan: false, home: home, includeSystemCaches: false,
            simulatorRuntimeLister: EmptySimulatorRuntimeListing(), progress: { _ in }, environment: [:]
        )
        let items = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path.path, $0) })
        let known = Set(CacheScanner.knownCacheLocations(home: home).map { $0.url.standardizedFileURL.path })
        for relative in recognized {
            let path = home.appendingPathComponent(relative).standardizedFileURL.path
            XCTAssertEqual(items[path]?.risk, .review, relative)
            XCTAssertEqual(items[path]?.isSelected, false, relative)
            XCTAssertTrue(known.contains(path), relative)
        }
        for path in excluded.map({ home.appendingPathComponent($0) }) + [unrelatedPackage, linkedLeaf] {
            let standardized = path.standardizedFileURL.path
            XCTAssertNil(items[standardized], standardized)
            XCTAssertFalse(known.contains(standardized), standardized)
        }
        XCTAssertEqual(items[package.path]?.risk, .review)
        XCTAssertEqual(items[disk.path]?.risk, .manual)
        XCTAssertEqual(items[disk.path]?.isSelected, false)
        XCTAssertTrue(known.contains(disk.standardizedFileURL.path))
    }

    func testT3CodexNpmCacheRequiresExpectedStructureAndScope() throws {
        var homes: [URL] = []
        defer { for home in homes { try? fileManager.removeItem(at: home) } }

        func makeHome() throws -> URL {
            let home = try temporaryDirectory()
            homes.append(home)
            return home
        }

        let relativeCache = ".t3/caches/npm/%40openai%2Fcodex/_cacache"
        let blob = "content-v2/sha512/ab/cd/" + String(repeating: "e", count: 124)
        let validHome = try makeHome()
        let validCache = validHome.appendingPathComponent(relativeCache)
        try createAllocatedFile(at: validCache.appendingPathComponent(blob))

        let adjacentDirectories = [
            ".t3/logs",
            ".t3/sessions",
            ".t3/caches/npm/_logs",
            ".t3/caches/npm/%40openai%2Fcodex/logs",
            ".t3/caches/npm/%40openai%2Fcodex/sessions"
        ]
        for relative in adjacentDirectories {
            try createAllocatedCache(at: validHome.appendingPathComponent(relative))
        }

        let unknownPackage = ".t3/caches/npm/%40openai%2Fother/_cacache"
        try createAllocatedFile(
            at: validHome.appendingPathComponent(unknownPackage)
                .appendingPathComponent(blob)
        )
        let excludedPaths = adjacentDirectories + [unknownPackage]

        let validPath = validCache.standardizedFileURL.path
        let items = scannedItems(in: validHome)
        let item = try XCTUnwrap(items[validPath])
        XCTAssertEqual(item.category, "AI Agent")
        XCTAssertEqual(item.risk, .review)
        XCTAssertFalse(item.isSelected)

        let known = CacheScanner.knownCacheLocations(home: validHome)
        let knownItem = try XCTUnwrap(known.first { $0.url.standardizedFileURL.path == validPath })
        XCTAssertEqual(knownItem.category, "AI Agent")
        XCTAssertEqual(knownItem.risk, .review)
        let context = DeletionContext(whitelistedPaths: [], projectRoots: [], home: validHome, allowedPaths: [validCache])
        XCTAssertNoThrow(try DeletionValidator.validate(item: item, context: context))
        try fileManager.removeItem(at: validCache.appendingPathComponent(blob))
        XCTAssertThrowsError(try DeletionValidator.validate(item: item, context: context))

        for relative in [".t3", ".t3/caches", ".t3/caches/npm", ".t3/caches/npm/%40openai%2Fcodex"] {
            let path = validHome.appendingPathComponent(relative).standardizedFileURL.path
            XCTAssertNil(items[path], "父目录不能覆盖 \(relative)")
            XCTAssertFalse(known.contains { $0.url.standardizedFileURL.path == path }, relative)
        }
        for relative in excludedPaths {
            let path = validHome.appendingPathComponent(relative).standardizedFileURL.path
            XCTAssertNil(items[path], relative)
            XCTAssertFalse(known.contains { $0.url.standardizedFileURL.path == path }, relative)
        }

        let missingLayoutHome = try makeHome()
        try createAllocatedCache(at: missingLayoutHome.appendingPathComponent(relativeCache))

        let emptyPayloadHome = try makeHome()
        let emptyPayloadCache = emptyPayloadHome.appendingPathComponent(relativeCache)
        try createAllocatedCache(at: emptyPayloadCache)
        try fileManager.createDirectory(
            at: emptyPayloadCache.appendingPathComponent(blob).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: emptyPayloadCache.appendingPathComponent(blob))

        let symlinkHome = try makeHome()
        let symlinkCache = symlinkHome.appendingPathComponent(relativeCache)
        let symlinkTarget = symlinkHome.appendingPathComponent("fixtures/valid-npm-cache")
        try createAllocatedFile(at: symlinkTarget.appendingPathComponent(blob))
        try fileManager.createDirectory(at: symlinkCache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: symlinkCache, withDestinationURL: symlinkTarget)

        for (name, home) in [
            ("缺少结构", missingLayoutHome),
            ("空内容文件", emptyPayloadHome),
            ("符号链接", symlinkHome)
        ] {
            let path = home.appendingPathComponent(relativeCache).standardizedFileURL.path
            let parent = home.appendingPathComponent(".t3/caches/npm/%40openai%2Fcodex")
                .standardizedFileURL.path
            let caseItems = scannedItems(in: home)
            let caseKnown = CacheScanner.knownCacheLocations(home: home)
            XCTAssertNil(caseItems[path], name)
            XCTAssertFalse(caseKnown.contains { $0.url.standardizedFileURL.path == path }, name)
            XCTAssertNil(caseItems[parent], name)
            XCTAssertFalse(caseKnown.contains { $0.url.standardizedFileURL.path == parent }, name)
        }
    }

    func testDSHDeepSeekHarnessUpgradeBackupIsManualAndScoped() throws {
        var homes: [URL] = []
        defer { for home in homes { try? fileManager.removeItem(at: home) } }

        func makeHome() throws -> URL {
            let home = try temporaryDirectory()
            homes.append(home)
            return home
        }

        let relativeApp = ".dsh/upgrade-backups/DeepSeek Harness-0.3.0-rc.5.app"
        let validHome = try makeHome()
        let validApp = validHome.appendingPathComponent(relativeApp)
        try createAllocatedFile(at: validApp.appendingPathComponent("Contents/Info.plist"))

        let otherApps = [".dsh/upgrade-backups/AnotherApp-1.0.app"]
        for relative in otherApps {
            try createAllocatedFile(
                at: validHome.appendingPathComponent(relative).appendingPathComponent("Contents/Info.plist")
            )
        }
        let stateDirectories = [".dsh/state", ".dsh/sessions", ".dsh/logs"]
        for relative in stateDirectories {
            try createAllocatedCache(at: validHome.appendingPathComponent(relative))
        }

        let validPath = validApp.standardizedFileURL.path
        let items = scannedItems(in: validHome)
        let item = try XCTUnwrap(items[validPath])
        XCTAssertEqual(item.risk, .manual)
        XCTAssertFalse(item.isSelected)

        let known = CacheScanner.knownCacheLocations(home: validHome)
        let knownItem = try XCTUnwrap(known.first { $0.url.standardizedFileURL.path == validPath })
        XCTAssertEqual(knownItem.risk, .manual)

        for relative in [".dsh", ".dsh/upgrade-backups"] {
            let path = validHome.appendingPathComponent(relative).standardizedFileURL.path
            XCTAssertNil(items[path], "父目录不能覆盖 \(relative)")
            XCTAssertFalse(known.contains { $0.url.standardizedFileURL.path == path }, relative)
        }
        for relative in otherApps + stateDirectories {
            let path = validHome.appendingPathComponent(relative).standardizedFileURL.path
            XCTAssertNil(items[path], relative)
            XCTAssertFalse(known.contains { $0.url.standardizedFileURL.path == path }, relative)
        }

        let missingInfoHome = try makeHome()
        let missingInfoApp = missingInfoHome.appendingPathComponent(relativeApp)
        try createAllocatedFile(at: missingInfoApp.appendingPathComponent("Contents/Resources/payload.bin"))

        let linkedInfoHome = try makeHome()
        let linkedInfoApp = linkedInfoHome.appendingPathComponent(relativeApp)
        try createAllocatedFile(at: linkedInfoApp.appendingPathComponent("Contents/Resources/payload.bin"))
        let infoTarget = linkedInfoHome.appendingPathComponent("fixtures/Info.plist")
        try createAllocatedFile(at: infoTarget)
        try fileManager.createSymbolicLink(
            at: linkedInfoApp.appendingPathComponent("Contents/Info.plist"),
            withDestinationURL: infoTarget
        )

        for (name, home) in [("缺少 Info.plist", missingInfoHome), ("Info.plist 符号链接", linkedInfoHome)] {
            let path = home.appendingPathComponent(relativeApp).standardizedFileURL.path
            let caseItems = scannedItems(in: home)
            let caseKnown = CacheScanner.knownCacheLocations(home: home)
            XCTAssertNil(caseItems[path], name)
            XCTAssertFalse(caseKnown.contains { $0.url.standardizedFileURL.path == path }, name)
        }
    }

    func testVideoFrameOutputRequiresBuildEvidenceAndContainsOnlyFrames() throws {
        let project = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: project) }
        let frames = project.appendingPathComponent("frames")
        try fileManager.createDirectory(at: frames, withIntermediateDirectories: true)
        let png = frames.appendingPathComponent("f00001.png")
        try Data(repeating: 42, count: 2 * 1024 * 1024).write(to: png)
        XCTAssertNil(CacheScanner.generatedRule(for: frames))

        try "frames/\n".write(to: project.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "ffmpeg -i frames/f%05d.png output.mp4\n".write(
            to: project.appendingPathComponent("build.sh"), atomically: true, encoding: .utf8
        )
        try Data().write(to: project.appendingPathComponent("render.js"))
        let report = CacheScanner.scan(
            projectRoots: [project], deepScan: false, home: project, includeSystemCaches: false,
            simulatorRuntimeLister: EmptySimulatorRuntimeListing(), progress: { _ in }, environment: [:]
        )
        let item = report.items.first { $0.path.path == frames.path }
        XCTAssertEqual(item?.category, "项目生成物")
        XCTAssertEqual(item?.risk, .review)
        XCTAssertEqual(item?.isSelected, false)
        try Data().write(to: frames.appendingPathComponent("source-drawing.png"))
        XCTAssertNil(CacheScanner.generatedRule(for: frames))
    }

    func testTemporaryDeveloperWorkspacesAreReportedReadOnlyWithEvidence() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let benchmark = root.appendingPathComponent("benchmark.a1B2c3")
        let releaseEvidence = root.appendingPathComponent("release.a1B2c3")
        let unrelated = root.appendingPathComponent("private.a1B2c3")
        let publicBenchmark = root.appendingPathComponent("public.a1B2c3")
        for workspace in [benchmark, releaseEvidence, unrelated, publicBenchmark] {
            try fileManager.createDirectory(
                at: workspace, withIntermediateDirectories: false,
                attributes: [.posixPermissions: workspace == publicBenchmark ? 0o755 : 0o700]
            )
        }
        for workspace in [benchmark, publicBenchmark] {
            try createAllocatedCache(at: workspace.appendingPathComponent("bench-100k"))
            try Data().write(to: workspace.appendingPathComponent("regression.log"))
        }
        try createAllocatedCache(at: unrelated.appendingPathComponent("Documents"))
        try createAllocatedCache(at: releaseEvidence.appendingPathComponent("evidence"))
        try fileManager.createDirectory(
            at: releaseEvidence.appendingPathComponent("source/.git"), withIntermediateDirectories: true
        )
        try fileManager.createSymbolicLink(
            at: root.appendingPathComponent("linked.a1B2c3"), withDestinationURL: benchmark
        )

        var collector = ScanCollector()
        let items = CacheScanner.temporaryWorkspaceItems(at: root, collector: &collector, progress: { _ in })
        XCTAssertEqual(Set(items.map { $0.path.path }), Set([benchmark.path, releaseEvidence.path]))
        XCTAssertTrue(items.allSatisfy { $0.risk == .manual && !$0.isSelected })
    }

    func testTemporaryCleanupFindsOnlyVerifiedBuildAndBenchmarkOutput() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let workspace = root.appendingPathComponent("codetime-tests.a1B2c3")
        try fileManager.createDirectory(
            at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        let swiftBuild = workspace.appendingPathComponent("swiftpm-build")
        try createAllocatedCache(at: swiftBuild)
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)
            .write(to: swiftBuild.appendingPathComponent("CACHEDIR.TAG"))
        try Data("{}".utf8).write(to: swiftBuild.appendingPathComponent("workspace-state.json"))
        let derived = workspace.appendingPathComponent("test-DerivedData")
        let xcodeBuild = derived.appendingPathComponent("Build")
        try createAllocatedCache(at: xcodeBuild)
        try createAllocatedCache(at: derived.appendingPathComponent("Logs"))
        let nestedModules = derived.appendingPathComponent("CompilationCache.noindex")
        try createAllocatedCache(at: nestedModules)
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": "/example/Example.xcodeproj"], format: .xml, options: 0
        )
        try info.write(to: derived.appendingPathComponent("info.plist"))
        let fixture = workspace.appendingPathComponent("bench-1m")
        for name in ["source", "appdata", "cloud"] {
            try fileManager.createDirectory(at: fixture.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try createAllocatedFile(at: fixture.appendingPathComponent("source/f1.bin"))
        try Data().write(to: fixture.appendingPathComponent("appdata/codetime.sqlite"))
        try Data("V3PERF_RESULT {}\nV3PERF_WORKROOT \(fixture.path)\n".utf8)
            .write(to: workspace.appendingPathComponent("regression.log"))
        try createAllocatedCache(at: workspace.appendingPathComponent("source"))
        try createAllocatedCache(at: workspace.appendingPathComponent("perf-unverified"))
        try fileManager.createSymbolicLink(
            at: derived.appendingPathComponent("ModuleCache.noindex"),
            withDestinationURL: workspace.appendingPathComponent("source")
        )

        var collector = ScanCollector()
        let items = CacheScanner.nonOverlappingItems(
            CacheScanner.temporaryWorkspaceItems(at: root, collector: &collector, progress: { _ in })
        )
        let targets = items.filter { $0.kind == .temporaryArtifact }
        XCTAssertEqual(Set(targets.map { $0.path.path }), Set([swiftBuild.path, xcodeBuild.path, fixture.path]))
        XCTAssertTrue(targets.allSatisfy {
            $0.risk == .review && !$0.isSelected && !CleanupSelection.isBatchSelectable($0)
                && QuickCleanInspector.registrationKind(for: $0) == nil
        })
        let nestedCache = try XCTUnwrap(items.first { $0.path.path == nestedModules.path })
        XCTAssertEqual(nestedCache.kind, .temporaryCache)
        XCTAssertEqual(nestedCache.risk, .review)
        XCTAssertFalse(nestedCache.isSelected)
        XCTAssertTrue(CleanupSelection.isBatchSelectable(nestedCache))
        XCTAssertEqual(items.first(where: { $0.path.path == workspace.path })?.kind, .temporaryWorkspace)

        try Data().write(to: fixture.appendingPathComponent("source/notes.md"))
        XCTAssertFalse(TemporaryWorkspace.artifacts(in: workspace).contains {
            $0.standardizedFileURL.path == fixture.path
        })
    }

    func testBuildLogCachesRequirePrivateWorkspaceAndPreserveReleaseEvidence() throws {
        let home = try temporaryDirectory().resolvingSymlinksInPath()
        defer { try? fileManager.removeItem(at: home) }
        let workspace = home.appendingPathComponent("Library/Logs/App-build42-20261226-070314-a1B2c3")
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let dd = workspace.appendingPathComponent("DerivedData-lifetime")
        let modules = dd.appendingPathComponent("ModuleCache.noindex")
        let intermediate = dd.appendingPathComponent("Build/Intermediates.noindex")
        let sdk = dd.appendingPathComponent("SDKExplicitPrecompiledModules")
        let index = dd.appendingPathComponent("Index.noindex")
        for path in [modules, intermediate, sdk, index, dd.appendingPathComponent("Build/Products/Release"),
                     dd.appendingPathComponent("Build/Archives/App.xcarchive"), dd.appendingPathComponent("Logs/Test")] {
            try createAllocatedCache(at: path)
        }
        XCTAssertTrue(TemporaryWorkspace.buildLogCaches(in: workspace).isEmpty)
        try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": "/example/App.xcodeproj"], format: .xml, options: 0
        ).write(to: dd.appendingPathComponent("info.plist"))
        let report = CacheScanner.scan(projectRoots: [], deepScan: true, home: home, includeSystemCaches: false,
                                       simulatorRuntimeLister: EmptySimulatorRuntimeListing(), progress: { _ in }, environment: [:])
        let items = report.items.filter { PathWhitelist.contains($0.path, in: [workspace]) }
        XCTAssertEqual(Set(items.map(\.path.path)), [modules.path, intermediate.path, sdk.path, index.path])
        XCTAssertTrue(items.allSatisfy {
            $0.kind == .temporaryCache && !$0.isSelected && $0.risk == .review
                && CleanupSelection.isBatchSelectable($0)
                && QuickCleanInspector.registrationKind(for: $0, home: home) == .temporaryCache
        })
        let idle = TemporaryTestProcess(path: "/System")
        XCTAssertNoThrow(try TemporaryWorkspace.validateArtifact(modules, home: home, processRunner: idle, xcodeActivity: { .idle }))
        XCTAssertThrowsError(try TemporaryWorkspace.validateArtifact(
            intermediate, home: home, processRunner: TemporaryTestProcess(path: dd.path), xcodeActivity: { .idle }
        ))
        XCTAssertThrowsError(try TemporaryWorkspace.validateArtifact(modules, home: home, processRunner: idle, xcodeActivity: { .unknown }))
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workspace.path)
        XCTAssertThrowsError(try TemporaryWorkspace.validateArtifact(modules, home: home, processRunner: idle, xcodeActivity: { .idle }))
    }

    @MainActor
    func testSystemTemporaryAliasRecognizesCacheAndBlocksEitherOpenPath() throws {
        let name = "DevSweep-DD-\(UUID().uuidString)"
        let workspace = TemporaryWorkspace.systemRoot.appendingPathComponent(name)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: workspace) }
        let modules = workspace.appendingPathComponent("ModuleCache.noindex")
        try createAllocatedCache(at: modules)
        try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": "/example/App.xcodeproj"], format: .xml, options: 0
        ).write(to: workspace.appendingPathComponent("info.plist"))
        let link = workspace.appendingPathComponent("Index.noindex")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: modules)
        XCTAssertEqual(TemporaryWorkspace.standaloneXcodeArtifacts(at: workspace).map(\.path.standardizedFileURL.path), [modules.standardizedFileURL.path])
        let item = CacheItem(category: "测试产物", name: "Modules", path: modules.standardizedFileURL,
                             size: 1_100_000, risk: .review, kind: .temporaryCache)
        let context = DeletionContext(whitelistedPaths: [], projectRoots: [], allowedPaths: [modules])
        XCTAssertEqual(QuickCleanInspector.registrationKind(for: item), .temporaryCache)
        let suite = "DevSweepTemporaryCacheTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DevSweepStore(defaults: defaults)
        store.applyScanResult(ScanReport(
            scannedRoots: [], items: [item], checkedPaths: 1, matchedPaths: 1, skippedPaths: 0,
            permissionFailures: 0, incompleteMeasurements: 0, diagnostics: [], duration: 0
        ))
        XCTAssertTrue(store.selectedCleanupItems.isEmpty)
        store.setVisibleSelected(store.items, selected: true)
        XCTAssertEqual(store.selectedCleanupItems.map(\.id), [item.id])
        XCTAssertEqual(store.addToQuickClean(store.selectedCleanupItems).added, 1)
        let restarted = DevSweepStore(defaults: defaults)
        let restored = try XCTUnwrap(restarted.quickCleanEntries.first)
        XCTAssertEqual(restored.targetKind, .temporaryCache)
        XCTAssertEqual(restored.exactPath, true)
        let plan = QuickCleanPlan(entries: [restored], home: fileManager.homeDirectoryForCurrentUser, whitelist: [])
        let planned = try XCTUnwrap(plan.items.first)
        XCTAssertEqual(plan.items.count, 1)
        XCTAssertEqual(planned.kind, .temporaryCache)
        XCTAssertNoThrow(try DeletionValidator.validate(item: item, context: context))
        XCTAssertNoThrow(try TemporaryWorkspace.validateArtifact(
            item.path, processRunner: TemporaryTestProcess(path: "/System"), xcodeActivity: { .idle }
        ))
        let trash = TemporaryTestTrash()
        func clean(_ runner: TemporaryTestProcess, activity: XcodeActivity = .idle,
                   protected: [URL] = []) -> CleanupReport {
            CacheCleaner.clean(
                [planned], context: DeletionContext(whitelistedPaths: protected, projectRoots: [], allowedPaths: [modules]),
                trashExecutor: trash, temporaryWorkspaceProcessRunner: runner,
                temporaryXcodeActivity: { activity }
            )
        }
        let idle = TemporaryTestProcess(path: "/System")
        for prefix in ["/tmp", "/private/tmp"] {
            let busy = TemporaryTestProcess(path: "\(prefix)/\(name)/Build/log")
            XCTAssertThrowsError(try TemporaryWorkspace.validateArtifact(
                item.path, processRunner: busy, xcodeActivity: { .idle }
            )) { XCTAssertEqual($0 as? TemporaryWorkspaceCleanupError, .inUse) }
            XCTAssertEqual(clean(busy).failures.count, 1)
        }
        XCTAssertEqual(clean(idle, activity: .unknown).failures.count, 1)
        XCTAssertEqual(clean(idle, activity: .xcodeRunning("Xcode")).failures.count, 1)
        XCTAssertEqual(clean(idle, activity: .buildOrTestRunning("xcodebuild")).failures.count, 1)
        XCTAssertEqual(clean(idle, protected: [modules.appendingPathComponent("cache.bin")]).failures.count, 1)
        XCTAssertTrue(trash.paths.isEmpty)
        XCTAssertEqual(clean(idle).removed.count, 1)
        XCTAssertEqual(trash.paths.map(\.path), [item.path.path])

        let release = workspace.appendingPathComponent("Build/Products/Release")
        let result = workspace.appendingPathComponent("Report.xcresult")
        try createAllocatedCache(at: release)
        try createAllocatedCache(at: result.appendingPathComponent("Data"))
        try PropertyListSerialization.data(
            fromPropertyList: ["version": ["major": 3, "minor": 60]], format: .xml, options: 0
        ).write(to: result.appendingPathComponent("Info.plist"))
        for target in [release, result] {
            let forged = QuickCleanEntry(path: target.path, displayName: "Forged", category: item.category,
                                         dateAdded: Date(), targetKind: .temporaryCache, exactPath: true)
            let forgedItem = CacheItem(category: item.category, name: "Forged", path: target,
                                       size: 1_100_000, risk: .review, kind: .temporaryCache)
            XCTAssertNil(QuickCleanInspector.registrationKind(for: forgedItem))
            XCTAssertTrue(QuickCleanPlan(entries: [forged], home: fileManager.homeDirectoryForCurrentUser,
                                         whitelist: []).items.isEmpty)
        }

        let marker = workspace.appendingPathComponent("info.plist")
        try fileManager.removeItem(at: marker)
        XCTAssertNil(QuickCleanInspector.registrationKind(for: item))
        XCTAssertTrue(QuickCleanPlan(entries: [restored], home: fileManager.homeDirectoryForCurrentUser, whitelist: []).items.isEmpty)
        XCTAssertEqual(clean(idle).failures.count, 1)
        XCTAssertEqual(trash.paths.count, 1)
    }

    func testAcceptanceWorkspaceIsOnlyReportedReadOnly() throws {
        let root = try temporaryDirectory().resolvingSymlinksInPath()
        defer { try? fileManager.removeItem(at: root) }
        let workspace = root.appendingPathComponent("example-accept.a1B2c3")
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        try createAllocatedCache(at: workspace.appendingPathComponent("release2/dmg-stage"))
        XCTAssertFalse(TemporaryWorkspace.isAcceptanceWorkspace(workspace))
        try createAllocatedCache(at: workspace.appendingPathComponent("upstream/.git"))
        var collector = ScanCollector()
        let items = CacheScanner.temporaryWorkspaceItems(at: root, collector: &collector, progress: { _ in })
        XCTAssertEqual(items.map(\.path.path), [workspace.path])
        XCTAssertEqual(items.first?.kind, .temporaryWorkspace)
        XCTAssertEqual(items.first?.risk, .manual)
        XCTAssertThrowsError(try TemporaryWorkspace.validateArtifact(workspace, within: root))
    }

    func testStandaloneXcodeArtifactsProtectReleaseArchivesAndActiveTests() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let derived = root.appendingPathComponent("custom-dd")
        let modules = derived.appendingPathComponent("ModuleCache.noindex")
        let release = derived.appendingPathComponent("Build/Products/Release-iphoneos")
        let archive = derived.appendingPathComponent("Build/Archives/Keep.xcarchive")
        let result = root.appendingPathComponent("UI Tests.xcresult")
        let interrupted = root.appendingPathComponent("Interrupted.xcresult")
        let lookalike = root.appendingPathComponent("Important.xcresult/Data")
        let blobID = "0~" + String(repeating: "A", count: 86) + "=="
        for path in [modules, release, archive, result.appendingPathComponent("Data"), lookalike] {
            try createAllocatedCache(at: path)
        }
        try createAllocatedFile(at: interrupted.appendingPathComponent("Data/data.\(blobID)"))
        try createAllocatedFile(at: interrupted.appendingPathComponent("Data/refs.\(blobID)"))
        try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": "/example/Example.xcodeproj"], format: .xml, options: 0
        ).write(to: derived.appendingPathComponent("info.plist"))
        try PropertyListSerialization.data(
            fromPropertyList: ["version": ["major": 3, "minor": 60]], format: .xml, options: 0
        ).write(to: result.appendingPathComponent("Info.plist"))

        var collector = ScanCollector()
        let items = CacheScanner.temporaryWorkspaceItems(at: root, collector: &collector, progress: { _ in })
        XCTAssertEqual(Set(items.map { $0.path.path }), Set([modules.path, release.path, result.path, interrupted.path]))
        let cache = try XCTUnwrap(items.first { $0.path.path == modules.path })
        XCTAssertEqual(cache.kind, .temporaryCache)
        XCTAssertEqual(cache.risk, .review)
        XCTAssertFalse(cache.isSelected)
        XCTAssertTrue(CleanupSelection.isBatchSelectable(cache))
        XCTAssertTrue(items.filter { $0.path.path != modules.path }.allSatisfy {
            $0.kind == .temporaryArtifact && $0.risk == .review && !CleanupSelection.isBatchSelectable($0)
                && QuickCleanInspector.registrationKind(for: $0) == nil
        })
        XCTAssertTrue(items.first { $0.path.path == release.path }?.note.contains("Release") == true)
        XCTAssertTrue(items.first { $0.path.path == interrupted.path }?.name.hasPrefix("未完成") == true)

        let noOpenFiles = TemporaryTestProcess(path: "/System")
        for activity in [XcodeActivity.unknown, .buildOrTestRunning("xcodebuild"), .xcodeRunning("Xcode")] {
            XCTAssertThrowsError(try TemporaryWorkspace.validateArtifact(
                result, within: root, processRunner: noOpenFiles, xcodeActivity: { activity }
            ))
        }
        XCTAssertNoThrow(try TemporaryWorkspace.validateArtifact(
            result, within: root, processRunner: noOpenFiles, xcodeActivity: { .idle }
        ))
        XCTAssertNoThrow(try TemporaryWorkspace.validateArtifact(
            interrupted, within: root, processRunner: noOpenFiles, xcodeActivity: { .idle }
        ))
        try Data().write(to: interrupted.appendingPathComponent("Data/keep.txt"))
        XCTAssertThrowsError(try TemporaryWorkspace.validateArtifact(
            interrupted, within: root, processRunner: noOpenFiles, xcodeActivity: { .idle }
        ))
        try fileManager.removeItem(at: result.appendingPathComponent("Info.plist"))
        XCTAssertThrowsError(try TemporaryWorkspace.validateArtifact(
            result, within: root, processRunner: noOpenFiles, xcodeActivity: { .idle }
        ))
    }

    func testProjectTreeProtectsTrackedOutputsAndRechecksAfterScan() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let repo = root.appendingPathComponent("Repo")
        let tracked = repo.appendingPathComponent("site/dist")
        let dependencies = repo.appendingPathComponent("site/node_modules")
        let cache = repo.appendingPathComponent("server/.pytest_cache")
        for path in [tracked, dependencies, cache] { try createAllocatedCache(at: path) }

        func git(_ arguments: [String]) throws {
            let result = try XCTUnwrap(ProcessRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", repo.path] + arguments
            ))
            XCTAssertEqual(result.status, 0, String(decoding: result.stderr, as: UTF8.self))
        }
        try git(["init", "--quiet"])
        try git(["add", "--force", "--", "site/dist/cache.bin"])

        let report = CacheScanner.scan(
            projectRoots: [root], deepScan: true, home: root, includeSystemCaches: false,
            simulatorRuntimeLister: EmptySimulatorRuntimeListing(), progress: { _ in }, environment: [:]
        )
        let projects = SidebarDestination.projectArtifacts.items(from: report.items)
        XCTAssertEqual(Set(projects.compactMap { $0.projectRoot?.path }), [repo.path])
        let protected = try XCTUnwrap(projects.first { $0.path.path == tracked.path })
        let before = try XCTUnwrap(projects.first { $0.path.path == dependencies.path })
        XCTAssertEqual(protected.risk, .manual)
        XCTAssertFalse(SelectionMemory.restore([protected], from: [tracked.path: true])[0].isSelected)

        let selected = SelectionMemory.restore(projects, from: [tracked.path: true, cache.path: true])
        let group = try XCTUnwrap(ProjectArtifactGroup.make(from: selected).first)
        XCTAssertEqual(group.selectableIDs.count, 2)
        XCTAssertEqual(group.selectedCount, 1)
        XCTAssertEqual(group.children.first { $0.path.lastPathComponent == "site" }?.selectableIDs, [before.id])
        XCTAssertFalse(group.selectableIDs.contains(protected.id))

        let context = DeletionContext(whitelistedPaths: [], projectRoots: [repo], home: root)
        XCTAssertNoThrow(try DeletionValidator.validate(item: before, context: context))
        try git(["add", "--force", "--", "site/node_modules/cache.bin"])
        XCTAssertThrowsError(try DeletionValidator.validate(item: before, context: context)) { error in
            XCTAssertEqual(error as? DeletionValidationError, .gitTracked)
        }
    }

    func testTemporaryArtifactCleanupRechecksActivityWhiteListAndIdentity() throws {
        let root = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: root) }
        let workspace = root.appendingPathComponent("build-test.a1B2c3")
        try fileManager.createDirectory(
            at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        let scratch = workspace.appendingPathComponent("build")
        try createAllocatedCache(at: scratch)
        let tag = scratch.appendingPathComponent("CACHEDIR.TAG")
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8).write(to: tag)
        try Data("{}".utf8).write(to: scratch.appendingPathComponent("workspace-state.json"))
        try Data().write(to: workspace.appendingPathComponent("swift-test.log"))
        var collector = ScanCollector()
        let items = CacheScanner.temporaryWorkspaceItems(at: root, collector: &collector, progress: { _ in })
        let artifact = try XCTUnwrap(items.first { $0.kind == .temporaryArtifact })
        let trash = TemporaryTestTrash()

        func clean(_ runner: TemporaryTestProcess, protected: [URL] = []) -> CleanupReport {
            CacheCleaner.clean(
                [artifact],
                context: DeletionContext(whitelistedPaths: protected, projectRoots: [], allowedPaths: [scratch]),
                trashExecutor: trash, temporaryWorkspaceRoot: root, temporaryWorkspaceProcessRunner: runner
            )
        }
        XCTAssertEqual(clean(TemporaryTestProcess(path: workspace.appendingPathComponent("source").path)).failures.count, 1)
        XCTAssertEqual(clean(TemporaryTestProcess(path: nil)).failures.count, 1)
        let idle = TemporaryTestProcess(path: "/System")
        XCTAssertEqual(clean(idle, protected: [scratch.appendingPathComponent("cache.bin")]).failures.count, 1)
        XCTAssertTrue(trash.paths.isEmpty)
        XCTAssertEqual(clean(idle).removed.count, 1)
        XCTAssertEqual(trash.paths.map(\.path), [scratch.path])

        try fileManager.removeItem(at: tag)
        XCTAssertEqual(clean(idle).failures.count, 1, "扫描后失去缓存标记时不得删除")
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8).write(to: tag)
        let displaced = workspace.appendingPathComponent("displaced")
        try fileManager.moveItem(at: scratch, to: displaced)
        try fileManager.copyItem(at: displaced, to: scratch)
        XCTAssertEqual(clean(idle).failures.count, 1, "路径被替换后不得删除新目录")
        XCTAssertEqual(trash.paths.count, 1)
    }

    /// 参考 PureMac / dusty 补齐的规则：浏览器缓存、通信类 App 缓存、Unity / Go 模块缓存、
    /// 邮件附件。每一条都必须被扫描器真正发现，并且风险等级按预期（缓存 .safe、
    /// 离线内容/附件 .review），否则这些目录会继续被静默漏扫。
    func testReferenceGapRulesAreScannedWithExpectedRisk() throws {
        let home = try temporaryDirectory()
        defer { try? fileManager.removeItem(at: home) }

        let expected: [(path: String, category: String, risk: RiskLevel)] = [
            ("Library/Caches/com.apple.Safari", "浏览器缓存", .safe),
            ("Library/Caches/BraveSoftware/Brave-Browser", "浏览器缓存", .safe),
            ("Library/Caches/Arc", "浏览器缓存", .safe),
            ("Library/Application Support/Slack/Cache", "应用缓存", .safe),
            ("Library/Application Support/discord/Cache", "应用缓存", .safe),
            ("Library/Application Support/Signal/Cache", "应用缓存", .safe),
            ("Library/Application Support/Telegram Desktop/tdata/user_data/cache", "应用缓存", .safe),
            ("Library/Containers/com.microsoft.teams2/Data/Library/Caches", "应用缓存", .safe),
            ("Library/Application Support/zoom.us/AutoUpdater", "应用缓存", .safe),
            ("Library/Application Support/Spotify/PersistentCache", "应用缓存", .review),
            ("Library/Application Support/obsidian/Cache", "应用缓存", .safe),
            ("Library/Unity/cache", "测试产物", .safe),
            ("Library/Mail Downloads", "应用缓存", .review),
            ("Library/Containers/com.apple.mail/Data/Library/Mail Downloads", "应用缓存", .review)
        ]
        for entry in expected {
            try createAllocatedCache(at: home.appendingPathComponent(entry.path))
        }

        let report = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            simulatorRuntimeLister: EmptySimulatorRuntimeListing(),
            progress: { _ in },
            environment: [:]
        )
        let byPath = Dictionary(uniqueKeysWithValues: report.items.map {
            ($0.path.standardizedFileURL.path, $0)
        })

        for entry in expected {
            let url = home.appendingPathComponent(entry.path).standardizedFileURL
            guard let item = byPath[url.path] else {
                XCTFail("未扫描到 \(entry.path)")
                continue
            }
            XCTAssertEqual(item.risk, entry.risk, "\(entry.path) 风险等级")
            XCTAssertEqual(item.category, entry.category, "\(entry.path) 分类")
        }

        // Go 的模块下载缓存在既有规则里由 `go/pkg/mod`（.review）整体覆盖，
        // 不应再单独列一条子路径（否则会被 nonOverlappingItems 折叠成重复项）。
        try createAllocatedCache(at: home.appendingPathComponent("go/pkg/mod/cache/download"))
        let goReport = CacheScanner.scan(
            projectRoots: [],
            deepScan: false,
            home: home,
            includeSystemCaches: false,
            simulatorRuntimeLister: EmptySimulatorRuntimeListing(),
            progress: { _ in },
            environment: [:]
        )
        let goItem = goReport.items.first {
            $0.path.standardizedFileURL.path == home.appendingPathComponent("go/pkg/mod").standardizedFileURL.path
        }
        XCTAssertEqual(goItem?.risk, .review, "Go 模块缓存由 go/pkg/mod 覆盖且必须是需确认")
        XCTAssertFalse(goReport.items.contains {
            $0.path.standardizedFileURL.path
                == home.appendingPathComponent("go/pkg/mod/cache/download").standardizedFileURL.path
        }, "子路径不应重复出现")

        // 邮件附件与 Spotify 离线缓存都属于「需确认」，绝不能默认勾选。
        for path in ["Library/Mail Downloads",
                     "Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
                     "Library/Application Support/Spotify/PersistentCache"] {
            let url = home.appendingPathComponent(path).standardizedFileURL
            XCTAssertEqual(byPath[url.path]?.isSelected, false, "\(path) 不应默认勾选")
        }
    }

    private func scannedItems(in home: URL) -> [String: CacheItem] {
        let report = CacheScanner.scan(
            projectRoots: [], deepScan: false, home: home, includeSystemCaches: false,
            simulatorRuntimeLister: EmptySimulatorRuntimeListing(),
            progress: { _ in }, environment: [:]
        )
        return Dictionary(uniqueKeysWithValues: report.items.map {
            ($0.path.standardizedFileURL.path, $0)
        })
    }

    private func createAllocatedCache(at directory: URL) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 0xA5, count: 1_100_000).write(to: directory.appendingPathComponent("cache.bin"))
    }

    private func createAllocatedFile(at file: URL) throws {
        try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xA5, count: 1_100_000).write(to: file)
    }
}

/// 扫描测试用：不读取本机真实 Runtime 清单。
struct EmptySimulatorRuntimeListing: SimulatorRuntimeListing {
    func runtimes() throws -> [SimulatorRuntimeInfo] { [] }
}

private struct TemporaryTestProcess: ProcessRunning {
    let path: String?

    func run(executable: URL, arguments: [String], environment: [String: String]?, timeout: TimeInterval) -> ProcessResult? {
        path.map { ProcessResult(status: 0, stdout: Data("p123\0\nf cwd\0n\($0)\0\n".utf8),
                                 stderr: Data(), timedOut: false) }
    }
}

private final class TemporaryTestTrash: TrashExecuting {
    var paths: [URL] = []
    func trash(_ url: URL) throws { paths.append(url) }
}
