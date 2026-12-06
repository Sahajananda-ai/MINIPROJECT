"""Server-side Razorpay client and signature checks.

Two rules keep this honest:

* The app never sees the key secret. It only receives the publishable key id
  and an `order_…` id, so a tampered client cannot invent a paid order.
* Nothing is fulfilled before a signature check. Checkout returns three values
  through the browser, which the customer controls, so every value is verified
  here with HMAC-SHA256 before stock moves.

Only the standard library is used, so the backend needs no extra dependency.
`RAZORPAY_API_BASE` is configurable so the test suite can point at a local stub
instead of the live gateway.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import urllib.error
import urllib.request
from typing import Any

from ..core.config import settings

API_BASE = "https://api.razorpay.com"


class GatewayError(Exception):
    """A gateway problem we can translate into an HTTP response."""

    def __init__(self, message: str, status_code: int = 502):
        super().__init__(message)
        self.message = message
        self.status_code = status_code


def is_configured() -> bool:
    return bool(settings.RAZORPAY_KEY_ID and settings.RAZORPAY_KEY_SECRET)


def is_test_key() -> bool:
    return settings.RAZORPAY_KEY_ID.startswith("rzp_test")


def _request(method: str, path: str, payload: dict[str, Any] | None = None) -> dict[str, Any]:
    if not is_configured():
        raise GatewayError("Card and UPI payments are not configured on this server.", 503)

    base = (settings.RAZORPAY_API_BASE or API_BASE).rstrip("/")
    body = json.dumps(payload).encode() if payload is not None else None
    request = urllib.request.Request(f"{base}{path}", data=body, method=method)
    credentials = f"{settings.RAZORPAY_KEY_ID}:{settings.RAZORPAY_KEY_SECRET}".encode()
    request.add_header("Authorization", "Basic " + base64.b64encode(credentials).decode())
    request.add_header("Content-Type", "application/json")

    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            raw = response.read().decode()
    except urllib.error.HTTPError as exc:
        raw_error = exc.read().decode(errors="replace")
        description = None
        try:
            description = json.loads(raw_error).get("error", {}).get("description")
        except Exception:
            description = None
        raise GatewayError(description or f"Razorpay rejected the request ({exc.code}).")
    except urllib.error.URLError as exc:
        raise GatewayError(f"Could not reach Razorpay: {exc.reason}")

    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        raise GatewayError("Razorpay returned an unreadable response.")


def create_order(
    *,
    amount_paise: int,
    receipt: str,
    notes: dict[str, str],
    description: str,
) -> dict[str, Any]:
    """Creates a gateway order. The amount is what the customer will be charged."""
    return _request(
        "POST",
        "/v1/orders",
        {
            "amount": int(amount_paise),
            "currency": "INR",
            "receipt": receipt[:40],
            "notes": notes,
            "description": description[:200],
        },
    )


def fetch_order(order_id: str) -> dict[str, Any]:
    """Reads the authoritative amount and notes for an order we created."""
    return _request("GET", f"/v1/orders/{order_id}")


def fetch_payment(payment_id: str) -> dict[str, Any]:
    """Reads a payment: captured amount, amount already refunded, notes."""
    return _request("GET", f"/v1/payments/{payment_id}")


def refund_payment(
    payment_id: str,
    amount_paise: int,
    notes: dict[str, str],
) -> dict[str, Any]:
    """Sends money back to the customer's original payment method.

    A partial amount is allowed by Razorpay, but SaveBite always refunds what is
    still owed, so a second call for the same payment is guarded by the caller
    (see services/refunds.py).
    """
    return _request(
        "POST",
        f"/v1/payments/{payment_id}/refund",
        {
            "amount": int(amount_paise),
            "speed": "normal",
            "notes": notes,
            "receipt": f"sb-refund-{payment_id}"[:40],
        },
    )


def checkout_signature(order_id: str, payment_id: str) -> str:
    """HMAC the checkout returns, rebuilt with the key secret."""
    message = f"{order_id}|{payment_id}".encode()
    return hmac.new(settings.RAZORPAY_KEY_SECRET.encode(), message, hashlib.sha256).hexdigest()


def verify_checkout_signature(order_id: str, payment_id: str, signature: str) -> bool:
    if not (order_id and payment_id and signature) or not is_configured():
        return False
    return hmac.compare_digest(checkout_signature(order_id, payment_id), signature)


def verify_webhook_signature(raw_body: bytes, signature: str | None) -> bool:
    """Validates X-Razorpay-Signature against the raw request bytes.

    The body is never re-serialised before this check: any change to the bytes
    (key order, whitespace) would break the digest.
    """
    secret = settings.RAZORPAY_WEBHOOK_SECRET
    if not secret or not signature:
        return False
    expected = hmac.new(secret.encode(), raw_body, hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, signature)
