from fastapi import APIRouter, Depends, HTTPException, status, BackgroundTasks, Query
from typing import List, Optional
from sqlalchemy.orm import Session
from sqlalchemy import func, select, cast
from sqlalchemy.exc import IntegrityError
from geoalchemy2 import Geography
from datetime import datetime, timezone, timedelta
import secrets
import time
from .. import models, schemas
from ..database import get_db
from ..dependencies import require_student, require_vendor
from ..redis_client import redis_client
from ..services import geofence, notifications, decay_pricing, refunds
from ..services.razorpay_gateway import GatewayError
from ..core.config import settings

router = APIRouter(
    prefix="/deals",
    tags=["Deals (Mystery Boxes)"]
)

# How long a reservation hold lasts (matches the client-side checkout countdown)
LOCK_TTL_SECONDS = 300

# Hyperlocal feed defaults: the app advertises a 2 km radius, so that is the
# default the API enforces when coordinates are supplied.
DEFAULT_RADIUS_METERS = 2000
MAX_RADIUS_METERS = 20000


def locks_key(deal_id: int) -> str:
    return f"deal_locks:{deal_id}"


def locks_for_deal(deal_id: int):
    return redis_client


def sweep_expired_locks(deal_id: int, now_ts: float) -> int:
    """Drops holds whose 5 minutes elapsed so capacity returns to the pool."""
    key = locks_key(deal_id)
    redis_client.zremrangebyscore(key, "-inf", now_ts)
    return redis_client.zcard(key)

@router.post("/create", response_model=schemas.DealResponse, status_code=status.HTTP_201_CREATED)
def create_deal(
    deal: schemas.DealCreate,
    background_tasks: BackgroundTasks,
    db: Session = Depends(get_db),
    user: dict = Depends(require_vendor),
):
    # The listing vendor comes from the signed token — a client cannot publish
    # deals on behalf of another shop.
    vendor_id = user["id"]
    vendor = db.query(models.Vendor).filter(models.Vendor.id == vendor_id).first()
    if not vendor:
        raise HTTPException(status_code=404, detail="Vendor not found")

    # Ensure closing time is in the future
    now = datetime.now(timezone.utc)
    closing_time = deal.closing_time
    if closing_time.tzinfo is None:
        closing_time = closing_time.replace(tzinfo=timezone.utc)
    if closing_time <= now:
        raise HTTPException(status_code=400, detail="Closing time must be in the future")

    # Guard against obviously nonsensical pricing input
    if deal.min_price > deal.start_price:
        raise HTTPException(status_code=400, detail="min_price cannot exceed start_price")
    if deal.start_price > deal.original_value:
        raise HTTPException(status_code=400, detail="start_price cannot exceed the original value")

    # Create the deal in PostgreSQL
    new_deal = models.Deal(
        vendor_id=vendor_id,
        title=deal.title or "Surplus Mystery Box",
        description=deal.description,
        dietary_tag=deal.dietary_tag or "Vegetarian",
        image_url=deal.image_url,
        original_value=deal.original_value,
        start_price=deal.start_price,
        min_price=deal.min_price,
        quantity=deal.quantity,
        closing_time=closing_time
    )
    db.add(new_deal)
    db.commit()
    db.refresh(new_deal)

    # Calculate TTL for Redis (Time remaining in seconds)
    time_remaining = max(60, int((closing_time - now).total_seconds()))

    # Store inventory count in Redis with TTL so it auto-expires when the shop closes
    redis_key = f"deal_inventory:{new_deal.id}"
    redis_client.set(redis_key, deal.quantity, ex=time_remaining)

    # --- THE MISSING LINK: SPATIAL GEOFENCING ---
    # Find all students within 2km (2000 meters)
    nearby_students = geofence.find_students_near_vendor(db, vendor_id=vendor.id, radius_meters=2000)
    
    # Send push notifications in the background so it doesn't slow down the API response
    background_tasks.add_task(
        notifications.send_push_notification_to_students, 
        nearby_students, 
        new_deal.id, 
        vendor.name
    )
    
    return new_deal

