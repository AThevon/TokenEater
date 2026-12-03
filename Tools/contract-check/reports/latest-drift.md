<!-- contract-drift severity=active -->
The live usage responses no longer match the committed baselines in `Tools/contract-check/baselines/`. TokenEater decodes them tolerantly, so this would otherwise go unnoticed until a card silently empties.

| Provider | Breaking | Active | Dormant |
|----------|----------|--------|---------|
| Claude | 0 | 2 | 0 |

### Claude (`GET https://api.anthropic.com/api/oauth/usage`)

**Active: new data, or data that came back**

- new field `limits[].percent_precise` (`number`) on `limits[]`, which TokenEater reads
- new field `seven_day.utilization_precise` (`number`) on `seven_day`, which TokenEater reads

### What to do

- Breaking: fix the decoder (`Shared/Models/UsageModels.swift` or `Shared/Models/CodexUsageModels.swift`) in a separate PR, then merge this one.
- Active: decide whether TokenEater should use it. Either way, merging this PR acknowledges it.
- Dormant entries ride along and need nothing.

Merging moves the committed baseline forward, so these changes stop being reported. Closing without merging only dismisses the PR: the same drift opens a new one at the next weekly run.

_Captured by `Tools/contract-check` at 2026-12-02T12:17:10Z (build 40986b2)._
