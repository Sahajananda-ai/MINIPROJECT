# Taking real payments with Razorpay

SaveBite charges real money through **Razorpay Checkout**, but only after the
server has verified the payment's signature. This page is the whole setup, from
"no account" to a refund landing back on your card in about ten minutes.

The backend never trusts the browser: it creates the gateway order, rebuilds the
HMAC signature, and asks Razorpay what was actually captured. Refunds go through
the same accounting — a refund is only ever reported to the customer after
Razorpay accepted it.

---

## 1. Get test API keys (free, no KYC)

1. Sign up at <https://dashboard.razorpay.com/signup> (email + password, no GST
   or bank details needed for test mode).
2. Stay in **Test Mode** — the toggle in the header must say *Test Mode*. Test
   money is fake; no card is ever charged.
3. Open **Account & Settings → API Keys** (or *Developers → API Keys*) →
   **Generate Test Key**.
4. A popup shows **Key Id** (`rzp_test_…`) and **Key Secret**. The secret is
   shown **once** — copy it now. If you lose it, generate a new key pair.

## 2. Put them in `backend/.env`

Create `backend/.env` (next to `.env.example`, it is git-ignored):

```ini
RAZORPAY_KEY_ID=rzp_test_XXXXXXXXXXXXXX
RAZORPAY_KEY_SECRET=your_test_key_secret
RAZORPAY_WEBHOOK_SECRET=any_long_random_string
```

Generate the webhook secret yourself, for example:

```bash
python -c "import secrets; print(secrets.token_hex(24))"
```

Then restart the backend **from the project root** (not from `backend/`):

```bash
.venv/Scripts/python.exe -m uvicorn backend.main:app --host 127.0.0.1 --port 8000
```

Check it:

```bash
curl -H "Authorization: Bearer <your token>" http://127.0.0.1:8000/payments/config
# {"provider":"razorpay","configured":true,"key_id":"rzp_test_…","currency":"INR","mode":"test"}
```

`configured: false` means the keys were not picked up: `.env` is in the wrong
folder, or the server was started before you saved it.

## 3. Pay with a test card

In the app: sign in as a customer → open a box → **Reserve** → checkout shows
**Secure UPI / card payment** with a `TEST MODE` chip → **Pay ₹… securely** →
Razorpay's sheet opens.

| What | Value |
| --- | --- |
| Card number | `4111 1111 1111 1111` |
| Expiry | any future date |
| CVV | any 3 digits |
| OTP | `1234` (test mode accepts any OTP the sheet asks for) |
| UPI (test) | `success@razorpay` succeeds, `failure@razorpay` fails |

On the Dashboard, **Transactions → Payments** shows the captured payment, and
**Orders** shows the order the backend created with `deal_id` / `student_id`
notes.

## 4. Webhooks (payments that finish with the tab closed)

Useful when the customer pays and closes the browser before the app can call
`/payments/verify`. Expose your local server, e.g.:

```bash
ngrok http 8000
```

Then **Account & Settings → Webhooks → Add New Webhook**:

* **Webhook URL**: `https://<public-host>/payments/webhook`
* **Secret**: the same `RAZORPAY_WEBHOOK_SECRET` from `.env`
* **Active events**: `payment.captured`, `order.paid`

The endpoint checks `X-Razorpay-Signature` against the raw body, then fulfils the
order. It answers `200` for events it ignores (duplicates, unrelated orders) so
Razorpay does not retry for 24 hours; it answers `502` only when it needs the
retry (a refund it could not send yet).

Webhooks are optional for the viva: the app's own `/payments/verify` call is the
primary path.

## 5. Refunds are real

There are three ways money can end up captured without a box:

| Situation | What happens |
| --- | --- |
| Hold lapsed / last box sold while paying | `/payments/verify` refunds the payment before replying |
| Same situation, discovered by a webhook | webhook refunds, and retries if Razorpay is unreachable |
| Customer cancels a paid box | `/deals/orders/{id}/cancel` refunds, then restores stock |

Every refund is sent to `POST /v1/payments/{id}/refund` and only reported once
Razorpay accepts it. The `rfnd_…` id is stored on the order
(`refund_id`, `refund_amount`, `refunded_at`) and shown in *My Pickups*.

If Razorpay cannot be reached, the customer is told exactly that: the cancel
endpoint returns `502` and the box stays theirs, so nobody is told "refunded"
while their money is still with us. In the dashboard, **Transactions → Refunds**
lists every refund the demo created.

## 6. Going live (optional, not needed for review)

Repeat step 1 in **Live Mode** with KYC completed, put the `rzp_live_…` pair in
`.env`, restart. Live keys move real money — never commit them, never ship them
in the app, and keep them out of the repo.

---

### Troubleshooting

| Symptom | Cause |
| --- | --- |
| Checkout says "Demo checkout" | Server reported `configured: false` — keys missing or server not restarted |
| Checkout says "Payment unavailable", button disabled | `/payments/config` could not be read; the app refuses to invent an order |
| `503` from `/payments/orders` | Server has no keys |
| `400` from `/payments/verify` | Signature did not match — tampered request or wrong key secret |
| `502` from cancel | Razorpay unreachable, refund not sent, box still valid |
