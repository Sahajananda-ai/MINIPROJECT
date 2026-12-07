"""Saved shops ("favourites") for a customer.

A heart on a listing or a shop page saves the **shop**, not the individual box,
which is how a surplus marketplace actually works: the boxes change every day,
the place you keep going back to does not. The list lives on the server so it
survives a reload, a new browser or a new phone.
"""

from datetime import datetime, timezone
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from geoalchemy2 import Geography
from sqlalchemy import cast, func
from sqlalchemy.orm import Session

from .. import models
from ..database import get_db
from ..dependencies import require_student
from ..services import decay_pricing

router = APIRouter(prefix="/favourites", tags=["Favourites"])


def _as_utc(value: Optional[datetime]) -> Optional[datetime]:
    if value is None:
        return None
    return value if value.tzinfo else value.replace(tzinfo=timezone.utc)


def _live_deals(vendor: models.Vendor, now: datetime) -> list[models.Deal]:
    live = []
    for deal in vendor.deals:
        closing = _as_utc(deal.closing_time)
        if deal.is_active and (deal.quantity or 0) > 0 and closing and closing > now:
            live.append(deal)
    return sorted(live, key=lambda d: _as_utc(d.closing_time))


def _distances(db: Session, vendor_ids: list[int], lat: Optional[float], lng: Optional[float]) -> dict:
    """Straight-line metres from the customer to each saved shop (empty without a location)."""
    if not vendor_ids or lat is None or lng is None:
        return {}
    origin = func.ST_SetSRID(func.ST_MakePoint(lng, lat), 4326)
    rows = (
        db.query(
            models.Vendor.id,
            func.ST_Distance(
                cast(models.Vendor.location, Geography),
                cast(origin, Geography),
            ),
        )
        .filter(models.Vendor.id.in_(vendor_ids))
        .all()
    )
    return {vendor_id: float(distance) for vendor_id, distance in rows if distance is not None}


@router.get("", response_model=dict)
def list_favourites(
    lat: Optional[float] = Query(None, ge=-90, le=90, description="Customer latitude"),
    lng: Optional[float] = Query(None, ge=-180, le=180, description="Customer longitude"),
    db: Session = Depends(get_db),
    user: dict = Depends(require_student),
):
    """Every shop this customer saved, newest first, with what is live today.

    `vendor_ids` is included so the feed can mark hearts without a second call.
    """
    saved = (
        db.query(models.Favourite)
        .filter(models.Favourite.student_id == user["id"])
        .order_by(models.Favourite.created_at.desc())
        .all()
    )
    vendor_ids = [row.vendor_id for row in saved]
    if not vendor_ids:
        return {"vendors": [], "vendor_ids": [], "count": 0}

    vendors = (
        db.query(models.Vendor)
        .filter(models.Vendor.id.in_(vendor_ids), models.Vendor.is_suspended == False)  # noqa: E712
        .all()
    )
    distances = _distances(db, [v.id for v in vendors], lat, lng)
    now = datetime.now(timezone.utc)
    saved_order = {vendor_id: index for index, vendor_id in enumerate(vendor_ids)}

    payload = []
    for vendor in sorted(vendors, key=lambda v: saved_order.get(v.id, 999)):
        live = _live_deals(vendor, now)
        prices = [decay_pricing.calculate_decay_price(deal) for deal in live]
        next_closing = _as_utc(live[0].closing_time) if live else None
        distance = distances.get(vendor.id)
        payload.append(
            {
                "id": vendor.id,
                "name": vendor.name,
                "shop_category": vendor.shop_category,
                "rating": vendor.rating,
                "image_url": next((deal.image_url for deal in live if deal.image_url), None),
                "distance_m": round(distance, 1) if distance is not None else None,
                "live_listings": len(live),
                "boxes_left": sum((deal.quantity or 0) for deal in live),
                "lowest_price": round(min(prices), 2) if prices else None,
                "next_closing": next_closing.isoformat().replace("+00:00", "Z") if next_closing else None,
                "dietary_tags": sorted({deal.dietary_tag for deal in live if deal.dietary_tag}),
            }
        )

    return {"vendors": payload, "vendor_ids": vendor_ids, "count": len(payload)}


@router.post("/{vendor_id}/toggle", response_model=dict, status_code=status.HTTP_200_OK)
def toggle_favourite(
    vendor_id: int,
    db: Session = Depends(get_db),
    user: dict = Depends(require_student),
):
    """Saves or unsaves a shop. Safe to call twice — it always reports the end state."""
    vendor = db.query(models.Vendor).filter(models.Vendor.id == vendor_id).first()
    if vendor is None:
        raise HTTPException(status_code=404, detail="Shop not found")

    existing = (
        db.query(models.Favourite)
        .filter(
            models.Favourite.student_id == user["id"],
            models.Favourite.vendor_id == vendor_id,
        )
        .first()
    )

    if existing is not None:
        db.delete(existing)
        db.commit()
        favourited = False
    else:
        db.add(models.Favourite(student_id=user["id"], vendor_id=vendor_id))
        db.commit()
        favourited = True

    count = (
        db.query(func.count(models.Favourite.id))
        .filter(models.Favourite.student_id == user["id"])
        .scalar()
        or 0
    )

    return {
        "vendor_id": vendor_id,
        "favourited": favourited,
        "count": int(count),
        "message": f"{vendor.name} saved to your favourites."
        if favourited
        else f"{vendor.name} removed from your favourites.",
    }
