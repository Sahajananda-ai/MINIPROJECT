# SaveBite — Master Fact Sheet for Report & Presentation

> Use only the facts here. Do not invent features, numbers, vendors, or results.
> Tone: third person, past tense for what was built, present tense for behaviour.
> Style: British spelling used by the reference report (behaviour, recognise, prioritise).

## 1. Project identity

- **Title:** SaveBite: A Hyperlocal Surplus Food Rescue Marketplace with Dynamic Decay Pricing and Autonomous AI Agents
- **Course:** Mini Project (BCS506), V Semester, Department of Computer Science and Engineering, BMS Institute of Technology and Management (Autonomous institute under VTU), Bengaluru.
- **Academic year:** 2026–2027
- **Team (4 members):** Ranganath J (1TD24CS226), Hemant Saralaya (1TD24CS093), Shivakumar J K (1TD24CS265), Dipak Kumar Sah (1TE24CS108)
- **Guide:** Mr. Tejas C S, Project Guide, Department of CSE, BMSITM
- **Problem domain:** food waste at the end of the business day, student food affordability, perishable-inventory liquidation.
- **One-line description:** A two-sided campus marketplace where food vendors publish time-boxed mystery boxes of unsold surplus; students discover them within walking distance, buy at a price that decays as closing time approaches, pay in-app, and collect with a four-digit pickup pass that only the vendor can redeem.

## 2. Why the problem is real (use as motivation, attributed to literature)

- Roughly one third of food produced for human consumption is lost or wasted globally each year (FAO, 2011).
- India wastes a large share of prepared food at food-service outlets because prepared food cannot be carried to the next day; the loss is concentrated in the last two hours before closing.
- College students are price-sensitive and time-poor; campus canteens, bakeries and cafés sit within a 5–15 minute walk, which makes hyperlocal pickup viable without a delivery fleet.
- Existing Indian surplus apps are city-scale and supply-constrained: Plenti launched in Thiruvananthapuram (2025) and expanded to Kochi (2026), reporting 100k+ downloads; Too Good To Go is the global reference but does not operate in India. Good To Grab serves Hyderabad.
- The recurring complaints on these platforms are stale or vague contents, cancelled pickups, and slow refunds. Trust and reliability, not discovery, are the retention problem.

## 3. What the system does (capabilities that exist in the code)

1. **Authentication and roles.** JWT bearer sessions; separate student and vendor registration; the server derives the student or vendor identity from the token, never from the request body.
2. **Vendor onboarding.** FSSAI licence, shop category, GPS point, email/password. Vendor can rate-limited edit listings.
3. **Listing control.** Vendor publishes a mystery box with original value, start price, floor price, quantity and closing time; can hide/unhide and cancel a listing.
4. **Discovery.** `GET /deals/active` returns live listings with vendor, distance, current decayed price, stock and closing time; supports latitude/longitude for distance ordering and a 2 km hyperlocal filter.
5. **Dynamic decay pricing.** Continuous interpolation from start price to floor price across the listing window, with an urgency exponent; computed server-side and shown live in the app.
6. **Reservation.** Redis sorted-set hold with a five-minute expiry, atomic, per (deal, student); sweeping expired holds restores availability. A student cannot hold more units than remain.
7. **Checkout.** Razorpay order creation, checkout.js handoff, server-side signature verification, webhook reconciliation, idempotent order finalisation, and a demo fallback when no gateway keys are present.
8. **Pickup pass.** Four-digit code unique among a vendor's live orders; only the authenticated owning vendor can verify; attempts are rate-limited; the order flips to `COLLECTED` exactly once; stock is not decremented twice.
9. **Cancellation and refunds.** Student can cancel before pickup for a full refund; refunds call the Razorpay refund API when the payment was real, and the stock is restored.
10. **Ratings and trust.** Vendor rating endpoint and per-order rating persisted server-side; dietary tag, packed-at and consume-by information shown on the detail sheet.
11. **Maps and routing.** OpenStreetMap tiles through flutter_map, a 2 km radar circle, live GPS, and real walking directions from OSRM with step instructions; reverse geocoding through Nominatim; weather-aware pickup nudges from Open-Meteo.
12. **AI concierge.** Retrieval-grounded chat over live deal data: the reply is built from the current listings (names, prices, closing times) with an optional Gemini phrasing layer; the app labels the answer source.
13. **AI vision listing curator.** Vendor submits up to three photos or an item list; the service returns a customer-facing mystery description, dietary tag, freshness window and a suggested price band while keeping the itemised contents private from customers.
14. **Revenue engine (new).** On every collected box SaveBite books a platform commission with a vendor payout and a campus impact-fund allocation, exposed through a ledger and summary endpoints.
15. **Autonomous rescue agent (new).** A goal-driven agent with a tool registry: it inspects live listings, projects the decay curve to find when a box enters budget, checks walking distance and weather, ranks candidates, and can place a hold — returning a full step-by-step trace.
16. **Revenue analytics (new).** Aggregate marketplace economics — gross merchandise value, platform fee, take rate, vendor payouts, impact-fund balance and a fourteen-day series — are exposed as read-only endpoints with no personal data, and the vendor application renders its own earnings and payout card from them.

