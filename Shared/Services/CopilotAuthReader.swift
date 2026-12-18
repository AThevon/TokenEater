import Foundation

/// Finds a GitHub Copilot login, silently and read only, in this order:
///
/// 1. gh's Keychain item (`gh:<host>`): listed by attributes, then read
///    through `/usr/bin/security` (the active slot, an account-less item,
///    first);
/// 2. gh's expiring login (`gh:_refreshable:<host>`, gh 2.108+), the same way;
/// 3. `~/.config/gh/hosts.yml` (`gh auth login --insecure-storage`);
/// 4. `~/.config/github-copilot/apps.json`, then `hosts.json` (copilot.vim,
///    copilot.el, JetBrains and other editor plugins);
/// 5. `~/.copilot/config.json`, only when the Copilot CLI stored its token
///    there in plain text.
///
/// github.com comes first, then any GitHub Enterprise host gh's `hosts.yml`
/// names. A token known to be expired gives way to a later source holding a
/// live one, and is used only when none does, so the expired state is still
/// reported. A classic `ghp_` token, which the usage endpoint refuses, is
/// skipped. It never runs `gh`, never writes or refreshes anything, never
/// reads the Copilot CLI's own `copilot-cli` Keychain item or VS Code's
/// storage, and never keeps the account name: gh's Keychain account is
/// passed to `/usr/bin/security` and forgotten.
final class CopilotAuthReader: CopilotAuthReaderProtocol, @unchecked Sendable {

    // MARK: - Properties

    private let home: URL
    private let keychain: CopilotKeychainReaderProtocol
    /// Where a system-wide `copilot` binary may sit.
    private let binDirectories: [String]

