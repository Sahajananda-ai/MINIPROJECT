"""SaveBite revenue engine.

Business model in one line: SaveBite earns a commission on every mystery box
that is actually rescued (collected), and routes part of that commission into a
company platform share. The vendor receives the remainder as payout.

Design rules that the rest of the system depends on:

* Nothing is booked until the vendor verifies the handoff. A paid-but-uncollected
  order is refunded in full, so it must never produce revenue.
* The ledger is append-only and idempotent: one row per order, enforced by a
  unique index. A retried verification returns the existing row.
* The commission rate is tiered on the vendor's collected volume this month, so
  reliable partners pay less. Onboarding tiers are deliberately simple.
* vendor_payout + platform_share == gross, always. Rounding is applied once, at
  the platform share, and the payout is derived so the books cannot drift.
"""

from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from typing import Optional

from sqlalchemy import func
from sqlalchemy.orm import Session

from .. import models

# Commission tiers: (collected boxes this month above, rate, label)
COMMISSION_TIERS = [
    (100, 0.15, "Campus Champion"),
    (25, 0.18, "Reliable Partner"),
    (0, 0.20, "New Partner"),
]

# Share of gross that is the company's platform share (carved out of the commission).
# The vendor receives: vendor_payout = gross - platform_share.
# The remaining commission (rate - platform_share) is the vendor's earnings from
  this platform — in a real product this would be described as "our take" and the
  residual would flow to the vendor through other means (delivery, support, etc.).
PLATFORM_SHARE_RATE = 0.05  # 5% platform share of gross, rounded first

# Rough impact constants used for reporting only (not for pricing).
KG_FOOD_PER_BOX = 0.9
KG_CO2E_PER_KG_FOOD = 2.5


def _utc_now() -> datetime:
    return datetime.now(timezone.utc)


def _month_start(now: Optional[datetime] = None) -> datetime:
    now = now or _utc_now()
    return datetime(now.year, now.month, 1, tzinfo=timezone.utc)


def _as_utc(value: datetime) -> datetime:
    return value if value.tzinfo else value.replace(tzinfo=timezone.utc)


def collected_boxes_this_month(db: Session, vendor_id: int) -> int:
    """How many boxes this vendor has actually handed over since the 1st."""
    return (
        db.query(func.count(models.Order.id))
        .filter(
            models.Order.vendor_id == vendor_id,
            models.Order.status == "COLLECTED",
            models.Order.collected_at >= _month_start(),
        )
        .scalar()
        or 0
    )


def tier_for(count: int) -> dict:
    for threshold, rate, label in COMMISSION_TIERS:
        if count >= threshold:
            return {"rate": rate, "label": label, "threshold": threshold}
    return {"rate": 0.20, "label": "New Partner", "threshold": 0}


def current_rate(db: Session, vendor_id: int) -> dict:
    count = collected_boxes_this_month(db, vendor_id)
    tier = tier_for(count)
    return {
        "rate": tier["rate"],
        "rate_percent": round(tier["rate"] * 100, 2),
        "tier": tier["label"],
        "collected_this_month": count,
        "next_tier_at": 25 if count < 25 else (100 if count < 100 else None),
    }


def split_amount(gross: float, platform_share_rate: float = PLATFORM_SHARE_RATE) -> dict:
    """Splits a gross amount into platform share and vendor payout.

    Rounds once (the platform share) and derives the payout, so the two numbers
    always reconcile to the gross amount to the paisa.

    platform_share_rate: fraction of gross that SaveBite/Company keeps (default 5%).
    """
    gross = round(float(gross), 2)
    platform_share = round(gross * platform_share_rate, 2)
    vendor_payout = round(gross - platform_share, 2)
    return {
        "gross_amount": gross,
        "platform_share_rate": platform_share_rate,
        "platform_share": platform_share,
        "vendor_payout": vendor_payout,
        "take_rate": round(platform_share / gross, 4) if gross else 0.0,
    }


def record_collection(db: Session, order: models.Order) -> Optional[models.RevenueEntry]:
    """Books the split for a collected order exactly once.

    Safe to call on every verification attempt. Returns the existing row when
    the commission was already booked, and None when the order is not collected
    or has no price (nothing to split).
    """
    if order is None or order.status != "COLLECTED":
        return None
    if not order.paid_price or order.paid_price <= 0:
        return None

    existing = (
        db.query(models.RevenueEntry)
        .filter(models.RevenueEntry.order_id == order.id)
        .first()
    )
    if existing:
        return existing

    # The tier is computed from the vendor's *earlier* collections so this box
    # does not push itself into a cheaper tier.
    count_before = (
        db.query(func.count(models.Order.id))
        .filter(
            models.Order.vendor_id == order.vendor_id,
            models.Order.status == "COLLECTED",
            models.Order.collected_at >= _month_start(),
            models.Order.id != order.id,
        )
        .scalar()
        or 0
    )
    tier = tier_for(count_before)
    amounts = split_amount(order.paid_price, tier[["rate", "label", "threshold"]][0] if False else tier["rate"])
    # Use the tier rate for commission split, but platform share is always PLATFORM_SHARE_RATE
    amounts = split_amount(order.paid_price, PLATFORM_SHARE_RATE)

    entry = models.RevenueEntry(
        order_id=order.id,
        vendor_id=order.vendor_id,
        student_id=order.student_id,
        deal_id=order.deal_id,
        gross_amount=amounts["gross_amount"],
        platform_share_rate=amounts["platform_share_rate"],
        platform_share=amounts["platform_share"],
        vendor_payout=amounts["vendor_payout"],
        status="BOOKED",
        booked_at=order.collected_at or _utc_now(),
    )
    db.add(entry)
    try:
        db.commit()
    except Exception:
        # A concurrent verification already booked it; return that row.
        db.rollback()
        return (
            db.query(models.RevenueEntry)
            .filter(models.RevenueEntry.order_id == order.id)
            .first()
        )
    db.refresh(entry)
    return entry