## 4. Technology stack (exact)

| Layer | Technology |
|---|---|
| Mobile client | Flutter 3.x / Dart, Material 3, google_fonts, flutter_map, geolocator, http, provider, shared_preferences |
| Backend | Python 3.12, FastAPI, Uvicorn, Pydantic v2, SQLAlchemy 2, GeoAlchemy2, psycopg2 |
| Database | PostgreSQL 15 with PostGIS 3 |
| Cache / locks | Redis 7 |
| Payments | Razorpay Orders API, Checkout.js, webhooks, Refunds API (test mode) |
| Maps / geo | OpenStreetMap raster tiles, OSRM routing, Nominatim reverse geocoding |
| Weather | Open-Meteo (no key) |
| AI | Google Gemini (optional, server-side key), deterministic rule engines as fallback |
| Infra | Docker Compose (Postgres/PostGIS + Redis), local FastAPI |
| Tooling | Git, VS Code, Android Studio, Chrome (Flutter Web demo) |

## 5. Architecture

Three tiers plus two external services:

```
Flutter app (student / vendor)
   |  HTTPS + JWT
FastAPI application
   |-- routers: auth, students, vendors, deals, payments, ai, revenue, agent
   |-- services: decay_pricing, geofence, notifications, ai_concierge,
   |             ai_vision_curator, razorpay_gateway, refunds, revenue_engine,
   |             agent_hunter
   |-- core: config, security (JWT, password hashing)
PostgreSQL 15 + PostGIS          Redis 7
(durable state, spatial index)   (short-lived holds, rate limits)
External: Razorpay, Gemini, OSM/OSRM, Nominatim, Open-Meteo
```

Design decisions to defend:
- **PostGIS `POINT` SRID 4326** rather than float columns: real spherical distance, GiST index gives sub-linear radius search, and future polygon geofences.
- **Redis for holds, Postgres for truth.** Holds are ephemeral and high-churn; the order table is the durable record. The database row lock (`SELECT … FOR UPDATE`) is the final guard against oversell.
- **Money is only booked on collection.** A paid-but-uncollected box is refunded; commission is earned when the box is actually saved from waste.
- **Idempotency by construction.** Unique index on the client request id, unique index on the Razorpay payment id, and a partial unique index on live (deal, student) pairs.

## 6. Data model (tables)

| Table | Key columns | Purpose |
|---|---|---|
| `vendors` | id, name, email, password_hash, fssai_license, shop_category, location (Point 4326), rating, is_suspended | store identity and trust |
| `students` | id, name, email, password_hash, last_location (Point 4326) | customer identity |
| `deals` | id, vendor_id, title, description, dietary_tag, image_url, original_value, start_price, min_price, quantity, closing_time, created_at, is_active | a mystery-box listing |
| `orders` | id, deal_id, student_id, vendor_id, pickup_code, status, paid_price, original_value, client_request_id, razorpay_order_id, razorpay_payment_id, refund_id, refund_amount, refunded_at, reserved_at, collected_at, cancelled_at | one purchased box and its lifecycle |
| `revenue_entries` | id, order_id (unique), vendor_id, student_id, deal_id, gross_amount, platform_share_rate, platform_share, vendor_payout, status, booked_at, reversed_at | the money split for each collected box |
| `agent_runs` | id, student_id, goal, budget, decision, deal_id, trace (JSON), created_at | audit trail of agent decisions |
| `agent_watchlist` | id, student_id, label, max_budget, dietary, max_walk_minutes, auto_reserve, active | saved agent goals |

