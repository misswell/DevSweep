import Darwin
import Foundation

enum RunnerCargoCache {
    static let leaves = ["deps", "build", "incremental", ".fingerprint"]

    static func workRoot(home: URL) -> URL {
        home.appendingPathComponent("actions-runner/_work")
    }

    static func isCheckout(_ repo: URL) -> Bool {
        let target = repo.appendingPathComponent("target")
        return DependencyFile.hasUnredirectedPath(target)
            && DependencyFile.isDirectory(repo.appendingPathComponent(".git"))
            && DependencyFile.isRegular(repo.appendingPathComponent("Cargo.toml"))
            && DependencyFile.isRegular(target.appendingPathComponent(".rustc_info.json"))
    }

    static func isTriple(_ name: String) -> Bool {
        name.range(of: #"\A[A-Za-z0-9_]+(?:-[A-Za-z0-9_.]+){2,}\z"#, options: .regularExpression) != nil
    }

    static func isProfile(_ profile: URL) -> Bool {
        DependencyFile.hasUnredirectedPath(profile)
            && DependencyFile.isRegular(profile.appendingPathComponent(".cargo-lock"))
    }

    static func locksAvailable(in directory: URL) -> Bool {
        CacheScanner.cargoLockNames.allSatisfy { name in
            let lock = directory.appendingPathComponent(name)
            var info = stat()
            guard lstat(lock.path, &info) == 0 else { return errno == ENOENT }
            return DependencyFile.isRegular(lock) && CacheScanner.cargoLockIsHeld(lock) == false
        }
    }

    // Quick Clean can restore an item from its path alone. Recheck the actual
    // checkout and locks even when there is no scanner metadata left.
    static func validate(_ path: URL, home: URL) throws {
        let work = workRoot(home: home)
        guard PathWhitelist.contains(path, in: [work]) else { return }
        let parts = Array(path.pathComponents.dropFirst(work.pathComponents.count))
        guard parts.count == 5 || parts.count == 6, parts[0] == parts[1], parts[2] == "target",
              parts.count == 5 || isTriple(parts[3]),
              ["debug", "release"].contains(parts[parts.count - 2]),
              leaves.contains(path.lastPathComponent) else { return }

        let repo = work.appendingPathComponent(parts[0]).appendingPathComponent(parts[1])
        let profile = path.deletingLastPathComponent()
        guard DependencyFile.isRegular(work.deletingLastPathComponent().appendingPathComponent(".runner")),
              isCheckout(repo), isProfile(profile), DependencyFile.isDirectory(path),
              locksAvailable(in: profile), locksAvailable(in: profile.deletingLastPathComponent()),
              parts.count == 5 || locksAvailable(in: repo.appendingPathComponent("target"))
        else { throw DeletionValidationError.unsupportedTarget }
    }
}
