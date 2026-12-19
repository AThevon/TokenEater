import Foundation
import Security
import os.log

private let logger = Logger(subsystem: "com.tokeneater.app", category: "CopilotKeychainReader")

/// Reads gh's Keychain items without a prompt (see
/// `CopilotKeychainReaderProtocol`). gh stores its token through go-keyring,
/// which runs `/usr/bin/security add-generic-password`: the item's access
/// list then trusts that binary, and the same binary reads it back silently.
final class CopilotKeychainReader: CopilotKeychainReaderProtocol, @unchecked Sendable {

    /// Seconds before a hung `security` is abandoned. A headless app's child
    /// can block on Keychain authorization (#217): the read then fails, the
    /// next source is tried, and no thread waits forever.
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 3) {
        self.timeout = timeout
    }

    func items(service: String) -> [CopilotKeychainItem] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.map {
            CopilotKeychainItem(
                account: $0[kSecAttrAccount as String] as? String ?? "",
                modified: $0[kSecAttrModificationDate as String] as? Date
            )
        }
    }

    func read(service: String, account: String) -> CopilotKeychainRead {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["find-generic-password", "-s", service, "-a", account, "-w"]
        let stdout = Pipe()
        task.standardOutput = stdout
        task.standardError = Pipe()
        do {
            try task.run()
        } catch {
            logger.info("security launch failed: \(error.localizedDescription, privacy: .public)")
            return .failed
        }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            task.waitUntilExit()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            task.terminate()
            logger.info("security read of a gh item timed out")
            return .timedOut
        }
        switch task.terminationStatus {
        case 0: break
        case 44: return .notFound
        case 45: return .accessDenied
        default: return .failed
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        guard let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, let value = Self.decode(raw) else { return .failed }
        return .value(value)
    }

    /// go-keyring's encodings: `go-keyring-base64:` then base64 (what it
    /// writes today), `go-keyring-encoded:` then hex (older versions), or
    /// the plain value.
    static func decode(_ raw: String) -> String? {
        let base64Prefix = "go-keyring-base64:"
        let hexPrefix = "go-keyring-encoded:"
        if raw.hasPrefix(base64Prefix) {
            guard let data = Data(base64Encoded: String(raw.dropFirst(base64Prefix.count))) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        if raw.hasPrefix(hexPrefix) {
            let hex = Array(raw.dropFirst(hexPrefix.count).utf8)
            guard hex.count % 2 == 0 else { return nil }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(hex.count / 2)
            var index = 0
            while index < hex.count {
                guard let byte = UInt8(String(decoding: hex[index..<index + 2], as: UTF8.self), radix: 16) else { return nil }
                bytes.append(byte)
                index += 2
            }
            return String(bytes: bytes, encoding: .utf8)
        }
        return raw
    }
}
