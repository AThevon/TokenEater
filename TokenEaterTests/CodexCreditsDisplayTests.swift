import Testing
import Foundation

@Suite("CodexCredits display balance")
struct CodexCreditsDisplayTests {
    @Test func frenchWritesADecimalComma() {
        let credits = CodexCredits(hasCredits: true, balance: "12.50")
        #expect(credits.displayBalance(locale: Locale(identifier: "fr_FR")) == "12,50")
        #expect(credits.displayBalance(locale: Locale(identifier: "en_US")) == "12.50")
    }

    @Test func wholeBalanceHasNoDecimals() {
        let credits = CodexCredits(hasCredits: true, balance: "40")
        #expect(credits.displayBalance(locale: Locale(identifier: "en_US")) == "40")
    }

    @Test func nonNumericBalanceIsKeptAsIs() {
        #expect(CodexCredits(hasCredits: true, balance: "n/a").displayBalance() == "n/a")
        #expect(CodexCredits(hasCredits: true).displayBalance() == nil)
    }
}