def _origin_point(lat: float, lng: float):
    """The customer's location as a PostGIS point (longitude first, SRID 4326)."""
    return func.ST_SetSRID(func.ST_MakePoint(lng, lat), 4326)


@router.get("/active", response_model=List[schemas.DealWithVendorResponse])
def get_active_deals(
    lat: Optional[float] = Query(None, ge=-90, le=90, description="Customer latitude"),
    lng: Optional[float] = Query(None, ge=-180, le=180, description="Customer longitude"),
    radius: int = Query(
        DEFAULT_RADIUS_METERS,
        ge=100,
        le=MAX_RADIUS_METERS,
        description="Search radius in metres around (lat, lng)",
    ),
    db: Session = Depends(get_db),
):
    """
    Active, in-stock deals with the vendor's coordinates and the LIVE decayed
    price. The client must render `current_price` (the price actually charged),
    not `start_price`.

    With `lat` + `lng` this is a true hyperlocal feed: PostGIS returns only
    shops inside `radius` metres (default 2 km), nearest first, each carrying
    `distance_m`. Without coordinates it falls back to the old behaviour — every
    active box, soonest closing first — so the app still works when location
    permission is denied.
    """
    now = datetime.now(timezone.utc)
    has_origin = lat is not None and lng is not None

    live_filters = (
        models.Deal.is_active == True,
        models.Deal.closing_time > now,
        models.Deal.quantity > 0,
    )

    if has_origin:
        origin = _origin_point(lat, lng)
        distance = func.ST_Distance(
            cast(models.Vendor.location, Geography),
            cast(origin, Geography),
        )
        rows = (
            db.query(models.Deal, distance.label("distance_m"))
            .join(models.Vendor, models.Deal.vendor_id == models.Vendor.id)
            .filter(
                *live_filters,
                func.ST_DWithin(
                    cast(models.Vendor.location, Geography),
                    cast(origin, Geography),
                    radius,
                ),
            )
            .order_by(distance.asc())
            .all()
        )
    else:
        rows = [
            (deal, None)
            for deal in db.query(models.Deal)
            .filter(*live_filters)
            .order_by(models.Deal.closing_time.asc())
            .all()
        ]

    results = []
    for deal, distance_m in rows:
        vendor = deal.vendor
        lng, vlat = _lng_lat(vendor.location, db, vendor.id)  # noqa: F841 (lng reused as longitude below)
        current_price = decay_pricing.calculate_decay_price(deal)

        results.append({
            **{k: v for k, v in deal.__dict__.items() if k != "_sa_instance_state"},
            "current_price": current_price,
            "distance_m": round(float(distance_m), 1) if distance_m is not None else None,
            "discount_percent": (
                round(((deal.original_value - current_price) / deal.original_value) * 100)
                if deal.original_value and deal.original_value > 0 else 0
            ),
            "vendor": {
                "id": vendor.id,
                "name": vendor.name,
                "fssai_license": vendor.fssai_license,
                "shop_category": vendor.shop_category,
                "rating": vendor.rating,
                "is_suspended": vendor.is_suspended,
                "longitude": lng,
                "latitude": vlat,
            }
        })
    
    return results


def _lng_lat(location, db: Session, vendor_id: int):
    """
    Reads a PostGIS POINT without a per-deal round trip.
    Falls back to a filtered ST_X/ST_Y query if the geometry is unexpected.
    """
    if location is None:
        return None, None
    try:
        raw = bytes(location) if not isinstance(location, (bytes, str)) else location
        if isinstance(raw, str):
            if raw.upper().startswith("POINT"):
                coords = raw[raw.index("(") + 1:raw.index(")")].split()
                return float(coords[0]), float(coords[1])
            raw = bytes.fromhex(raw)
        if isinstance(raw, bytes):
            import struct
            # EWKB little-endian: 1 byte order, 4 type, optional 4-byte SRID, then lon/lat doubles
            if len(raw) >= 25 and raw[0] == 1 and (struct.unpack("<I", raw[1:5])[0] & 0x20000000):
                return struct.unpack("<dd", raw[9:25])
            if len(raw) >= 21 and raw[0] == 1:
                return struct.unpack("<dd", raw[5:21])
    except Exception:
        pass
    try:
        lng = db.execute(select(func.ST_X(models.Vendor.location)).where(models.Vendor.id == vendor_id)).scalar()
        lat = db.execute(select(func.ST_Y(models.Vendor.location)).where(models.Vendor.id == vendor_id)).scalar()
        return lng, lat
    except Exception:
        return None, None