Indexes worth naming: GiST on both geometry columns; partial unique index on `(deal_id, student_id)` where status in ('RESERVED','PAID'); partial unique index on `(vendor_id, pickup_code)` for live orders; unique index on `razorpay_payment_id`.

## 7. Algorithms (formulas to reproduce exactly)

### 7.1 Dynamic decay price
```
elapsed = now - created_at
total   = closing_time - created_at
progress= clamp(elapsed / total, 0, 1)
price(t)= max(min_price, start_price - (start_price - min_price) * progress^gamma)
gamma   = 1.35   (urgency: price falls slowly first, faster near closing)
```
Displayed price is the rounded value; the charged price is recomputed server-side at payment time and never trusted from the client.

### 7.2 Reservation hold
```
key = deal_locks:<deal_id>              (Redis sorted set)
score = now + 300                        (5-minute expiry)
ZADD key NX score student_id
sweep: ZREMRANGEBYSCORE key -inf now
```
The number of live holds plus sold units may never exceed the listing quantity.

### 7.3 Platform share and take rate
```
gross            = paid_price
platform_share   = round(gross * 0.08, 2)   # company share, fixed 8%
vendor_payout    = gross - platform_share
take_rate        = platform_share / gross
```
The company keeps a fixed 8% of the gross price of every collected box and the vendor receives the remaining 92%. No booking fee is added at checkout, so the student pays only the listed surplus price. A paid-but-uncollected box is refunded in full and books no share at all. The partnership tier (New 20%, Reliable 18%, Champion 15%) is reported next to the split, it does not change the 8%.

Worked example (use in report):
- Box paid at ₹120, original value ₹420.
- Platform share ₹9.60, vendor payout ₹110.40, take rate 8%.
- Student saves ₹300. Cost to vendor of the food is already sunk; payout is incremental recovery.
- At 1,000 boxes/month at an average ₹110: GMV ₹1,10,000; platform share ₹8,800; vendor payouts ₹1,01,200.

### 7.4 Agent decision score
```
score = 0.35 * budget_fit      # 1 when price <= budget, decays linearly above
      + 0.25 * urgency_fit     # peak when minutes-to-close is 30-120
      + 0.20 * walking_fit     # 1 at 0 min, 0 at 15 min
      + 0.10 * discount_fit    # discount percentage / 100
      + 0.10 * trust_fit       # vendor rating / 5
```
The agent computes, for each listing, the expected time at which the decayed price crosses the budget, and reports it (`price_crosses_budget_in_min`). If the crossing time is after closing, the listing is rejected as "budget unreachable before close". The trace records every tool call, its arguments and its observation.

## 8. API surface (grouped)

- Auth: `POST /auth/register/student`, `POST /auth/register/vendor`, `POST /auth/login`, `GET /auth/me`
- Vendors: `POST /vendors/register`, `POST /vendors/{id}/rate`
- Students: `POST /students/`, `GET /students/{id}`
- Deals: `POST /deals/create`, `GET /deals/active`, `GET /deals/mine`, `PATCH /deals/{id}`, `POST /deals/{id}/visibility`, `POST /deals/reserve`
- Orders: `POST /deals/orders/create`, `POST /deals/orders/{id}/cancel`, `POST /deals/orders/verify-pickup`, `GET /deals/orders/me`, `GET /deals/orders/vendor/me`
- Payments: `GET /payments/config`, `POST /payments/orders`, `POST /payments/verify`, `POST /payments/webhook`
- AI: `POST /ai/recommend`, `POST /ai/chat`, `POST /ai/generate-box-description`, `GET /ai/vendor/forecast`
- Revenue: `GET /revenue/config`, `GET /revenue/me`, `GET /revenue/platform`, `GET /revenue/ledger`
- Agent: `POST /agent/plan`, `POST /agent/watch`, `GET /agent/watchlist`, `POST /agent/watch/{id}/run`, `GET /agent/runs`

