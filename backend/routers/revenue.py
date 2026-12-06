"""Revenue, commission and the platform share (business model)."""

from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.orm import Session

from .. import models
from ..database import get_db
from ..dependencies import get_current_user, require_student, require_vendor
from ..services import revenue_engine

router = APIRouter(prefix="/revenue", tags=["Revenue & Business Model"])


@router.get("/config")
def revenue_config():
    """The public price list: what SaveBite charges and where it goes."""
    return {
        "model": "Platform share on every box actually collected",
        "currency": "INR",
        "platform_share_rate": revenue_engine.PLATFORM_SHARE_RATE,
        "platform_share_percent": round(revenue_engine.PLATFORM_SHARE_RATE * 100, 2),
        "tiers": [
            {
                "label": label,
                "rate": rate,
                "rate_percent": round(rate * 100, 2),
                "from_collected_boxes": threshold,
            }
            for threshold, rate, label in revenue_engine.COMMISSION_TIERS
        ],
        "payout_cycle": "Weekly, every Monday",
        "charges_student": False,
        "notes": [
            "The student pays the listed price. No booking fee is added at checkout.",
            "A box that is paid for but never collected is refunded in full and earns nothing.",
            "SaveBite earns an 8% platform share of the gross price on every collected box.",
            "The vendor receives the remaining 92% as payout.",
        ],
        "worked_example": revenue_engine.split_amount(120),
    }


@router.get("/me")
def my_revenue(
    db: Session = Depends(get_db),
    user: dict = Depends(require_vendor),
):
    """Vendor earnings: gross, platform share, payout and the current tier."""
    return revenue_engine.vendor_summary(db, user["id"])


@router.get("/platform")
def platform_revenue(db: Session = Depends(get_db)):
    """Aggregate marketplace economics. No personal data is exposed."""
    return revenue_engine.platform_summary(db)


@router.get("/ledger")
def ledger(
    limit: int = Query(50, ge=1, le=200),
    db: Session = Depends(get_db),
    user: dict = Depends(get_current_user),
):
    """Booked entries. A vendor sees only its own; a student sees its own."""
    if user["role"] == "vendor":
        return {"entries": revenue_engine.recent_ledger(db, vendor_id=user["id"], limit=limit)}

    owned = [
        row[0]
        for row in db.query(models.Order.id)
        .filter(models.Order.student_id == user["id"])
        .order_by(models.Order.id.desc())
        .limit(200)
        .all()
    ]
    entries = revenue_engine.recent_ledger(db, vendor_id=None, limit=200)
    return {"entries": [e for e in entries if e["order_id"] in set(owned)][:limit]}


@router.get("/orders/{order_id}/quote")
def order_quote(
    order_id: int,
    db: Session = Depends(get_db),
    user: dict = Depends(require_student),
):
    """Transparent split for one of the student's own orders, before and after pickup."""
    order = (
        db.query(models.Order)
        .filter(models.Order.id == order_id, models.Order.student_id == user["id"])
        .first()
    )
    if not order:
        raise HTTPException(status_code=404, detail="Order not found")
    quote = revenue_engine.quote_for_order(db, order)
    return {
        "order_id": order.id,
        "status": order.status,
        "student_pays": round(order.paid_price or 0, 2),
        "student_saves": round((order.original_value or 0) - (order.paid_price or 0), 2),
        "breakdown": quote,
        "booked": order.status == "COLLECTED",
    }