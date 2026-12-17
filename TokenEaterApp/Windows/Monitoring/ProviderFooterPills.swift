import SwiftUI

/// A provider's plan and the facts it reports beside its windows (Codex's
/// reset credits and balance), as one row of pills.
///
/// The dashboard's `footer` block draws this for every provider but Claude,
/// the way `footerPills` draws Claude's. The facts come worded from the
/// provider's payload (`FooterFact`), so this view never needs to know what
/// they mean; a fact that needs the user is orange, the others quiet.
struct ProviderFooterPills: View {
    @ObservedObject var store: ProviderUsageStore

    var body: some View {
        DashboardPillRow(pills: pills)
    }

    /// The pills the provider has to show, in order; empty when it has none.
    private var pills: [DashboardPill] {
        var pills: [DashboardPill] = []
        if let plan = store.dashboardPlanLabel {
            pills.append(DashboardPill(
                id: "tier", icon: "sparkles", label: String(localized: "dashboard.tier"),
                value: plan, tint: DS.Palette.planBadge
            ))
        }
        for fact in store.payload?.footerFacts ?? [] {
            pills.append(DashboardPill(
                id: fact.id,
                icon: fact.symbol,
                label: fact.label ?? "",
                value: fact.value,
                tint: fact.tone == .attention ? .orange : DS.Palette.textTertiary
            ))
        }
        return pills
    }
}
