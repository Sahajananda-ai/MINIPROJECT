"""Seeds demo vendors + deals via the real API so the app preview has content.

Run:  .venv/Scripts/python.exe seed_demo_deals.py
"""
import json
import os
import sys
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone

# Point this at whichever port the API is running on, e.g.
#   SAVEBITE_API=http://127.0.0.1:8010 .venv/Scripts/python.exe seed_demo_deals.py
BASE = os.environ.get("SAVEBITE_API", "http://127.0.0.1:8000")
PASSWORD = "Demo123!"

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")


def post(path, payload, token=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(
        BASE + path, data=json.dumps(payload).encode(), headers=headers, method="POST"
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            return json.loads(resp.read())
    except urllib.error.HTTPError as e:
        print(f"ERROR {path}: {e.code} {e.read().decode(errors='replace')[:200]}")
        return None


# name, email, category, lat, lon
VENDORS = [
    ("Midnight Boulangerie", "demo.bakery@savebite.in", "Bakery", 13.1362, 77.5665),
    ("Cafe Mocha Lane", "demo.cafe@savebite.in", "Cafe", 13.1346, 77.5640),
    ("Spice Court Tiffin House", "demo.restaurant@savebite.in", "Restaurant", 13.1370, 77.5630),
]

DEALS = {
    "Bakery": [
        {
            "title": "🥐 Midnight Boulangerie Secret Vault",
            "description": (
                "A decadent surprise assortment of today's oven-fresh French viennoiseries "
                "and artisan bakes. Expect golden, flaky butter layers, warm comforting "
                "aromas, and delicate sweet and savoury finishes hand-crafted by our master "
                "baker. 100% vegetarian surplus rescued at peak freshness!"
            ),
            "dietary_tag": "100% Pure Vegetarian • Contains Dairy",
            "image_url": "https://images.unsplash.com/photo-1509440159596-0249088772ff?w=800&auto=format&fit=crop&q=80",
            "original_value": 420, "start_price": 210, "min_price": 120,
            "quantity": 3, "hours": 4,
        },
        {
            "title": "🥖 Golden Crust Evening Bake Box",
            "description": (
                "A warm mystery collection straight from this evening's oven — think "
                "buttery buns, seed-topped rolls and one hidden sweet treat. Baked this "
                "afternoon, rescued before midnight, sealed while still soft!"
            ),
            "dietary_tag": "Vegetarian • Freshly Baked Today",
            "image_url": "https://images.unsplash.com/photo-1555507036-ab1f4038808a?w=800&auto=format&fit=crop&q=80",
            "original_value": 350, "start_price": 175, "min_price": 100,
            "quantity": 4, "hours": 6,
        },
    ],
    "Cafe": [
        {
            "title": "🥪 Cafe Mocha Panini Parcels",
            "description": (
                "Grilled vegetable paninis and pesto wraps pressed minutes before closing, "
                "each box a warm surprise with a cookie bonus. Made fresh with garden "
                "greens, no reheats, no shortcuts!"
            ),
            "dietary_tag": "Vegetarian • Contains Dairy & Nuts",
            "image_url": "https://images.unsplash.com/photo-1528735602780-2552fd46c7af?w=800&auto=format&fit=crop&q=80",
            "original_value": 360, "start_price": 180, "min_price": 110,
            "quantity": 3, "hours": 3,
        },
    ],
    "Restaurant": [
        {
            "title": "🍛 Spice Court Shahi Feast Box",
            "description": (
                "A hearty surprise from tomorrow's tiffin plan — paneer makhani, dal "
                "tadka, jeera rice and tandoori rotis packed hot and sealed. Complete "
                "meal, restaurant grades, zero waste!"
            ),
            "dietary_tag": "Pure Veg • Contains Dairy",
            "image_url": "https://images.unsplash.com/photo-1589301760014-d929f3979dbc?w=800&auto=format&fit=crop&q=80",
            "original_value": 350, "start_price": 175, "min_price": 100,
            "quantity": 4, "hours": 4,
        },
    ],
}


def main():
    for name, email, category, lat, lon in VENDORS:
        print(f"--- vendor {name}")
        reg = post("/auth/register/vendor", {
            "name": name, "email": email, "password": PASSWORD,
            "fssai_license": f"1002024{abs(hash(email)) % 10**8:08d}",
            "shop_category": category, "latitude": lat, "longitude": lon,
        })
        if reg is None:
            print("  register failed or already exists — trying login")
        login = post("/auth/login", {
            "email": email, "password": PASSWORD, "role": "vendor"
        })
        if not login or "access_token" not in login:
            # Never-registered vendors may have been seeded from a shell earlier
            # with a different password — try the known demo one before giving up.
            login = post("/auth/login", {
                "email": email, "password": "Bake123!", "role": "vendor"
            })
        if not login or "access_token" not in login:
            print("  login failed, skipping deals for this vendor")
            continue
        token = login["access_token"]

        for deal in DEALS.get(category, []):
            payload = dict(deal)
            hours = payload.pop("hours")
            payload["closing_time"] = (
                datetime.now(timezone.utc) + timedelta(hours=hours)
            ).strftime("%Y-%m-%dT%H:%M:%SZ")
            print(f"  listing '{deal['title']}'")
            post("/deals/create", payload, token=token)

    with urllib.request.urlopen(BASE + "/deals/active", timeout=10) as resp:
        deals = json.loads(resp.read())
    print(f"\nActive deals now: {len(deals)}")
    for d in deals:
        print(f"  - {d.get('vendor_name', d.get('vendor_id'))}: {d.get('title')[:50]}")


if __name__ == "__main__":
    main()
