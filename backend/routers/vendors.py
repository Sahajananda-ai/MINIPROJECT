from datetime import datetime, timedelta, timezone
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from geoalchemy2 import Geography
from sqlalchemy import cast, func
from sqlalchemy.orm import Session

from .. import models, schemas
from ..database import get_db
from ..dependencies import require_student
from ..services import decay_pricing, storefront_content

router = APIRouter(
    prefix="/vendors",
    tags=["Vendors"]
)

@router.post("/register", response_model=schemas.VendorResponse, status_code=status.HTTP_201_CREATED)
def register_vendor(vendor: schemas.VendorCreate, db: Session = Depends(get_db)):
    # Check if FSSAI license already exists
    db_vendor = db.query(models.Vendor).filter(models.Vendor.fssai_license == vendor.fssai_license).first()
    if db_vendor:
        raise HTTPException(status_code=400, detail="FSSAI license already registered")

    # Convert lat/lon into PostGIS POINT format
    # Format: POINT(longitude latitude)
    point_wkt = f"POINT({vendor.longitude} {vendor.latitude})"

    # Create the database object
    new_vendor = models.Vendor(
        name=vendor.name,
        fssai_license=vendor.fssai_license,
        shop_category=vendor.shop_category,
        location=point_wkt
    )

    db.add(new_vendor)
    db.commit()
    db.refresh(new_vendor)

    return {
        "id": new_vendor.id,
        "name": new_vendor.name,
        "fssai_license": new_vendor.fssai_license,
        "shop_category": new_vendor.shop_category,
        "longitude": vendor.longitude,
        "latitude": vendor.latitude,
        "rating": new_vendor.rating,
        "is_suspended": new_vendor.is_suspended
    }

IST = timezone(timedelta(hours=5, minutes=30))


def _as_utc(value: Optional[datetime]) -> Optional[datetime]:
    if value is None:
        return None
    return value if value.tzinfo else value.replace(tzinfo=timezone.utc)


def _window_label(closing: Optional[datetime]) -> Optional[str]:
    """"Collect today, before 9:30 PM" — the shop's own closing time, in IST."""
    closing = _as_utc(closing)
    if closing is None:
        return None
    local = closing.astimezone(IST)
    now_local = datetime.now(timezone.utc).astimezone(IST)
    day = "today" if local.date() == now_local.date() else local.strftime("%a %d %b")
    # `%-I` is not portable to Windows, so the leading zero is stripped by hand.
    return f"Collect {day}, before {local.strftime('%I:%M %p').lstrip('0')}"


def _storefront_deal(deal: models.Deal, vendor: models.Vendor, distance_m: Optional[float]) -> dict:
    """One live listing, shaped exactly like a feed card so the same checkout works."""
    current_price = decay_pricing.calculate_decay_price(deal)
    discount = (
        round(((deal.original_value - current_price) / deal.original_value) * 100)
        if deal.original_value and deal.original_value > 0
        else 0
    )
    return {
        "id": deal.id,
        "title": deal.title,
        "description": deal.description,
        "dietary_tag": deal.dietary_tag,
        "image_url": deal.image_url,
        "original_value": deal.original_value,
        "start_price": deal.start_price,
        "min_price": deal.min_price,
        "current_price": current_price,
        "discount_percent": discount,
        "quantity": deal.quantity,
        "is_active": deal.is_active,
        "closing_time": _as_utc(deal.closing_time).isoformat().replace("+00:00", "Z")
        if deal.closing_time
        else None,
        "distance_m": round(float(distance_m), 1) if distance_m is not None else None,
        "vendor": {
            "id": vendor.id,
            "name": vendor.name,
            "fssai_license": vendor.fssai_license,
            "shop_category": vendor.shop_category,
            "rating": vendor.rating,
            "is_suspended": vendor.is_suspended,
            "longitude": None,
            "latitude": None,
        },
    }