def _vendor_deal_payload(deal: models.Deal, orders_count: int) -> dict:
    """One listing as the vendor's control panel needs it."""
    now = datetime.now(timezone.utc)
    closing = deal.closing_time
    if closing and closing.tzinfo is None:
        closing = closing.replace(tzinfo=timezone.utc)
    return {
        "id": deal.id,
        "title": deal.title,
        "image_url": deal.image_url,
        "shop_category": deal.vendor.shop_category if deal.vendor else None,
        "original_value": deal.original_value,
        "start_price": deal.start_price,
        "min_price": deal.min_price,
        "current_price": decay_pricing.calculate_decay_price(deal),
        "quantity": deal.quantity,
        "orders_count": orders_count,
        "is_active": deal.is_active,
        "expired": bool(closing and closing <= now),
        "closing_time": closing.isoformat().replace("+00:00", "Z") if closing else None,
    }


def _order_counts(db: Session, vendor_id: int) -> dict:
    """{deal_id: orders} for one shop, in a single grouped query."""
    rows = (
        db.query(models.Order.deal_id, func.count(models.Order.id))
        .filter(models.Order.vendor_id == vendor_id)
        .group_by(models.Order.deal_id)
        .all()
    )
    return {deal_id: count for deal_id, count in rows}


@router.get("/mine", response_model=List[dict])
def get_my_deals(db: Session = Depends(get_db), user: dict = Depends(require_vendor)):
    """Every listing this shop has published, newest first.

    This is what makes a listing manageable after it is created: live decayed
    price, boxes left, how many actually sold, and whether it is paused.
    """
    vendor_id = user["id"]
    deals = (
        db.query(models.Deal)
        .filter(models.Deal.vendor_id == vendor_id)
        .order_by(models.Deal.created_at.desc())
        .all()
    )
    counts = _order_counts(db, vendor_id)
    return [_vendor_deal_payload(deal, counts.get(deal.id, 0)) for deal in deals]


@router.patch("/{deal_id}", response_model=dict)
@router.post("/{deal_id}/visibility", response_model=dict)
def set_deal_visibility(
    deal_id: int,
    request: schemas.DealVisibilityUpdate,
    db: Session = Depends(get_db),
    user: dict = Depends(require_vendor),
):
    """Pause or resume one of this shop's listings.

    Pausing removes the box from the customer feed immediately without touching
    orders that are already paid — those customers still collect normally.
    Scoped to the signed token, so a vendor can never pause another shop's box.
    """
    vendor_id = user["id"]
    deal = (
        db.query(models.Deal)
        .filter(models.Deal.id == deal_id, models.Deal.vendor_id == vendor_id)
        .with_for_update()
        .first()
    )
    if deal is None:
        raise HTTPException(status_code=404, detail="Listing not found for this shop")

    now = datetime.now(timezone.utc)
    closing = deal.closing_time
    if closing and closing.tzinfo is None:
        closing = closing.replace(tzinfo=timezone.utc)

    if request.is_active:
        if closing and closing <= now:
            raise HTTPException(
                status_code=400,
                detail="This listing has already closed. Publish a new box instead.",
            )
        if (deal.quantity or 0) <= 0:
            raise HTTPException(
                status_code=400,
                detail="Every box in this batch sold out. Publish a new box instead.",
            )

    deal.is_active = request.is_active
    db.commit()
    db.refresh(deal)

    counts = _order_counts(db, vendor_id)
    return {
        "success": True,
        "message": "Listing is live again." if request.is_active else "Listing paused — hidden from customers.",
        "deal": _vendor_deal_payload(deal, counts.get(deal.id, 0)),
    }


