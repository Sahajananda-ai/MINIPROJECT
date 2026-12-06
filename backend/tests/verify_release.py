"""End-to-end verification of the SaveBite release.

Run against a live API (default http://127.0.0.1:8010):

    .venv\\Scripts\\python.exe backend/tests/verify_release.py

It exercises the real HTTP surface, not the ORM, and prints a JSON report that
the report and the presentation quote. Every number printed here is produced by
the running system.
"""

from __future__ import annotations

import json
import os
import sys
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from uuid import uuid4

BASE = os.environ.get("SAVEBITE_API", "http://127.0.0.1:8010")
RESULTS = {}


def call(method: str, path: str, body=None, token=None, timeout=20):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as res:
            return res.status, json.loads(res.read() or b"{}")
    except urllib.error.HTTPError as exc:
        try:
            payload = json.loads(exc.read() or b"{}")
        except Exception:
            payload = {}
        return exc.code, payload
    except Exception as exc:  # connection refused, timeout
        return 0, {"error": str(exc)}


def register(role: str, suffix: str):
    if role == "student":
        body = {
            "name": f"Test Student {suffix}",
            "email": f"student.{suffix}@savebite.dev",
            "password": "rescue123",
        }
        return call("POST", "/auth/register/student", body)
    body = {
        "name": f"Test Kitchen {suffix}",
        "email": f"vendor.{suffix}@savebite.dev",
        "password": "rescue123",
        "fssai_license": f"11519{suffix[:9]}",
        "shop_category": "Bakery",
        "latitude": 13.3379,
        "longitude": 77.5312,
    }
    return call("POST", "/auth/register/vendor", body)


def new_deal(vendor_token, *, qty=3, hours=3, start=420, floor=110, title="Evening Bakery Box"):
    closing = (datetime.now(timezone.utc) + timedelta(hours=hours)).isoformat()
    return call(
        "POST",
        "/deals/create",
        {
            "title": title,
            "description": "A surprise mix of today's bakes.",
            "dietary_tag": "Vegetarian",
            "original_value": 620,
            "start_price": start,
            "min_price": floor,
            "quantity": qty,
            "closing_time": closing,
        },
        token=vendor_token,
    )