    init(
        home: URL? = nil,
        keychain: CopilotKeychainReaderProtocol = CopilotKeychainReader(),
        binDirectories: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]
    ) {
        self.home = home ?? URL(fileURLWithPath: ClaudeConfigDirResolver.realHome())
        self.keychain = keychain
        self.binDirectories = binDirectories
    }

    // MARK: - Paths

    var ghDirectory: URL { home.appendingPathComponent(".config/gh") }
    var hostsFile: URL { ghDirectory.appendingPathComponent("hosts.yml") }
    var editorDirectory: URL { home.appendingPathComponent(".config/github-copilot") }
    var appsFile: URL { editorDirectory.appendingPathComponent("apps.json") }
    var editorHostsFile: URL { editorDirectory.appendingPathComponent("hosts.json") }
    var cliDirectory: URL { home.appendingPathComponent(".copilot") }
    var cliConfigFile: URL { cliDirectory.appendingPathComponent("config.json") }

    var watchedPaths: [URL] { [hostsFile, appsFile, editorHostsFile, cliConfigFile] }

    static func service(host: String) -> String { "gh:" + host }
    static func refreshableService(host: String) -> String { "gh:_refreshable:" + host }

    // MARK: - CopilotAuthReaderProtocol

    func authState() -> ProviderAuthState {
        let hosts = ghHosts()
        let yaml = hosts.values
        var sawClassicToken = false

        for host in hosts.order {
            if !keychain.items(service: Self.service(host: host)).isEmpty
                || !keychain.items(service: Self.refreshableService(host: host)).isEmpty {
                return .signedIn(accountID: nil, planType: nil, expiresAt: nil)
            }
            for candidate in yamlCandidates(host: host, yaml: yaml) {
                guard CopilotCredentials.isUsable(candidate.token) else {
                    sawClassicToken = true
                    continue
                }
                return .signedIn(accountID: nil, planType: nil, expiresAt: candidate.expiresAt)
            }
        }
        for candidate in fileCandidates(hosts: hosts.order) {
            guard CopilotCredentials.isUsable(candidate.token) else {
                sawClassicToken = true
                continue
            }
            return .signedIn(accountID: nil, planType: nil, expiresAt: nil)
        }
        if sawClassicToken { return .untrackableLogin(kind: Self.classicTokenLogin) }

        let fm = FileManager.default
        let installed = [ghDirectory, editorDirectory, cliDirectory].contains { fm.fileExists(atPath: $0.path) }
        return installed ? .noCredentials : .notInstalled
    }

    func readCredentials() -> CopilotCredentials? {
        let hosts = ghHosts()
        var expired: CopilotCredentials?

        func consider(_ candidate: CopilotCredentials?) -> CopilotCredentials? {
            guard let candidate, CopilotCredentials.isUsable(candidate.token) else { return nil }
            if candidate.isExpired() {
                if expired == nil { expired = candidate }
                return nil
            }
            return candidate
        }

        for host in hosts.order {
            for candidate in keychainCandidates(host: host, activeUser: hosts.values[[host, "user"]]) {
                if let found = consider(candidate()) { return found }
            }
            for candidate in yamlCandidates(host: host, yaml: hosts.values) {
                if let found = consider(candidate) { return found }
            }
        }
        for candidate in fileCandidates(hosts: hosts.order) {
            if let found = consider(candidate) { return found }
        }
        return expired
    }

    func fingerprint() -> String {
        var parts: [String] = []
        for host in ghHosts().order {
            for service in [Self.service(host: host), Self.refreshableService(host: host)] {
                for item in keychain.items(service: service) {
                    // The account name never leaves this function: a digest
                    // of the whole line is all that is kept.
                    parts.append("\(service)|\(item.account)|\(item.modified?.timeIntervalSince1970 ?? 0)")
                }
            }
        }
        for url in watchedPaths {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? -1
            parts.append("\(url.lastPathComponent)|\(date)|\(size)")
        }
        return UsageCredential.identity(ofToken: parts.joined(separator: "\n"))
    }

    func hasCopilotSign() -> Bool {
        let fm = FileManager.default
        return Self.signPaths(home: home, binDirectories: binDirectories).contains { fm.fileExists(atPath: $0) }
    }

    /// Where a Copilot-specific tool leaves a trace: the Copilot CLI's
    /// folder and its binary where installers put it, the `gh copilot`
    /// extension, the editor plugins' login files.
    static func signPaths(home: URL, binDirectories: [String]) -> [String] {
        let h = home.path
        return binDirectories.map { $0 + "/copilot" } + [
            h + "/.copilot",
            h + "/.config/github-copilot/apps.json",
            h + "/.config/github-copilot/hosts.json",
            h + "/.local/share/gh/extensions/gh-copilot",
            h + "/.local/bin/copilot",
            h + "/.npm-global/bin/copilot",
            h + "/.volta/bin/copilot",
        ]
    }

    /// The kind `untrackableLogin` carries for a classic personal access
    /// token, the only login found.
    static let classicTokenLogin = "classicToken"

    // MARK: - gh

    /// The hosts to look at, github.com first, and the values of `hosts.yml`.
    private func ghHosts() -> (order: [String], values: [[String]: String]) {
        let parsed = (try? String(contentsOf: hostsFile, encoding: .utf8)).map(Self.parseYAML)
            ?? (values: [:], topKeys: [])
        var order = [CopilotCredentials.defaultHost]
        for host in parsed.topKeys where host != CopilotCredentials.defaultHost && Self.isHostName(host) {
            order.append(host)
        }
        return (order, parsed.values)
    }

    /// gh's Keychain logins for one host, as closures so `security` runs
    /// only until one answers: the account-less active slot, the active
    /// user's item, the others, then the expiring login.
    private func keychainCandidates(host: String, activeUser: String?) -> [() -> CopilotCredentials?] {
        let service = Self.service(host: host)
        let plain = Self.ordered(keychain.items(service: service).map(\.account), active: activeUser, emptyFirst: true)
        let refreshableService = Self.refreshableService(host: host)
        let refreshable = Self.ordered(keychain.items(service: refreshableService).map(\.account), active: activeUser, emptyFirst: false)

        let plainReads: [() -> CopilotCredentials?] = plain.map { account in
            { [keychain] in
                guard case .value(let token) = keychain.read(service: service, account: account) else { return nil }
                return CopilotCredentials(token: token.trimmingCharacters(in: .whitespacesAndNewlines), host: host, source: .ghKeychain)
            }
        }
        let refreshableReads: [() -> CopilotCredentials?] = refreshable.map { account in
            { [keychain] in
                guard case .value(let record) = keychain.read(service: refreshableService, account: account) else { return nil }
                return Self.refreshableRecord(record, host: host)
            }
        }
        return plainReads + refreshableReads
    }

    /// Accounts in reading order: the empty active slot (when asked), the
    /// active user, then the rest as listed.
    static func ordered(_ accounts: [String], active: String?, emptyFirst: Bool) -> [String] {
        var result: [String] = []
        if emptyFirst, accounts.contains("") { result.append("") }
        if let active, accounts.contains(active), !result.contains(active) { result.append(active) }
        for account in accounts where !result.contains(account) && !(account.isEmpty && !emptyFirst) {
            result.append(account)
        }
        return result
    }

    /// gh's expiring login as the Keychain stores it: `{"access_token":
    /// ..., "expires_at": "<RFC 3339>"}`. The refresh token is never read.
    static func refreshableRecord(_ json: String, host: String) -> CopilotCredentials? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let token = object["access_token"] as? String, !token.isEmpty else { return nil }
        return CopilotCredentials(
            token: token,
            host: host,
            source: .ghRefreshableKeychain,
            expiresAt: CopilotUsageResponse.date(object["expires_at"] as? String)
        )
    }

    /// The logins `hosts.yml` holds in plain text for one host: the host's
    /// own token, the active user's, then any other user's, each user's
    /// expiring login after its plain one.
    private func yamlCandidates(host: String, yaml: [[String]: String]) -> [CopilotCredentials] {
        var result: [CopilotCredentials] = []
        if let token = yaml[[host, "oauth_token"]] {
            result.append(CopilotCredentials(token: token, host: host, source: .ghHostsFile))
        }
        let users = yaml.keys
            .filter { $0.count >= 4 && $0[0] == host && $0[1] == "users" }
            .map { $0[2] }
        let active = yaml[[host, "user"]]
        for user in Self.ordered(Array(Set(users)).sorted(), active: active, emptyFirst: false) {
            if let token = yaml[[host, "users", user, "oauth_token"]] {
                result.append(CopilotCredentials(token: token, host: host, source: .ghHostsFile))
            }
            let record = [host, "users", user, "refreshable_oauth_token"]
            if let token = yaml[record + ["access_token"]] {
                result.append(CopilotCredentials(
                    token: token,
                    host: host,
                    source: .ghHostsFile,
                    expiresAt: CopilotUsageResponse.date(yaml[record + ["expires_at"]])
                ))
            }
        }
        return result
    }

    // MARK: - Editor plugins and the Copilot CLI

    /// The editor plugins' files, then the Copilot CLI's, in host order.
    private func fileCandidates(hosts: [String]) -> [CopilotCredentials] {
        var result: [CopilotCredentials] = []
        if let apps = Self.jsonObject(at: appsFile) {
            // Keys are `<host>:<OAuth app id>`.
            result += Self.sorted(apps.compactMap { key, value -> CopilotCredentials? in
                guard let entry = value as? [String: Any], let token = entry["oauth_token"] as? String else { return nil }
                let host = key.split(separator: ":", maxSplits: 1).first.map(String.init) ?? key
                return CopilotCredentials(token: token, host: host, source: .editorApps)
            }, hosts: hosts)
        }
        if let legacy = Self.jsonObject(at: editorHostsFile) {
            result += Self.sorted(legacy.compactMap { key, value -> CopilotCredentials? in
                guard let entry = value as? [String: Any], let token = entry["oauth_token"] as? String else { return nil }
                return CopilotCredentials(token: token, host: key, source: .editorHosts)
            }, hosts: hosts)
        }
        if let config = Self.jsonObject(at: cliConfigFile, allowingLineComments: true),
           let tokens = config["copilotTokens"] as? [String: Any] {
            // Keys are `<host URL>:<login>`; the login is dropped here.
            result += Self.sorted(tokens.compactMap { key, value -> CopilotCredentials? in
                guard let token = value as? String else { return nil }
                return CopilotCredentials(token: token, host: Self.cliHost(of: key), source: .copilotCLI)
            }, hosts: hosts)
        }
        return result.filter { !$0.token.isEmpty }
    }

    /// The host part of a Copilot CLI token key, `https://github.com:login`.
    static func cliHost(of key: String) -> String {
        var hostPart = key
        if let colon = key.lastIndex(of: ":"), key[key.index(after: colon)...].first != "/" {
            hostPart = String(key[..<colon])
        }
        for scheme in ["https://", "http://"] where hostPart.hasPrefix(scheme) {
            hostPart = String(hostPart.dropFirst(scheme.count))
        }
        while hostPart.hasSuffix("/") { hostPart.removeLast() }
        return hostPart.isEmpty ? CopilotCredentials.defaultHost : hostPart
    }

    /// Known hosts first, github.com leading; others after, by name, so
    /// the pick never depends on a dictionary's order.
    private static func sorted(_ credentials: [CopilotCredentials], hosts: [String]) -> [CopilotCredentials] {
        credentials.sorted { lhs, rhs in
            let left = hosts.firstIndex(of: lhs.host) ?? Int.max
            let right = hosts.firstIndex(of: rhs.host) ?? Int.max
            if left != right { return left < right }
            return lhs.host < rhs.host
        }
    }

    static func jsonObject(at url: URL, allowingLineComments: Bool = false) -> [String: Any]? {
        guard var data = try? Data(contentsOf: url) else { return nil }
        if allowingLineComments, let text = String(data: data, encoding: .utf8) {
            // The Copilot CLI heads its config with `//` comment lines.
            let kept = text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            data = Data(kept.joined(separator: "\n").utf8)
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func isHostName(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 253 && value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
            && value.contains(".")
    }

    // MARK: - hosts.yml

    /// The subset of YAML gh writes in `hosts.yml`: nested maps of
    /// `key: value` lines, two- or four-space indents, optional quotes.
    /// Lists and anything fancier are skipped, never misread as a token.
    /// Values are keyed by their path; `topKeys` lists the hosts in order.
    static func parseYAML(_ text: String) -> (values: [[String]: String], topKeys: [String]) {
        var values: [[String]: String] = [:]
        var topKeys: [String] = []
        var stack: [(indent: Int, key: String)] = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let content = line.trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty, !content.hasPrefix("#"), !content.hasPrefix("-") else { continue }
            let indent = line.prefix { $0 == " " }.count

            let key: String
            let value: String
            if content.hasSuffix(":") {
                key = String(content.dropLast())
                value = ""
            } else if let range = content.range(of: ": ") {
                key = String(content[..<range.lowerBound])
                value = String(content[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                continue
            }
            let name = unquote(key.trimmingCharacters(in: .whitespaces))
            guard !name.isEmpty else { continue }

            while let last = stack.last, last.indent >= indent { stack.removeLast() }
            let path = stack.map(\.key) + [name]
            if value.isEmpty {
                stack.append((indent, name))
                if path.count == 1 { topKeys.append(name) }
            } else {
                values[path] = unquote(value)
            }
        }
        return (values, topKeys)
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else {
            return value
        }
        return String(value.dropFirst().dropLast())
    }
}