@router.post("/reserve", response_model=schemas.ReserveResponse)
def reserve_deal(
    request: schemas.ReserveRequest,
    db: Session = Depends(get_db),
    user: dict = Depends(require_student),
):
    """
    Holds a box for 5 minutes.

    Locking model: a Redis sorted set `deal_locks:{deal_id}` stores one member per
    student with an expiry score. The set is swept of expired members before every
    capacity check, so an abandoned reservation heals itself when its 5 minutes end
    — no permanently decremented stock, no phantom sold-out.
    """
    student_id = user["id"]  # server-derived, never client-supplied

    # 1. Fetch deal from DB to verify it exists and is active
    deal = db.query(models.Deal).filter(models.Deal.id == request.deal_id).first()
    if not deal or not deal.is_active:
        raise HTTPException(status_code=404, detail="Deal not found or inactive")
        
    now = datetime.now(timezone.utc)
    closing_time = deal.closing_time
    if closing_time and closing_time.tzinfo is None:
        closing_time = closing_time.replace(tzinfo=timezone.utc)

    if closing_time and closing_time <= now:
        raise HTTPException(status_code=400, detail="Deal has expired")

    # Strict inventory check: if DB quantity is 0 or less, reject immediately
    if deal.quantity <= 0:
        raise HTTPException(status_code=409, detail="All mystery boxes for this batch have already been reserved!")

    # 2. Already holding a live order for this deal? Return it idempotently.
    live_order = (
        db.query(models.Order)
        .filter(
            models.Order.deal_id == deal.id,
            models.Order.student_id == student_id,
            models.Order.status.in_(["RESERVED", "PAID"]),
        )
        .first()
    )
    if live_order:
        return schemas.ReserveResponse(
            success=True,
            message="You already have a live order for this box. See My Pickups for your code.",
            reserved_price=live_order.paid_price,
            expires_in_seconds=0,
        )

    # 3. Check for an existing hold (allows smooth re-entry into checkout)
    locks = locks_for_deal(deal.id)
    member = str(student_id)
    existing = locks.zscore(locks_key(deal.id), member)
    if existing is not None and existing > time.time():
        ttl = int(existing - time.time())
        current_price = decay_pricing.calculate_decay_price(deal)
        return schemas.ReserveResponse(
            success=True,
            message="Active reservation found. You have time remaining to complete payment.",
            reserved_price=current_price,
            expires_in_seconds=max(ttl, 1)
        )

    # 4. Sweep expired holds, then check capacity against DB truth
    sweep_expired_locks(deal.id, now_ts=time.time())
    held = int(locks.zcard(locks_key(deal.id)))
    if held >= deal.quantity:
        raise HTTPException(status_code=409, detail="All mystery boxes for this batch have already been reserved!")

    # 5. Acquire this student's hold (5 minute TTL)
    expires_at = time.time() + LOCK_TTL_SECONDS
    locks.zadd(locks_key(deal.id), {member: expires_at})
    locks.expire(locks_key(deal.id), LOCK_TTL_SECONDS * 2)

    current_price = decay_pricing.calculate_decay_price(deal)

    return schemas.ReserveResponse(
        success=True,
        message="Reservation successful. You have 5 minutes to complete payment.",
        reserved_price=current_price,
        expires_in_seconds=LOCK_TTL_SECONDS
    )


# Short, speakable pickup codes: four digits the customer reads out at the
# counter. A code only has to be unique among the *live* orders at one store
# (verification is scoped by vendor), so 9,000 combinations are plenty.
def _new_pickup_code(db: Session, vendor_id: int) -> str:
    for _ in range(200):
        candidate = f"{secrets.randbelow(9000) + 1000}"
        clash = (
            db.query(models.Order.id)
            .filter(
                models.Order.vendor_id == vendor_id,
                models.Order.pickup_code == candidate,
                models.Order.status.in_(["RESERVED", "PAID"]),
            )
            .first()
        )
        if not clash:
            return candidate
    raise HTTPException(
        status_code=503,
        detail="This store has too many live pickups right now. Please try again in a moment.",
    )


