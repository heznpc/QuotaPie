#!/usr/bin/env python3
"""Read a small account summary from the local QuotaPie dashboard."""
import argparse
from datetime import datetime, timezone
import http.client
import json
import os
import sys


def read_dashboard(port, path, token=None):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=6)
    try:
        headers = {"x-quotapie-action-token": token} if token else {}
        connection.request("GET", "/api/" + path, headers=headers)
        response = connection.getresponse()
        if response.status != 200:
            raise ValueError("dashboard HTTP error")
        data = json.load(response)
        if not isinstance(data, dict):
            raise ValueError("invalid dashboard response")
        return data
    finally:
        connection.close()


def iso_time(milliseconds):
    if isinstance(milliseconds, (int, float)) and milliseconds > 0:
        return datetime.fromtimestamp(milliseconds / 1000, timezone.utc).isoformat(timespec="seconds")
    return None


def account_label(account):
    label = account.get("accountLabel") or "Unnamed account"
    local, separator, domain = label.partition("@")
    return local[:3] + "…@" + domain if separator else label


def account_summary(account, label):
    windows = account.get("windows", [])
    plans = {w.get("metadata", {}).get("planType") for w in windows if w.get("metadata")}
    plans.discard(None)
    collection = account.get("collection") or {}
    return {
        "provider": account["provider"],
        "label": label,
        "enabled": account.get("enabled"),
        "collectionHealth": collection.get("health"),
        "collectionError": collection.get("errorCategory"),
        "plan": plans.pop() if len(plans) == 1 else None,
        "quota": [{
            "window": w.get("label"),
            "remainingPercent": w.get("remainingPercent"),
            "resetCreditsAvailable": w.get("resetCreditsAvailable"),
            "freshness": w.get("freshness"),
            "observedAt": iso_time(w.get("observedAtMs")),
            "resetsAt": iso_time(w.get("resetsAtMs")),
        } for w in windows],
    }


def observed_route(routing, thread_id, labels):
    unobserved = {"state": "unobserved"}
    if not thread_id:
        return unobserved
    candidates = []
    for group in ("active", "recent", "history"):
        for row in routing.get(group, []):
            if (row.get("threadId") == thread_id and row.get("kind") == "response"
                    and row.get("phase") in ("response_headers", "completed")
                    and row.get("upstreamResponseObserved") is True
                    and row.get("attribution") in ("relay-source", "pool-selection")
                    and isinstance(row.get("status"), int) and 200 <= row["status"] < 300
                    and row.get("account") in labels and isinstance(row.get("observedAtMs"), int)):
                candidates.append((row, group))
    if not candidates:
        return unobserved
    # In a timestamp tie, different processing accounts leave attribution ambiguous.
    latest = max(row["observedAtMs"] for row, _ in candidates)
    newest = [(row, group) for row, group in candidates if row["observedAtMs"] == latest]
    if len({row["account"] for row, _ in newest}) != 1:
        return unobserved
    row, group = newest[0]
    active = group == "active" and row.get("active") is True and routing.get("freshness") == "fresh"
    return {"state": "active" if active else "last_observed", "account": labels[row["account"]],
            "model": row.get("model"), "observedAt": iso_time(latest)}


def saved_preference(preferences, thread_id, labels):
    if not thread_id:
        return {"state": "no_source_thread"}
    if preferences is None or preferences.get("routingError"):
        return {"state": "unavailable"}
    conversations = [r for r in preferences.get("conversations", []) if r.get("threadId") == thread_id]
    if len(conversations) != 1:
        return {"state": "unobserved"}
    row = conversations[0]
    if "preferredAccount" not in row:
        return {"state": "unavailable"}
    account = row["preferredAccount"]
    if account is None:
        return {"state": "unset"}
    if account not in labels:
        return {"state": "unavailable"}
    return {"state": "saved", "account": labels[account]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--thread", metavar="ID", help="exact, verified source conversation ID")
    source.add_argument("--no-thread", action="store_true", help="ignore caller environment for delegated lookups")
    parser.add_argument("--port", type=int, default=47831, help="local dashboard port (default 47831)")
    args = parser.parse_args()
    thread_id = None if args.no_thread else args.thread or os.environ.get("CODEX_THREAD_ID")
    try:
        status = read_dashboard(args.port, "status")
        accounts = status["accounts"]
        # Local profile IDs can repeat across providers. Disambiguate duplicate
        # public labels inside the report without printing private profile IDs.
        labels = {}
        counts = {}
        for account in accounts:
            provider = account["provider"]
            label = account_label(account)
            key = (provider, label)
            counts[key] = counts.get(key, 0) + 1
            labels[provider, account["account"]] = label if counts[key] == 1 else f"{label} ({counts[key]})"
        codex_labels = {key: label for (provider, key), label in labels.items() if provider == "codex"}
        preferences = None
        if thread_id and status.get("actionToken"):
            try:
                preferences = read_dashboard(args.port, "request-accounts", status["actionToken"])
            except (OSError, ValueError, http.client.HTTPException):
                pass
        result = {
            "accounts": [account_summary(a, labels[a["provider"], a["account"]]) for a in accounts],
            "queriedThreadSuffix": thread_id[-8:] if thread_id else None,
            "processing": observed_route(status.get("routing", {}), thread_id, codex_labels),
            "preference": saved_preference(preferences, thread_id, codex_labels),
        }
    except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError, http.client.HTTPException):
        print("QuotaPie account status unavailable on the local dashboard.", file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