@router.get("/{vendor_id}/storefront", response_model=dict)
def get_storefront(
    vendor_id: int,
    lat: Optional[float] = Query(None, ge=-90, le=90, description="Customer latitude"),
    lng: Optional[float] = Query(None, ge=-180, le=180, description="Customer longitude"),
    db: Session = Depends(get_db),
):
    """Everything one shop page shows, in a single call.

    Real data: the shop's live boxes and their decayed prices, how many boxes it
    has actually handed over, its coordinates and distance, and the aggregated
    review scores. Curated copy (about text, packaging, allergens, collection
    steps) comes from `storefront_content`, chosen by the shop's category — a
    shop never has to write it, and it never reveals what is inside a box.
    """
    vendor = db.query(models.Vendor).filter(models.Vendor.id == vendor_id).first()
    if vendor is None:
        raise HTTPException(status_code=404, detail="Shop not found")

    row = (
        db.query(
            func.ST_X(models.Vendor.location).label("lng"),
            func.ST_Y(models.Vendor.location).label("lat"),
        )
        .filter(models.Vendor.id == vendor_id)
        .first()
    )
    vendor_lng = float(row.lng) if row and row.lng is not None else None
    vendor_lat = float(row.lat) if row and row.lat is not None else None

    distance_m = None
    if lat is not None and lng is not None and row is not None:
        origin = func.ST_SetSRID(func.ST_MakePoint(lng, lat), 4326)
        distance_m = (
            db.query(
                func.ST_Distance(
                    cast(models.Vendor.location, Geography),
                    cast(origin, Geography),
                )
            )
            .filter(models.Vendor.id == vendor_id)
            .scalar()
        )

    now = datetime.now(timezone.utc)
    deals = (
        db.query(models.Deal)
        .filter(
            models.Deal.vendor_id == vendor_id,
            models.Deal.is_active == True,  # noqa: E712
            models.Deal.quantity > 0,
            models.Deal.closing_time > now,
        )
        .order_by(models.Deal.closing_time.asc())
        .all()
    )
    deal_payloads = [_storefront_deal(deal, vendor, distance_m) for deal in deals]
    for payload in deal_payloads:
        payload["vendor"]["latitude"] = vendor_lat
        payload["vendor"]["longitude"] = vendor_lng

    boxes_saved = (
        db.query(func.count(models.Order.id))
        .filter(
            models.Order.vendor_id == vendor_id,
            models.Order.status == "COLLECTED",
        )
        .scalar()
        or 0
    )

    first_listing = (
        db.query(func.min(models.Deal.created_at))
        .filter(models.Deal.vendor_id == vendor_id)
        .scalar()
    )
    partner_since = _as_utc(first_listing)

    review_row = (
        db.query(
            func.count(models.VendorReview.id),
            func.avg(models.VendorReview.stars),
            func.avg(models.VendorReview.collection),
            func.avg(models.VendorReview.quality),
            func.avg(models.VendorReview.variety),
            func.avg(models.VendorReview.quantity),
        )
        .filter(models.VendorReview.vendor_id == vendor_id)
        .first()
    )
    review_count = int(review_row[0] or 0) if review_row else 0

    def _avg(value):
        return round(float(value), 2) if value is not None else None

    highlights = (
        db.query(models.VendorReview, models.Student)
        .outerjoin(models.Student, models.VendorReview.student_id == models.Student.id)
        .filter(
            models.VendorReview.vendor_id == vendor_id,
            models.VendorReview.comment.isnot(None),
        )
        .order_by(models.VendorReview.created_at.desc())
        .limit(3)
        .all()
    )

    profile = storefront_content.profile_for(vendor.shop_category)
    soonest = deals[0] if deals else None

    return {
        "vendor": {
            "id": vendor.id,
            "name": vendor.name,
            "shop_category": vendor.shop_category,
            "fssai_license": vendor.fssai_license,
            "rating": vendor.rating,
            "is_suspended": vendor.is_suspended,
            "latitude": vendor_lat,
            "longitude": vendor_lng,
        },
        "distance_m": round(float(distance_m), 1) if distance_m is not None else None,
        "stats": {
            "boxes_saved": boxes_saved,
            "live_listings": len(deals),
            "boxes_left": sum((deal.quantity or 0) for deal in deals),
            "partner_since": partner_since.isoformat().replace("+00:00", "Z")
            if partner_since
            else None,
            "partner_days": (now - partner_since).days if partner_since else None,
        },
        "rating": {
            "average": _avg(review_row[1]) if review_count else round(float(vendor.rating or 0), 2),
            "count": review_count,
            "sub_scores": {
                "collection": _avg(review_row[2]),
                "quality": _avg(review_row[3]),
                "variety": _avg(review_row[4]),
                "quantity": _avg(review_row[5]),
            },
            "highlights": [
                {
                    "stars": review.stars,
                    "comment": review.comment,
                    "name": (student.name.split()[0] if student and student.name else "A customer"),
                    "created_at": _as_utc(review.created_at).isoformat().replace("+00:00", "Z")
                    if review.created_at
                    else None,
                }
                for review, student in highlights
            ],
        },
        "about": {
            "headline": profile["headline"],
            "body": profile["about"],
            "good_to_know": profile["good_to_know"],
        },
        "pickup": {
            "window_label": _window_label(soonest.closing_time) if soonest else "No boxes live right now",
            "instructions": profile["instructions"],
            "packaging": profile["packaging"],
            "allergens": profile["allergens"],
        },
        "deals": deal_payloads,
    }