def hold_seconds_left(deal_id: int, student_id: int) -> int:
    """Seconds left on this customer's 5-minute hold for the deal (0 = none)."""
    key = locks_key(deal_id)
    score = redis_client.zscore(key, str(student_id))
    if score is None or score <= time.time():
        redis_client.zrem(key, str(student_id))
        return 0
    return max(int(score - time.time()), 1)


def finalize_paid_order(
    db: Session,
    *,
    student_id: int,
    deal_id: int,
    client_request_id: Optional[str] = None,
    charged_price: Optional[float] = None,
    razorpay_order_id: Optional[str] = None,
    razorpay_payment_id: Optional[str] = None,
    require_hold: bool = True,
) -> models.Order:
    """Turns a hold into a paid order exactly once.

    Both checkout paths share this: a verified Razorpay payment and the
    no-gateway demo path. Idempotency lives here, so a retried verify call or a
    duplicated webhook can never issue a second box or decrement stock twice.

    `charged_price` is the amount the gateway actually captured. It wins over a
    freshly recomputed decay price so the receipt always matches the payment.
    """
    if razorpay_payment_id:
        already_paid = (
            db.query(models.Order)
            .filter(models.Order.razorpay_payment_id == razorpay_payment_id)
            .first()
        )
        if already_paid:
            return already_paid

    if client_request_id:
        existing = (
            db.query(models.Order)
            .filter(models.Order.client_request_id == client_request_id)
            .first()
        )
        if existing:
            return existing

    existing_live = (
        db.query(models.Order)
        .filter(
            models.Order.deal_id == deal_id,
            models.Order.student_id == student_id,
            models.Order.status.in_(["RESERVED", "PAID"]),
        )
        .first()
    )
    if existing_live:
        # A verified payment for a box this customer already holds records the
        # payment reference on that order instead of creating a second one.
        if razorpay_order_id and not existing_live.razorpay_order_id:
            existing_live.razorpay_order_id = razorpay_order_id
        if razorpay_payment_id and not existing_live.razorpay_payment_id:
            existing_live.razorpay_payment_id = razorpay_payment_id
            db.commit()
            db.refresh(existing_live)
        return existing_live

    # Lock the deal row so concurrent buyers cannot oversell the last box
    deal = (
        db.query(models.Deal)
        .filter(models.Deal.id == deal_id)
        .with_for_update()
        .first()
    )
    if not deal:
        raise HTTPException(status_code=404, detail="Deal not found")

    if require_hold and hold_seconds_left(deal.id, student_id) == 0:
        raise HTTPException(
            status_code=409,
            detail="Your reservation hold has expired. Please reserve the box again.",
        )

    if deal.quantity <= 0:
        raise HTTPException(status_code=409, detail="All boxes for this deal are completely sold out.")

    now = datetime.now(timezone.utc)
    price = charged_price if charged_price is not None else decay_pricing.calculate_decay_price(deal)
    order = models.Order(
        deal_id=deal.id,
        student_id=student_id,
        vendor_id=deal.vendor_id,
        pickup_code=_new_pickup_code(db, deal.vendor_id),
        status="PAID",
        paid_price=round(float(price), 2),
        original_value=deal.original_value,
        reserved_at=now,
        client_request_id=client_request_id,
        razorpay_order_id=razorpay_order_id,
        razorpay_payment_id=razorpay_payment_id,
    )
    db.add(order)

    # Permanently decrement inventory (row is locked, so this is atomic)
    deal.quantity = max(0, deal.quantity - 1)
    if deal.quantity == 0:
        deal.is_active = False

    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(status_code=409, detail="This box was just claimed by another customer.")
    db.refresh(order)

    # Release the hold now that it became a real order
    redis_client.zrem(locks_key(deal.id), str(student_id))
    return order