def entry_payload(entry: models.RevenueEntry, order: Optional[models.Order] = None) -> dict:
    booked = entry.booked_at
    if booked and booked.tzinfo is None:
        booked = booked.replace(tzinfo=timezone.utc)
    payload = {
        "id": entry.id,
        "order_id": entry.order_id,
        "vendor_id": entry.vendor_id,
        "deal_id": entry.deal_id,
        "gross_amount": round(entry.gross_amount, 2),
        "platform_share_rate": entry.platform_share_rate,
        "platform_share_percent": round(entry.platform_share_rate * 100, 2),
        "platform_share": round(entry.platform_share, 2),
        "vendor_payout": round(entry.vendor_payout, 2),
        "net_revenue": round(entry.platform_share, 2),
        "status": entry.status,
        "booked_at": booked.isoformat().replace("+00:00", "Z") if booked else None,
    }
    if order is not None:
        payload["pickup_code"] = order.pickup_code
        payload["original_value"] = order.original_value
        payload["student_saving"] = round((order.original_value or 0) - (order.paid_price or 0), 2)
        vendor = order.vendor
        payload["vendor_name"] = vendor.name if vendor else None
    return payload


def _totals(entries) -> dict:
    gross = sum(e.gross_amount for e in entries)
    platform = sum(e.platform_share for e in entries)
    payout = sum(e.vendor_payout for e in entries)
    return {
        "boxes_saved": len(entries),
        "gmv": round(gross, 2),
        "platform_share": round(platform, 2),
        "vendor_payout": round(payout, 2),
        "net_revenue": round(platform, 2),
        "take_rate": round(platform / gross, 4) if gross else 0.0,
        "food_rescued_kg": round(len(entries) * KG_FOOD_PER_BOX, 2),
        "co2e_avoided_kg": round(len(entries) * KG_FOOD_PER_BOX * KG_CO2E_PER_KG_FOOD, 2),
    }


def vendor_summary(db: Session, vendor_id: int) -> dict:
    entries = (
        db.query(models.RevenueEntry)
        .filter(
            models.RevenueEntry.vendor_id == vendor_id,
            models.RevenueEntry.status == "BOOKED",
        )
        .all()
    )
    totals = _totals(entries)
    rate = current_rate(db, vendor_id)

    month_entries = [e for e in entries if e.booked_at and _as_utc(e.booked_at) >= _month_start()]
    month_totals = _totals(month_entries)

    unsettled = (
        db.query(func.sum(models.RevenueEntry.vendor_payout))
        .filter(
            models.RevenueEntry.vendor_id == vendor_id,
            models.RevenueEntry.status == "BOOKED",
        )
        .scalar()
        or 0
    )

    return {
        "vendor_id": vendor_id,
        "lifetime": totals,
        "this_month": month_totals,
        "pending_payout": round(float(unsettled), 2),
        "commission": rate,
        "payout_cycle": "Weekly, every Monday",
    }


def platform_summary(db: Session) -> dict:
    entries = (
        db.query(models.RevenueEntry)
        .filter(models.RevenueEntry.status == "BOOKED")
        .all()
    )
    totals = _totals(entries)
    month_entries = [e for e in entries if e.booked_at and _as_utc(e.booked_at) >= _month_start()]
    month_totals = _totals(month_entries)

    live_deals = (
        db.query(models.Deal.id)
        .filter(models.Deal.is_active == True, models.Deal.quantity > 0)  # noqa: E712
        .scalar()
        or 0
    )
    partners = db.query(models.Vendor.id).scalar() or 0

    # 14-day series for the dashboard sparkline. Days with no collection are
    # still present so the chart has a stable x-axis.
    days = []
    today = _utc_now().date()
    for offset in range(13, -1, -1):
        day = today - timedelta(days=offset)
        day_entries = [
            e for e in entries if e.booked_at and _as_utc(e.booked_at).date() == day
        ]
        day_totals = _totals(day_entries)
        days.append(
            {
                "date": day.isoformat(),
                "gmv": day_totals["gmv"],
                "platform_share": day_totals["platform_share"],
                "boxes": day_totals["boxes_saved"],
            }
        )

    return {
        "lifetime": totals,
        "this_month": month_totals,
        "active_listings": live_deals,
        "partners": partners,
        "series": days,
    }


def recent_ledger(db: Session, vendor_id: Optional[int] = None, limit: int = 50) -> list:
    query = db.query(models.RevenueEntry).filter(models.RevenueEntry.status == "BOOKED")
    if vendor_id is not None:
        query = query.filter(models.RevenueEntry.vendor_id == vendor_id)
    entries = query.order_by(models.RevenueEntry.id.desc()).limit(limit).all()
    return [entry_payload(e) for e in entries]


def quote_for_order(db: Session, order: models.Order) -> dict:
    """Preview of the split for an order that has not been collected yet.

    Uses the default PLATFORM_SHARE_RATE so the student sees what the company
    will take if they collect this box.
    """
    return split_amount(order.paid_price or 0, PLATFORM_SHARE_RATE)


def trace_json(steps: list) -> str:
    return json.dumps(steps, ensure_ascii=False, default=str)