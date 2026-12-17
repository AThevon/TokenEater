import Foundation

final class MockNotificationStateStore: NotificationStateStore {
    var levels: [String: Int] = [:]
    var pacings: [String: String] = [:]
    var resetsAts: [String: Date] = [:]
    var tokenAlertSentFlag = false
    var loginExpiredEpisode: Date?
    var utilizations: [String: Double] = [:]
    var tokenAlertFiredAts: [String: Date] = [:]

    func hasBaseline(forKey key: String) -> Bool {
        levels[key] != nil || pacings[key] != nil
    }
    func lastLevel(forKey key: String) -> Int { levels[key] ?? 0 }
    func setLastLevel(_ value: Int, forKey key: String) { levels[key] = value }
    func lastPacing(forKey key: String) -> String? { pacings[key] }
    func setLastPacing(_ value: String, forKey key: String) { pacings[key] = value }
    func lastResetsAt(forKey key: String) -> Date? { resetsAts[key] }
    func setLastResetsAt(_ date: Date, forKey key: String) { resetsAts[key] = date }
    func tokenAlertSent() -> Bool { tokenAlertSentFlag }
    func setTokenAlertSent(_ sent: Bool) { tokenAlertSentFlag = sent }
    func loginExpiredAlertedFor() -> Date? { loginExpiredEpisode }
    func setLoginExpiredAlertedFor(_ expiresAt: Date) { loginExpiredEpisode = expiresAt }
    func lastUtilization(forKey key: String) -> Double? { utilizations[key] }
    func setLastUtilization(_ value: Double, forKey key: String) { utilizations[key] = value }
    func tokenAlertFiredAt(forKey key: String) -> Date? { tokenAlertFiredAts[key] }
    func setTokenAlertFiredAt(_ date: Date, forKey key: String) { tokenAlertFiredAts[key] = date }
}
