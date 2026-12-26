import AppKit
import Darwin
import Foundation

/// Chrome's process-wide, per-installation user preference. Never write a managed
/// policy, a profile Preferences file, or a copy of Local State to UserDefaults.
enum ChromeModelSettings: Equatable {
    case enabled, disabled, defaultEnabled, managed, unavailable, unsupported

    static let bundleID = "com.google.Chrome"
    static let settingsAddress = "chrome://settings/ai"
    private static let group = "optimization_guide"
    private static let key = "on_device_foundational_model_user_settings"

    static var isManaged: Bool {
        let domain = bundleID as CFString
        return ["GenAILocalFoundationalModelSettings", "GenAiDefaultSettings"].contains {
            CFPreferencesAppValueIsForced($0 as CFString, domain)
                || CFPreferencesCopyAppValue($0 as CFString, domain) != nil
        }
    }

    static var isSupported: Bool {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let bundle = Bundle(url: app), bundle.bundleIdentifier == bundleID,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let major = version.split(separator: ".").first.flatMap({ Int($0) }) else { return false }
        return major >= 150
    }

    static func file(home: URL) -> URL {
        ChromeModelInventory.root(home: home).deletingLastPathComponent().appendingPathComponent("Local State")
    }

    var canChange: Bool { self == .enabled || self == .defaultEnabled || self == .disabled }

    static func read(home: URL, managed: Bool, supported: Bool) -> Self {
        guard !managed else { return .managed }
        guard supported else { return .unsupported }
        return Document(file(home: home))?.setting ?? .unavailable
    }

    private struct Document {
        let identity: FileIdentity
        let original: Data
        let object: [String: Any]
        let setting: ChromeModelSettings

        init?(_ url: URL) {
            var info = stat()
            guard DependencyFile.hasUnredirectedPath(url),
                  lstat(url.path, &info) == 0, info.st_uid == getuid(), info.st_nlink == 1,
                  (info.st_mode & S_IFMT) == S_IFREG,
                  let identity = FileIdentity.capture(url),
                  let data = DependencyFile.readSmallFile(url, limit: 8 * 1024 * 1024),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let guide = object[group] as? [String: Any] else { return nil }
            self.identity = identity
            self.original = data
            self.object = object
            if let value = guide[key] {
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
                setting = number.boolValue ? .enabled : .disabled
            } else {
                setting = .defaultEnabled
            }
        }

        /// Preserve all unrelated bytes, including precise integers, escape sequences
        /// and extensions that Foundation could change if it serialized the whole file.
        func changing(to enabled: Bool) throws -> Data {
            guard var text = String(data: original, encoding: .utf8),
                  var guide = object[group] as? [String: Any] else { throw ChromeModelError.changed }
            let value = enabled ? "true" : "false"
            let inserting = setting == .defaultEnabled
            let pattern = inserting
                ? #""\#(group)"\s*:\s*\{"#
                : #""\#(key)"\s*:\s*(true|false)"#
            let regex = try NSRegularExpression(pattern: pattern)
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            guard matches.count == 1,
                  let range = Range(matches[0].range(at: inserting ? 0 : 1), in: text) else {
                throw ChromeModelError.changed
            }
            if inserting {
                let field = "\"\(key)\":\(value)" + (guide.isEmpty ? "" : ",")
                text.insert(contentsOf: field, at: range.upperBound)
            } else {
                text.replaceSubrange(range, with: value)
            }
            var expected = object
            guide[key] = enabled
            expected[group] = guide
            let result = Data(text.utf8)
            guard let parsed = try JSONSerialization.jsonObject(with: result) as? NSDictionary,
                  parsed.isEqual(to: expected) else { throw ChromeModelError.changed }
            return result
        }
    }

    static func setEnabled(_ enabled: Bool, expected: Self, home: URL, whitelist: [URL],
                           managed: () -> Bool, supported: Bool, checkIdle: () throws -> Void) throws {
        let url = file(home: home)
        guard expected.canChange, supported, !managed() else { throw ChromeModelError.restricted }
        guard !PathWhitelist.overlaps(url, protectedPaths: whitelist),
              enabled || !ChromeModelInventory.hasProtectedModel(home: home, whitelist: whitelist)
        else { throw DeletionValidationError.whitelisted }
        try checkIdle()
        guard let doc = Document(url), doc.setting == expected else { throw ChromeModelError.changed }
        guard enabled == (expected == .disabled) else { return }
        let replacement = try doc.changing(to: enabled)
        let staged = url.deletingLastPathComponent().appendingPathComponent(".devsweep-\(UUID().uuidString)")
        let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ChromeModelError.writeFailed }
        var retainOriginal = false
        defer { if !retainOriginal { try? FileManager.default.removeItem(at: staged) } }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: replacement)
        try handle.synchronize()
        try handle.close()
        try checkIdle()
        guard !managed(), let current = Document(url), current.identity == doc.identity,
              current.original == doc.original, let ready = Document(staged), ready.original == replacement,
              ready.setting == (enabled ? .enabled : .disabled) else { throw ChromeModelError.changed }
        // Atomic swap keeps the original available until the write is verified.
        guard renamex_np(staged.path, url.path, UInt32(RENAME_SWAP)) == 0 else { throw ChromeModelError.writeFailed }
        guard let saved = Document(url), saved.identity == ready.identity, saved.original == replacement,
              let prior = Document(staged), prior.identity == doc.identity, prior.original == doc.original else {
            guard FileIdentity.capture(url) == ready.identity,
                  renamex_np(staged.path, url.path, UInt32(RENAME_SWAP)) == 0 else {
                retainOriginal = true
                throw ChromeModelError.recovery(staged)
            }
            throw ChromeModelError.writeFailed
        }
    }
}