@router.post("/orders/create", response_model=dict)
def create_order(
    request: schemas.CreateOrderRequest,
    db: Session = Depends(get_db),
    user: dict = Depends(require_student),
):
    """
    Finalizes the reservation: converts the 5-minute hold into a paid order,
    decrements stock exactly once under a row lock, and issues a pickup pass.

    A valid hold is mandatory — this endpoint can no longer be called cold.
    """
    student_id = user["id"]  # server-derived, never client-supplied

    order = finalize_paid_order(
        db,
        student_id=student_id,
        deal_id=request.deal_id,
        client_request_id=request.client_request_id,
    )
    return _order_payload(db, order, message="Order confirmed! Present this pickup code at counter.")


def _order_payload(db: Session, order: models.Order, message: str = "") -> dict:
    """Shared response builder so retry/idempotent paths return identical shapes."""
    vendor = order.vendor
    deal = order.deal
    vendor = deal.vendor if deal and deal.vendor else vendor
    closing = deal.closing_time if deal else None
    reserved_at = order.reserved_at.replace(tzinfo=timezone.utc) if order.reserved_at and order.reserved_at.tzinfo is None else order.reserved_at
    closing_str = None
    if closing:
        closing = closing.replace(tzinfo=timezone.utc) if closing.tzinfo is None else closing
        closing_str = closing.isoformat().replace("+00:00", "Z")

    return {
        "success": True,
        "message": message or "Order confirmed!",
        "order_id": order.id,
        "pickup_code": order.pickup_code,
        "vendor_name": vendor.name if vendor else "Mystery Box Partner",
        "paid_price": order.paid_price,
        "remaining_quantity": deal.quantity if deal else 0,
        "order": {
            "id": order.id,
            "deal_id": order.deal_id,
            "pickup_code": order.pickup_code,
            "vendor_id": order.vendor_id,
            "vendor_name": vendor.name if vendor else "Mystery Box Partner",
            "shop_category": vendor.shop_category if vendor else "Surplus",
            "paid_price": order.paid_price,
            "original_value": order.original_value,
            "savings": round((order.original_value or 0) - (order.paid_price or 0), 2),
            "status": order.status,
            "reserved_at": reserved_at.isoformat().replace("+00:00", "Z") if reserved_at else None,
            "closing_time": closing_str,
        }
    }

@router.post("/orders/{order_id}/cancel", response_model=dict)
def cancel_order(
    order_id: int,
    db: Session = Depends(get_db),
    user: dict = Depends(require_student),
):
    """
    Customer-initiated cancellation with a full refund of the paid price.

    Only a box that is still waiting to be collected can be cancelled. The
    stock goes back on sale (the deal is re-activated while the shop is still
    open) and the 4-digit code is released, because a code is unique only among
    live orders. Idempotent: a retry returns the already-cancelled order.
    """
    order = (
        db.query(models.Order)
        .filter(models.Order.id == order_id)
        .with_for_update()
        .first()
    )
    if order is None:
        raise HTTPException(status_code=404, detail="Order not found")
    if order.student_id != user["id"]:
        raise HTTPException(status_code=403, detail="This order belongs to another account.")

    def _payload(message: str, refund: float) -> dict:
        return {
            "success": True,
            "message": message,
            "refund_amount": round(refund, 2),
            "order": _serialize_student_order(order),
        }

    if order.status == "CANCELLED":
        return _payload("This order was already cancelled.", 0.0)
    if order.status == "COLLECTED":
        raise HTTPException(
            status_code=409,
            detail="This box was already collected, so it can no longer be cancelled.",
        )
    if order.status not in ("RESERVED", "PAID"):
        raise HTTPException(
            status_code=409,
            detail=f"An order with status {order.status} cannot be cancelled.",
        )

    now = datetime.now(timezone.utc)

    # Send the money back before promising anything. If the gateway cannot be
    # reached the order stays live and collectable, because telling a customer
    # "refunded" while their money is still with us is worse than asking them
    # to press cancel again.
    try:
        refund = refunds.refund_order(db, order, reason="customer_cancelled")
    except GatewayError as exc:
        db.rollback()
        raise HTTPException(
            status_code=502,
            detail=(
                "We couldn't reach the payment provider, so the refund was not sent "
                f"and this box is still yours. Please try cancelling again in a moment. ({exc.message})"
            ),
        )

    deal = (
        db.query(models.Deal)
        .filter(models.Deal.id == order.deal_id)
        .with_for_update()
        .first()
    )
    if deal is not None and deal.closing_time is not None:
        closing = deal.closing_time
        if closing.tzinfo is None:
            closing = closing.replace(tzinfo=timezone.utc)
        if closing > now:
            # Shop still open: put the rescued box back on the shelf.
            deal.quantity = (deal.quantity or 0) + 1
            deal.is_active = True

    order.status = "CANCELLED"
    order.cancelled_at = now
    db.commit()
    db.refresh(order)

    # Release any 5-minute hold still parked on this box.
    locks_for_deal(order.deal_id).zrem(locks_key(order.deal_id), str(user["id"]))

    if refund.mode != "gateway":
        message = "Cancelled. This was a demo order, so no money was ever charged."
    elif refund.already_refunded:
        message = (
            f"Cancelled. The ₹{refund.amount:.0f} for this box had already been refunded "
            "to your original payment method."
        )
    else:
        message = (
            f"Cancelled. ₹{refund.amount:.0f} has been refunded to your original payment method"
            + (f" (ref {refund.refund_id})." if refund.refund_id else ".")
        )

    payload = _payload(message, refund.amount)
    payload["refund_id"] = refund.refund_id
    payload["refund_mode"] = refund.mode
    return payload


