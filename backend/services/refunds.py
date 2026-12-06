"""Refunding captured money for real.

A captured payment must never turn into a promise. Three paths can end with
money taken but no box handed over:

* checkout completed, but the 5-minute hold lapsed or the last box went to
  someone else while the customer was paying;
* a signed webhook arriving for that same situation long after the tab closed;
* a customer cancelling a paid box before pickup.

All three come through here, which asks Razorpay to send the money back. The
gateway is the ledger: its `amount_refunded` decides whether a refund is still
owed, so a retried verify, a retried cancel or a webhook after a manual refund
can never issue a second one.

If Razorpay cannot be reached this raises `GatewayError` and the caller must say
so plainly — never show a refund that did not happen.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Optional

from sqlalchemy.orm import Session

from .. import models
from . import razorpay_gateway
from .razorpay_gateway import GatewayError

logger = logging.getLogger("savebite.refunds")


@dataclass
class RefundResult:
    amount: float
    refund_id: Optional[str]
    already_refunded: bool
    # "gateway" = Razorpay sent the money back, "internal" = no money was ever
    # charged (demo checkout), so only the record keeps the amount.
    mode: str


def refund_payment(payment_id: str, *, reason: str) -> RefundResult:
    """Refunds one captured payment in full, at most once.

    `reason` is stored on the refund in Razorpay's dashboard, which keeps the
    books readable when the demo is reviewed weeks later.
    """
    payment = razorpay_gateway.fetch_payment(payment_id)
    captured = int(payment.get("amount") or 0)
    already = int(payment.get("amount_refunded") or 0)

    if captured and already >= captured:
        return RefundResult(
            amount=already / 100.0,
            refund_id=(payment.get("refunds") or {}).get("items", [{}])[0].get("id")
            if isinstance(payment.get("refunds"), dict)
            else None,
            already_refunded=True,
            mode="gateway",
        )

    outstanding = (captured - already) if captured else 0
    if outstanding <= 0:
        raise GatewayError("Razorpay has no captured amount to refund for this payment.", 409)

    refund = razorpay_gateway.refund_payment(
        payment_id,
        outstanding,
        notes={"reason": reason[:120], "source": "savebite"},
    )
    amount = float(refund.get("amount") or outstanding) / 100.0
    logger.info("Refunded %s: %.2f INR (%s, %s)", payment_id, amount, refund.get("id"), reason)
    return RefundResult(
        amount=amount,
        refund_id=refund.get("id"),
        already_refunded=False,
        mode="gateway",
    )


def refund_order(db: Session, order: models.Order, *, reason: str) -> RefundResult:
    """Refunds an order and records it on the row. Does not commit.

    The caller commits together with the status change, so a refund can never be
    sent while the order stays silently collectable.
    """
    if order.refund_amount and order.refund_id:
        return RefundResult(
            amount=float(order.refund_amount),
            refund_id=order.refund_id,
            already_refunded=True,
            mode="gateway",
        )

    if order.razorpay_payment_id:
        result = refund_payment(order.razorpay_payment_id, reason=reason)
    else:
        # Demo checkout or a pre-Razorpay order: nothing was charged, but the
        # amount still belongs in the record so the books add up.
        result = RefundResult(
            amount=float(order.paid_price or 0),
            refund_id=None,
            already_refunded=False,
            mode="internal",
        )

    order.refund_amount = round(result.amount, 2)
    order.refunded_at = datetime.now(timezone.utc)
    if result.refund_id:
        order.refund_id = result.refund_id
    return result