@router.post("/{vendor_id}/reviews", response_model=dict, status_code=status.HTTP_201_CREATED)
def review_vendor(
    vendor_id: int,
    request: schemas.VendorReviewCreate,
    db: Session = Depends(get_db),
    user: dict = Depends(require_student),
):
    """Leaves a review for a shop this customer has actually collected from.

    Only verified pickups may review, so a storefront's score cannot be gamed
    from a fresh account. The shop's headline rating is recomputed from the
    stored reviews, never from a rolling guess.
    """
    vendor = db.query(models.Vendor).filter(models.Vendor.id == vendor_id).first()
    if vendor is None:
        raise HTTPException(status_code=404, detail="Shop not found")

    collected = (
        db.query(models.Order)
        .filter(
            models.Order.vendor_id == vendor_id,
            models.Order.student_id == user["id"],
            models.Order.status == "COLLECTED",
        )
        .order_by(models.Order.id.desc())
        .first()
    )
    if collected is None:
        raise HTTPException(
            status_code=403,
            detail="You can review a shop after collecting a box from it.",
        )

    already = (
        db.query(models.VendorReview)
        .filter(
            models.VendorReview.vendor_id == vendor_id,
            models.VendorReview.student_id == user["id"],
        )
        .first()
    )
    if already is not None:
        raise HTTPException(status_code=409, detail="You have already reviewed this shop.")

    review = models.VendorReview(
        vendor_id=vendor_id,
        student_id=user["id"],
        order_id=collected.id,
        stars=request.stars,
        collection=request.collection,
        quality=request.quality,
        variety=request.variety,
        quantity=request.quantity,
        comment=(request.comment or "").strip() or None,
    )
    db.add(review)
    db.flush()

    average = (
        db.query(func.avg(models.VendorReview.stars))
        .filter(models.VendorReview.vendor_id == vendor_id)
        .scalar()
    )
    vendor.rating = round(float(average), 2)
    db.commit()
    db.refresh(review)

    return {
        "success": True,
        "message": "Thanks — your review is live on the shop page.",
        "review_id": review.id,
        "vendor_rating": vendor.rating,
    }


@router.post("/{vendor_id}/rate", response_model=dict)
def rate_vendor(vendor_id: int, request: schemas.RateVendorRequest, db: Session = Depends(get_db)):
    vendor = db.query(models.Vendor).filter(models.Vendor.id == vendor_id).first()
    if not vendor:
        raise HTTPException(status_code=404, detail="Vendor not found")

    # A simple moving average for rating (in reality you'd store all ratings and compute)
    # We will just shift the rating 10% towards the new rating
    vendor.rating = round((vendor.rating * 0.9) + (request.rating * 0.1), 2)
    
    # Auto-suspend logic
    if vendor.rating < 3.0:
        vendor.is_suspended = True
        
    db.commit()
    db.refresh(vendor)

    return {
        "success": True, 
        "new_rating": vendor.rating, 
        "is_suspended": vendor.is_suspended,
        "message": "Account suspended due to low ratings" if vendor.is_suspended else "Rating submitted"
    }