@router.post("/orders/verify-pickup", response_model=schemas.VerifyPickupResponse)
def verify_pickup(
    request: schemas.VerifyPickupRequest,
    db: Session = Depends(get_db),
    user: dict = Depends(require_vendor),
):
    """
    Vendor-facing validation: checks the code is valid, belongs to THIS vendor
    (taken from the signed token, never the request body), and is unused.

    Failed attempts are rate-limited per vendor so a 4-digit code (9,000
    possibilities) cannot be guessed at the counter.
    """
    vendor_id = user["id"]  # server-derived, never client-supplied
    clean_code = (request.pickup_code or "").strip().upper().replace(" ", "")
    if not clean_code:
        raise HTTPException(status_code=400, detail="Enter the customer's 4-digit pickup code.")

    # Rate-limit failed attempts: PICKUP_VERIFY_MAX_ATTEMPTS per window
    attempts_key = f"pickup_attempts:{vendor_id}"
    attempts = redis_client.incr(attempts_key)
    if attempts == 1:
        redis_client.expire(attempts_key, settings.PICKUP_VERIFY_WINDOW_SECONDS)
    if attempts > settings.PICKUP_VERIFY_MAX_ATTEMPTS:
        remaining = redis_client.ttl(attempts_key)
        raise HTTPException(
            status_code=429,
            detail=f"Too many wrong codes. Try again in {max(remaining, 1)} seconds.",
        )

    # Codes are unique per store only while an order is live, so the lookup is
    # scoped to the signed-in vendor. Two shops may legitimately be using the
    # same four digits at the same time. Row-locked so two staff cannot redeem
    # the same pass at once.
    matches = (
        db.query(models.Order)
        .filter(
            models.Order.vendor_id == vendor_id,
            func.upper(models.Order.pickup_code) == clean_code,
        )
        .order_by(models.Order.id.desc())
        .with_for_update()
        .all()
    )

    order = next((o for o in matches if o.status in ("RESERVED", "PAID")), None)

    if order is None:
        already = next((o for o in matches if o.status == "COLLECTED"), None)
        if already is not None:
            collected_at = already.collected_at
            if collected_at and collected_at.tzinfo is None:
                collected_at = collected_at.replace(tzinfo=timezone.utc)
            # Show local Indian time to staff, not UTC
            ist = timezone(timedelta(hours=5, minutes=30))
            collected_time_str = collected_at.astimezone(ist).strftime("%I:%M %p") if collected_at else "earlier"
            raise HTTPException(
                status_code=400,
                detail=f"This Mystery Box was already collected at {collected_time_str}!"
            )
        raise HTTPException(
            status_code=404,
            detail=f"No active order at your store uses the code {clean_code}. Ask the customer to check their app.",
        )

    # Mark as collected — this is the ONLY path that completes an order
    order.status = "COLLECTED"
    order.collected_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(order)

    redis_client.delete(attempts_key)  # successful handoff resets the counter

    deal = order.deal
    student = order.student
    student_name = student.name if student else "Customer"

    collected_at = order.collected_at.isoformat().replace("+00:00", "Z")
    return schemas.VerifyPickupResponse(
        success=True,
        message=f"Pickup verified! Mystery Box handed over to {student_name}.",
        order={
            "id": order.id,
            "deal_id": order.deal_id,
            "pickup_code": order.pickup_code,
            "student_name": student_name,
            "deal_title": deal.title if deal else "Surplus Mystery Box",
            "paid_price": order.paid_price,
            "original_value": order.original_value,
            "savings": round((order.original_value or 0) - (order.paid_price or 0), 2),
            "status": order.status,
            "collected_at": collected_at,
        }
    )