def main():
    suffix = uuid4().hex[:10]

    status, cfg = call("GET", "/revenue/config")
    RESULTS["revenue_config"] = {"status": status, "tiers": cfg.get("tiers"), "example": cfg.get("worked_example")}

    _, vendor = register("vendor", suffix)
    _, student = register("student", suffix)
    vendor_token = vendor.get("access_token")
    student_token = student.get("access_token")
    assert vendor_token and student_token, (vendor, student)
    RESULTS["accounts"] = {"vendor_id": vendor.get("id"), "student_id": student.get("id")}

    # --- happy path: list -> reserve -> order -> verify -> revenue ---
    status, deal = new_deal(vendor_token)
    RESULTS["deal_created"] = {"status": status, "deal_id": deal.get("id"), "price": deal.get("current_price")}
    deal_id = deal["id"]

    status, reserve = call("POST", "/deals/reserve", {"deal_id": deal_id}, token=student_token)
    RESULTS["reserve"] = {"status": status, **{k: reserve.get(k) for k in ("success", "expires_in_seconds")}}

    status, order = call(
        "POST",
        "/deals/orders/create",
        {"deal_id": deal_id, "client_request_id": f"test-{suffix}"},
        token=student_token,
    )
    RESULTS["order_created"] = {
        "status": status,
        "order_id": order.get("order_id"),
        "paid_price": order.get("paid_price"),
        "revenue_quote": order.get("revenue_quote"),
    }
    order_id = order.get("order_id")
    pickup_code = order.get("pickup_code")

    status, verified = call(
        "POST", "/deals/orders/verify-pickup", {"pickup_code": pickup_code}, token=vendor_token
    )
    RESULTS["pickup_verified"] = {
        "status": status,
        "order_status": (verified.get("order") or {}).get("status"),
        "revenue": (verified.get("order") or {}).get("revenue"),
    }

    status, again = call(
        "POST", "/deals/orders/verify-pickup", {"pickup_code": pickup_code}, token=vendor_token
    )
    RESULTS["pickup_replay_blocked"] = {"status": status, "detail": again.get("detail")}

    status, vendor_revenue = call("GET", "/revenue/me", token=vendor_token)
    RESULTS["vendor_revenue"] = {
        "status": status,
        "boxes": (vendor_revenue.get("lifetime") or {}).get("boxes_saved"),
        "gmv": (vendor_revenue.get("lifetime") or {}).get("gmv"),
        "platform_share": (vendor_revenue.get("lifetime") or {}).get("platform_share"),
        "payout": vendor_revenue.get("pending_payout"),
        "tier": (vendor_revenue.get("commission") or {}).get("tier"),
    }

    status, platform = call("GET", "/revenue/platform")
    RESULTS["platform_revenue"] = {
        "status": status,
        "boxes": (platform.get("lifetime") or {}).get("boxes_saved"),
        "gmv": (platform.get("lifetime") or {}).get("gmv"),
        "platform_share": (platform.get("lifetime") or {}).get("platform_share"),
        "vendor_payout": (platform.get("lifetime") or {}).get("vendor_payout"),
        "take_rate": (platform.get("lifetime") or {}).get("take_rate"),
    }

    status, quote = call("GET", f"/revenue/orders/{order_id}/quote", token=student_token)
    RESULTS["order_quote"] = {"status": status, "breakdown": quote.get("breakdown")}

    # --- idempotency: same client request id must not create a second order ---
    status, dup = call(
        "POST",
        "/deals/orders/create",
        {"deal_id": deal_id, "client_request_id": f"test-{suffix}"},
        token=student_token,
    )
    RESULTS["idempotent_retry"] = {"status": status, "same_order": dup.get("order_id") == order_id}

    # --- agent: budget is reachable, so it should BUY_NOW ---
    _, agent_deal = new_deal(vendor_token, qty=2, title="Late Night Rolls")
    status, plan = call(
        "POST",
        "/agent/plan",
        {
            "goal": "something vegetarian under 500 near campus",
            "budget": 500,
            "max_walk_minutes": 20,
            "latitude": 13.3379,
            "longitude": 77.5312,
            "auto_reserve": True,
        },
        token=student_token,
    )
    RESULTS["agent_buy_now"] = {
        "status": status,
        "decision": plan.get("decision"),
        "summary": plan.get("summary"),
        "steps": len(plan.get("trace") or []),
        "tools": [s.get("tool") for s in (plan.get("trace") or [])],
        "hold": plan.get("hold"),
        "score": (plan.get("recommended") or {}).get("score"),
    }

    # --- agent: budget is unreachable before closing, so it should WATCH ---
    _, cheap_deal = new_deal(vendor_token, qty=1, hours=0.5, start=400, floor=380, title="Premium Cake Box")
    status, plan2 = call(
        "POST",
        "/agent/plan",
        {"goal": "cake under 50", "budget": 50, "max_walk_minutes": 30, "latitude": 13.3379, "longitude": 77.5312},
        token=student_token,
    )
    RESULTS["agent_watch"] = {
        "status": status,
        "decision": plan2.get("decision"),
        "summary": plan2.get("summary"),
    }

    # --- concurrency: 12 students race for the last box ---
    _, last_deal = new_deal(vendor_token, qty=1, title="Last Box Race")
    last_id = last_deal["id"]
    tokens = []
    for i in range(12):
        _, s = register("student", f"{suffix}r{i}")
        if s.get("access_token"):
            tokens.append(s["access_token"])

    results = []
    barrier = threading.Barrier(len(tokens))

    def racer(tok):
        barrier.wait()
        code, payload = call("POST", "/deals/reserve", {"deal_id": last_id}, token=tok)
        results.append((code, payload.get("success")))

    threads = [threading.Thread(target=racer, args=(t,)) for t in tokens]
    started = time.perf_counter()
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    elapsed = round((time.perf_counter() - started) * 1000, 1)

    successes = sum(1 for code, ok in results if code == 200 and ok)
    conflicts = sum(1 for code, ok in results if code == 409)
    RESULTS["last_box_race"] = {
        "contenders": len(tokens),
        "successes": successes,
        "sold_out_responses": conflicts,
        "other": len(results) - successes - conflicts,
        "elapsed_ms": elapsed,
        "oversold": successes != 1,
    }

    # --- capacity guard: once the race is won, a fresh student must be refused ---
    _, outsider = register("student", f"{suffix}x")
    status, reserve2 = call("POST", "/deals/reserve", {"deal_id": last_id}, token=outsider.get("access_token"))
    RESULTS["hold_capacity_guard"] = {"status": status, "detail": reserve2.get("detail")}

    out = os.path.join(os.path.dirname(__file__), "release_report.json")
    with open(out, "w", encoding="utf-8") as fh:
        json.dump(RESULTS, fh, indent=2, default=str)
    print(json.dumps(RESULTS, indent=2, default=str))
    print(f"\nSaved {out}")


if __name__ == "__main__":
    sys.exit(main())
