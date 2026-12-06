"""Real card/UPI payments through Razorpay.

The flow is the standard server-side one and deliberately leaves no shortcut:

1. `POST /payments/orders` - authenticated, checks the customer actually holds a
   box, and asks Razorpay for an order with the exact amount. Only the public
   key id and the gateway order id go back to the app.
2. Razorpay Checkout collects the money in the browser.
3. `POST /payments/verify` - the signature is rebuilt here with the key secret
   before any stock moves. Until then the box is still just a hold.
4. `POST /payments/webhook` - the same order can also be completed by a signed
   webhook, so a closed tab after paying still yields a pickup pass.

Both completion paths call the same idempotent `finalize_paid_order`, so a
duplicate webhook or a retried verify cannot issue two boxes.
"""

import json
import logging
import time
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Request
from sqlalchemy.orm import Session

from .. import models, schemas
from ..core.config import settings
from ..database import get_db
from ..dependencies import require_student
from ..routers import deals
from ..services import decay_pricing, razorpay_gateway, refunds
from ..services.razorpay_gateway import GatewayError

router = APIRouter(prefix="/payments", tags=["Payments (Razorpay)"])
logger = logging.getLogger("savebite.payments")


def _require_gateway() -> None:
    if not razorpay_gateway.is_configured():
        raise HTTPException(
            status_code=503,
            detail=(
                "Card and UPI payments are not set up on this server yet. "
                "Add RAZORPAY_KEY_ID and RAZORPAY_KEY_SECRET to backend/.env."
            ),
        )


@router.get("/config")
def payment_config(user: dict = Depends(require_student)):
    """What the app needs to know before showing a pay button.

    The key id is publishable (it ships in every Razorpay Checkout page); the
    secret never leaves the server.
    """
    configured = razorpay_gateway.is_configured()
    return {
        "provider": "razorpay",
        "configured": configured,
        "key_id": settings.RAZORPAY_KEY_ID if configured else None,
        "currency": "INR",
        "mode": "test" if configured and razorpay_gateway.is_test_key() else ("live" if configured else "demo"),
    }


@router.post("/orders")
def create_payment_order(
    request: schemas.PaymentOrderRequest,
    db: Session = Depends(get_db),
    user: dict = Depends(require_student),
):
    """Creates the Razorpay order for a box the customer is currently holding."""
    _require_gateway()

    deal = db.query(models.Deal).filter(models.Deal.id == request.deal_id).first()
    if not deal or not deal.is_active:
        raise HTTPException(status_code=404, detail="Deal not found or inactive")

    if deals.hold_seconds_left(deal.id, user["id"]) == 0:
        raise HTTPException(
            status_code=409,
            detail="Your reservation hold has expired. Please reserve the box again.",
        )

    amount = round(float(decay_pricing.calculate_decay_price(deal)), 2)
    amount_paise = max(int(round(amount * 100)), 100)  # Razorpay's minimum is ₹1

    notes = {"deal_id": str(deal.id), "student_id": str(user["id"])}
    if request.client_request_id:
        notes["client_request_id"] = request.client_request_id

    try:
        gateway_order = razorpay_gateway.create_order(
            amount_paise=amount_paise,
            receipt=f"sb-{deal.id}-u{user['id']}-{int(time.time())}",
            notes=notes,
            description=deal.title or "Surplus Mystery Box",
        )
    except GatewayError as exc:
        raise HTTPException(status_code=exc.status_code, detail=exc.message)

    return {
        "configured": True,
        "provider": "razorpay",
        "key_id": settings.RAZORPAY_KEY_ID,
        "gateway_order_id": gateway_order.get("id"),
        "amount": amount,
        "amount_paise": amount_paise,
        "currency": "INR",
        "deal_id": deal.id,
        "deal_title": deal.title or "Surplus Mystery Box",
        "vendor_name": deal.vendor.name if deal.vendor else "Surplus Partner",
        "mode": "test" if razorpay_gateway.is_test_key() else "live",
        "prefill": {"name": user.get("name") or "", "email": user.get("email") or ""},
    }


