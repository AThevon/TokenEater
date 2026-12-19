#!/usr/bin/env python3
"""Daily watchdog for the local contract checker.

The checker runs on the maintainer's machine, so nothing on GitHub would notice
if it stopped. Every run that reaches GitHub writes the
CONTRACT_CHECK_HEARTBEAT repository variable. This script reads it (passed in
as $HEARTBEAT by .github/workflows/contract-heartbeat.yml) and fails the run
while the last successful Claude check is older than MAX_AGE_DAYS, or while the
last run reported an error. A failed scheduled run is mailed to the maintainer
alone; nothing is written in public. The run's log is public too, so it only
says that something is wrong, never what the heartbeat holds.

Issues labelled `contract-check-down`, which earlier versions opened, are
closed on sight.

No dependencies beyond the standard library and an authenticated `gh`
($GH_TOKEN and $GH_REPO).
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from datetime import datetime, timedelta, timezone

MAX_AGE_DAYS = 9
LABEL = "contract-check-down"


def gh(*args: str) -> str:
    result = subprocess.run(["gh", *args], capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"gh {' '.join(args[:2])} failed: {result.stderr.strip()}")
    return result.stdout


def parse_date(value) -> datetime | None:
    if not isinstance(value, str):
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None


def diagnose(raw: str, now: datetime) -> tuple[str | None, dict | None]:
    """Returns (problem, heartbeat). problem is None when all is well."""
    try:
        heartbeat = json.loads(raw) if raw.strip() else None
    except ValueError:
        heartbeat = None
    if not isinstance(heartbeat, dict):
        return ("The `CONTRACT_CHECK_HEARTBEAT` variable is missing or unreadable: the local job has never "
                "reported, or it was uninstalled.", None)
    statuses = heartbeat.get("status") or {}
    failing = {name: value for name, value in statuses.items() if str(value).startswith("error")}
    if failing:
        listed = ", ".join(f"{name}: `{value}`" for name, value in sorted(failing.items()))
        return (f"The last check failed in a way that needs a look ({listed}). The endpoint or its "
                "response may have changed.", heartbeat)
    last_ok = parse_date((heartbeat.get("lastOk") or {}).get("claude"))
    status = statuses.get("claude", "unknown")
    if last_ok is None:
        return (f"The local job has never completed a Claude check (last status: `{status}`).", heartbeat)
    age = now - last_ok
    if age > timedelta(days=MAX_AGE_DAYS):
        return (f"The last successful Claude check was {age.days} days ago, on {last_ok:%Y-%m-%d} "
                f"(last status: `{status}`).", heartbeat)
    return None, heartbeat


def main() -> int:
    now = datetime.now(timezone.utc)
    problem, _ = diagnose(os.environ.get("HEARTBEAT", ""), now)

    for issue in json.loads(gh("issue", "list", "--label", LABEL, "--state", "open", "--json", "number")):
        gh("issue", "close", str(issue["number"]))

    if problem is None:
        print("Heartbeat is fresh.")
        return 0
    # The diagnosis names dates and login states: kept out of the public log.
    # The CONTRACT_CHECK_HEARTBEAT variable and the local log have the details.
    print("The local contract check is stale or failing. See the CONTRACT_CHECK_HEARTBEAT variable "
          "and the local log.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