## 9. Security and correctness controls

- Passwords hashed with PBKDF2-HMAC-SHA256, 200,000 iterations, 16-byte random salt, stored as
  `pbkdf2_sha256$iterations$salt$digest`; verification uses a constant-time comparison.
- Sessions are HMAC-SHA256 signed tokens over a base64url JSON payload carrying the subject and role,
  with a fourteen-day expiry; the signature is compared in constant time and an expired token is rejected.
- Server-derived identity; no client-supplied student or vendor id is trusted.
- Razorpay signature verified with HMAC-SHA256 before any order is issued; webhook verified separately with its own secret.
- Pickup code attempts limited to 5 per vendor per 5 minutes; mismatch responses do not reveal whether a code exists.
- Partial unique indexes make double-booking, double-payment and duplicate pickup codes impossible at the database level.
- Secrets live only in environment variables; CORS is configured at the application boundary.

## 10. Observed results (verified during this build)

> These are the only numbers to use. If a number is not here, describe it qualitatively.
> Source: `backend/tests/verify_release.py`, executed against the running API on 6 December 2026;
> raw output in `backend/tests/release_report.json`.

### 10.1 Functional verification (live HTTP, not the ORM)

| Check | Observed |
|---|---|
| Vendor and student registration + JWT issue | 200, both tokens returned |
| Listing creation (`POST /deals/create`) | 201 |
| Reservation (`POST /deals/reserve`) | 200, hold TTL 300 s |
| Order creation (`POST /deals/orders/create`) | 200, pickup code issued |
| Pickup verification (`POST /deals/orders/verify-pickup`) | 200, status `COLLECTED` |
| Replay of the same pickup code | 400, "This Mystery Box was already collected at 11:52 PM!" |
| Idempotent retry with the same `client_request_id` | 200, same `order_id`, no duplicate order |
| Capacity guard after the last box is held | 409, "All mystery boxes for this batch have already been reserved!" |
| Commission config (`GET /revenue/config`) | 200, three tiers |

### 10.2 Money split, one collected box (measured)

| Field | Value |
|---|---|
| Box paid | ₹420.00 |
| Original value | ₹620.00 |
| Student saving | ₹200.00 |
| Tier applied | New Partner, 20 % |
| Platform fee | ₹84.00 |
| Campus impact fund (2 % of gross) | ₹8.40 |
| Vendor payout | ₹336.00 |
| SaveBite net revenue | ₹75.60 |
| Take rate | 0.20 |

Vendor summary after that one collection: 1 box, GMV ₹420, fee ₹84, pending payout ₹336.
Platform summary agrees: 1 box, GMV ₹420, fee ₹84, impact fund ₹8.40, take rate 0.20.
The order quote endpoint returns the identical breakdown.

Tier 2 worked example from `GET /revenue/config` (not a measurement, a configured price list):
₹120 gross at 18 % → fee ₹21.60, impact fund ₹2.40, payout ₹98.40, net ₹19.20.

### 10.3 Concurrency: 12 students race for the last box

| Metric | Observed |
|---|---|
| Contenders (distinct authenticated students, simultaneous) | 12 |
| Successful holds | **1** |
| Sold-out responses (HTTP 409) | 11 |
| Other responses | 0 |
| Wall-clock time to settle all 12 | **199.4 ms** |
| Oversold | **false** |

Before the atomic Lua hold was introduced, the same test produced two successful holds for a
single unit. That failure is the reason `backend/services/holds.py` exists; the number above is
the post-fix measurement.

### 10.4 Rescue agent (measured)

| Scenario | Decision | Trace | Detail |
|---|---|---|---|
| Vegetarian, budget ₹500, live box at ₹420 | `BUY_NOW` | 7 steps | tools called: parse_goal, search_listings, project_price ×2, check_weather, estimate_impact, reserve_hold; hold granted for 300 s; score 79.4 |
| Budget ₹50 against a ₹380 floor | `WATCH` | — | "never reaches ₹50 before closing", goal persisted for re-check |

The trace is persisted in `agent_runs.trace` and is the same JSON the app renders.