@router.post("/verify")
def verify_payment(
    request: schemas.PaymentVerifyRequest,
    db: Session = Depends(get_db),
    user: dict = Depends(require_student),
):
    """Checks the checkout signature, then fulfils the order.

    A bad signature is a hard stop: the app may have been tampered with, and no
    stock is released until the server sees a payment it can prove.
    """
    _require_gateway()

    if not razorpay_gateway.verify_checkout_signature(
        request.razorpay_order_id,
        request.razorpay_payment_id,
        request.razorpay_signature,
    ):
        raise HTTPException(
            status_code=400,
            detail="That payment could not be verified, so no box was issued.",
        )

    # The gateway, not the browser, is the authority on how much was paid.
    try:
        gateway_order = razorpay_gateway.fetch_order(request.razorpay_order_id)
    except GatewayError as exc:
        raise HTTPException(status_code=exc.status_code, detail=exc.message)

    notes: dict[str, Any] = gateway_order.get("notes") or {}
    if str(notes.get("student_id")) != str(user["id"]):
        raise HTTPException(status_code=403, detail="This payment belongs to another account.")

    deal_id = int(notes.get("deal_id") or request.deal_id)
    charged_amount = round(float(gateway_order.get("amount") or 0) / 100.0, 2)

    try:
        order = deals.finalize_paid_order(
            db,
            student_id=user["id"],
            deal_id=deal_id,
            client_request_id=notes.get("client_request_id") or request.client_request_id,
            charged_price=charged_amount,
            razorpay_order_id=request.razorpay_order_id,
            razorpay_payment_id=request.razorpay_payment_id,
        )
    except HTTPException as exc:
        # Money moved but the box cannot be issued (hold expired, sold out,
        # claimed by someone else). Send it back through Razorpay now, rather
        # than leaving a charge behind with only a promise attached.
        try:
            refund = refunds.refund_payment(request.razorpay_payment_id, reason="fulfilment_failed")
        except GatewayError as refund_exc:
            logger.error(
                "Payment %s captured but refund failed: %s",
                request.razorpay_payment_id,
                refund_exc.message,
            )
            raise HTTPException(
                status_code=502,
                detail=(
                    f"{exc.detail} Your payment ({request.razorpay_payment_id}) was captured, but the "
                    "automatic refund could not be sent just now. No box was issued; quote this "
                    "reference to support and the money will be returned in full."
                ),
            )

        raise HTTPException(
            status_code=exc.status_code,
            detail=(
                f"{exc.detail} Nothing was charged in the end: "
                f"₹{refund.amount:.0f} has been refunded to your original payment method"
                + (f" (refund {refund.refund_id})." if refund.refund_id else ".")
            ),
        )

    return deals._order_payload(
        db,
        order,
        message="Payment received. Present this pickup code at the counter.",
    )


@router.post("/webhook")
async def razorpay_webhook(request: Request, db: Session = Depends(get_db)):
    """Signed webhook endpoint for `payment.captured` / `order.paid`.

    Always answers 200 for events it chose not to act on: Razorpay retries for
    24 hours, and retrying a duplicate or an unrelated event helps nobody.
    """
    raw_body = await request.body()
    signature = request.headers.get("X-Razorpay-Signature")

    if not settings.RAZORPAY_WEBHOOK_SECRET:
        raise HTTPException(status_code=503, detail="Webhook secret is not configured.")
    if not razorpay_gateway.verify_webhook_signature(raw_body, signature):
        raise HTTPException(status_code=400, detail="Invalid webhook signature.")

    try:
        event = json.loads(raw_body.decode())
    except (ValueError, UnicodeDecodeError):
        raise HTTPException(status_code=400, detail="Malformed webhook body.")

    event_type = event.get("event") or ""
    if event_type not in ("payment.captured", "order.paid"):
        return {"status": "ignored", "event": event_type}

    entity = ((event.get("payload") or {}).get("payment") or {}).get("entity") or {}
    payment_id = entity.get("id")
    gateway_order_id = entity.get("order_id")
    if not payment_id or not gateway_order_id:
        return {"status": "ignored", "reason": "payment reference missing"}

    already = (
        db.query(models.Order)
        .filter(models.Order.razorpay_payment_id == payment_id)
        .first()
    )
    if already:
        return {"status": "already_processed", "order_id": already.id}

    try:
        gateway_order = razorpay_gateway.fetch_order(gateway_order_id)
    except GatewayError as exc:
        return {"status": "ignored", "reason": exc.message}

    notes: dict[str, Any] = gateway_order.get("notes") or entity.get("notes") or {}
    if not notes.get("student_id") or not notes.get("deal_id"):
        return {"status": "ignored", "reason": "order was not created by SaveBite"}

    try:
        order = deals.finalize_paid_order(
            db,
            student_id=int(notes["student_id"]),
            deal_id=int(notes["deal_id"]),
            client_request_id=notes.get("client_request_id"),
            charged_price=round(float(gateway_order.get("amount") or entity.get("amount") or 0) / 100.0, 2),
            razorpay_order_id=gateway_order_id,
            razorpay_payment_id=payment_id,
            # The customer already paid; a hold that lapsed while the browser
            # closed must not cost them the box.
            require_hold=False,
        )
    except HTTPException as exc:
        # Same rule as /verify: money that landed without a box goes back.
        try:
            refund = refunds.refund_payment(payment_id, reason="webhook_fulfilment_failed")
        except GatewayError as refund_exc:
            logger.error("Webhook payment %s captured but refund failed: %s", payment_id, refund_exc.message)
            # 502 makes Razorpay retry the webhook, which retries the refund.
            raise HTTPException(
                status_code=502,
                detail=f"Could not issue the box or refund it yet: {refund_exc.message}",
            )
        return {
            "status": "refunded",
            "reason": str(exc.detail),
            "refund_id": refund.refund_id,
            "amount": refund.amount,
            "already_refunded": refund.already_refunded,
        }

    return {"status": "processed", "order_id": order.id}