def _serialize_student_order(o: models.Order) -> dict:
    def _iso(value):
        if value is None:
            return None
        if value.tzinfo is None:
            value = value.replace(tzinfo=timezone.utc)
        return value.isoformat().replace("+00:00", "Z")

    vendor = o.vendor
    deal = o.deal
    return {
        "id": o.id,
        "deal_id": o.deal_id,
        "vendor_id": o.vendor_id,
        "pickup_code": o.pickup_code,
        "vendor_name": vendor.name if vendor else "Mystery Box Partner",
        "shop_category": vendor.shop_category if vendor else "Surplus",
        "latitude": None,
        "longitude": None,
        "paid_price": o.paid_price,
        "original_value": o.original_value,
        "savings": round((o.original_value or 0) - (o.paid_price or 0), 2),
        "status": o.status,
        "is_collected": o.status == "COLLECTED",
        "reserved_at": _iso(o.reserved_at),
        "closing_time": _iso(deal.closing_time) if deal else None,
        # Only present once money really moved back, so the app can say
        # "₹x refunded" instead of guessing.
        "refund_id": o.refund_id,
        "refund_amount": o.refund_amount,
        "refunded_at": _iso(o.refunded_at),
    }


@router.get("/orders/me", response_model=List[dict])
def get_my_orders(db: Session = Depends(get_db), user: dict = Depends(require_student)):
    """Orders for the signed-in student. Identity comes from the token."""
    orders = (
        db.query(models.Order)
        .filter(models.Order.student_id == user["id"])
        .order_by(models.Order.id.desc())
        .all()
    )
    results = []
    for o in orders:
        item = _serialize_student_order(o)
        # Expose vendor coordinates so the client can draw the route
        vendor = o.vendor
        if vendor is not None:
            lng, lat = _lng_lat(vendor.location, db, vendor.id)
            item["longitude"], item["latitude"] = lng, lat
        results.append(item)
    return results


@router.get("/orders/vendor/me", response_model=List[dict])
def get_my_vendor_orders(db: Session = Depends(get_db), user: dict = Depends(require_vendor)):
    """Orders for the signed-in vendor's store."""
    orders = (
        db.query(models.Order)
        .filter(models.Order.vendor_id == user["id"])
        .order_by(models.Order.id.desc())
        .all()
    )
    results = []
    for o in orders:
        student = o.student
        deal = o.deal
        results.append({
            "id": o.id,
            "deal_id": o.deal_id,
            "student_id": o.student_id,
            "pickup_code": o.pickup_code,
            "student_name": student.name if student else "Customer",
            "deal_title": deal.title if deal else "Surplus Box",
            "paid_price": o.paid_price,
            "original_value": o.original_value,
            "savings": round((o.original_value or 0) - (o.paid_price or 0), 2),
            "status": o.status,
            "is_collected": o.status == "COLLECTED",
            "reserved_at": o.reserved_at.isoformat().replace("+00:00", "Z") if o.reserved_at else None,
            "collected_at": o.collected_at.isoformat().replace("+00:00", "Z") if o.collected_at else None,
        })
    return results