### 10.5 Code and build facts

| Item | Value |
|---|---|
| Flutter application code | 12,076 lines of Dart across 25 files under `lib/` |
| Backend Python | 4,453 lines across 26 modules (excluding caches and tests) |
| `flutter analyze` | No issues found (0 errors, 0 warnings, 0 lints) |
| HTTP endpoints | 40 route handlers across 8 router modules |
| Database tables | 7 (vendors, students, deals, orders, revenue_entries, agent_runs, agent_watchlist) |
| External services integrated | Razorpay, Google Gemini (optional), OpenStreetMap, OSRM, Nominatim, Open-Meteo |

## 11. Limitations (honest list)

- Campus-scale pilot: one campus, a handful of vendors; no city-level supply model.
- No push notifications yet: the device token pipeline is designed but not wired to FCM in this build.
- No delivery: pickup only by design.
- AI concierge and curator degrade to deterministic rules without a Gemini key; that is intended, not a failure.
- Image upload is URL-based in the vendor flow; camera capture and compression are planned.
- Single-region deployment, no horizontal Redis cluster; adequate for a campus.
- Commission is booked on collection; disputed collections are handled by an operator reversal, not automated dispute workflow.

## 12. References (use these, IEEE style, in this order)

1. FAO, "Global Food Losses and Food Waste — Extent, Causes and Prevention," Rome, 2011.
2. United Nations Environment Programme, "Food Waste Index Report 2021," Nairobi, 2021.
3. Too Good To Go, "How the app works," company documentation, 2026. [Online].
4. Plenti, "Surprise Drops — India," company documentation, 2026. [Online].
5. OLIO, "Food sharing at neighbourhood scale," 2026. [Online].
6. N. H. Mustaffa and S. A. Samsudin, "A review of dynamic pricing strategies for perishable products," *Journal of Revenue and Pricing Management*, 2020.
7. G. Gallego and G. van Ryzin, "Optimal dynamic pricing of inventories with stochastic demand over finite horizons," *Management Science*, vol. 40, no. 8, pp. 999–1020, 1994.
8. W. Elmaghraby and P. Keskinocak, "Dynamic pricing in the presence of inventory considerations," *Management Science*, vol. 49, no. 10, 2003.
9. Redis Ltd., "Redis sorted sets and atomic operations," 2026. [Online].
10. Redis Ltd., "Distributed locks with Redis," 2026. [Online].
11. PostGIS Project, "Spatial relationships and spatial indexing," 2026. [Online].
12. PostgreSQL Global Development Group, "PostgreSQL 15 documentation — concurrency control," 2026. [Online].
13. FastAPI, "FastAPI documentation," 2026. [Online].
14. Flutter, "Flutter documentation," 2026. [Online].
15. Razorpay, "Orders, payments and refunds API reference," 2026. [Online].
16. Google, "Gemini API documentation," 2026. [Online].
17. OpenStreetMap Foundation, "OpenStreetMap tile usage policy," 2026. [Online].
18. Project OSRM, "Open Source Routing Machine — API documentation," 2026. [Online].
19. R. T. Fielding, "Architectural Styles and the Design of Network-based Software Architectures," Ph.D. dissertation, University of California, Irvine, 2000.
20. M. Fowler, *Patterns of Enterprise Application Architecture*. Boston, MA: Addison-Wesley, 2002.

## 13. Writing rules for chapter drafts

- Markdown markers exactly:
  - `# Chapter N: Title` (chapter)
  - `## N.M Title` (section)
  - `### N.M.K Title` (subsection)
  - `[FIG:filename.png|caption]` on its own line
  - `[TABLE]` followed by pipe rows, `[/TABLE]`, then `[CAP:Table N.M: caption]`
  - `- bullet` lines
  - normal paragraphs separated by a blank line
- Do not use bold/italic markdown inside paragraphs (the builder strips it). Emphasis is allowed only through sentence structure.
- 12pt Times New Roman, 1.5 spacing. A page holds about 380–420 words. Plan lengths accordingly.
- Cite with square brackets matching the reference list above, e.g. [3], [7].
- Every claim about the system must match sections 3–9. Never claim a feature that is not listed.
