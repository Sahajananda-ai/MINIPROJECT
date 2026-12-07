"""Curated shop-page copy for a partner storefront.

A SaveBite storefront has to tell a customer what kind of surplus a shop gives
away, how to collect it and what is in the packaging — without ever revealing
the contents of a mystery box. Vendor accounts do not type this in, so it is
derived from the shop category and kept in one place.

Everything here is presentation copy. The numbers on a storefront (rating,
boxes saved, live listings, prices) always come from the database.
"""

from __future__ import annotations

# One profile per shop category. `key` matches `vendors.shop_category`
# case-insensitively; unknown categories fall back to DEFAULT.
_PROFILES = {
    "bakery": {
        "headline": "Fresh from the oven, saved from the bin",
        "about": (
            "Everything on the shelf here was baked this morning. When the day "
            "winds down, the loaves, buns and pastries that are still perfectly "
            "good but will not sell tomorrow become a SaveBite box — same oven, "
            "same recipe, a fraction of the price."
        ),
        "good_to_know": [
            "Boxes are packed at closing time, so the bread is at its freshest.",
            "Most boxes hold a mix of breads and sweet bakes.",
            "Bring your own bag if you can — it keeps the pastries intact.",
        ],
        "packaging": [
            "Paper bags for breads, a small box for anything iced.",
            "Sealed at the counter right before handover.",
        ],
        "allergens": ["Gluten", "Milk", "Eggs", "May contain nuts"],
        "instructions": [
            "Walk in and show your 4-digit code at the counter.",
            "Staff pack the box in front of you — nothing is pre-packed.",
            "Please collect inside the pickup window; after that the food is discarded.",
        ],
    },
    "cafe": {
        "headline": "The last of the day, still made to order",
        "about": (
            "A neighbourhood cafe with a short menu and a fresh delivery every "
            "morning. What does not sell by the end of the day — sandwiches, "
            "cakes, salads — is boxed up for SaveBite instead of being thrown out."
        ),
        "good_to_know": [
            "Boxes are assembled from whatever did not sell that day.",
            "Hot drinks are not included; add one at the counter if you like.",
            "Boxes are ready a few minutes before closing.",
        ],
        "packaging": [
            "Compostable takeaway box with a sealed lid.",
            "Cutlery and napkins on request.",
        ],
        "allergens": ["Milk", "Gluten", "Eggs", "Soy"],
        "instructions": [
            "Show your 4-digit code at the till.",
            "The barista will confirm the dietary tag on your box.",
            "Collect within the window shown on your pass.",
        ],
    },
    "restaurant": {
        "headline": "A full plate of surplus, cooked today",
        "about": (
            "A kitchen that cooks fresh every service and would rather feed "
            "someone than bin the extra. The SaveBite box is a generous portion "
            "of what is left at the end of the day — the same food, plated to go."
        ),
        "good_to_know": [
            "Portions are generous; one box usually feeds one hungry person.",
            "Contents change daily with the kitchen's menu.",
            "Meals are packed hot, in sealed containers.",
        ],
        "packaging": [
            "Sealed meal container, leak-proof for the walk home.",
            "Includes a spoon and a napkin.",
        ],
        "allergens": ["Milk", "Gluten", "Mustard", "May contain nuts"],
        "instructions": [
            "Show your 4-digit code at the counter or the pickup desk.",
            "The kitchen packs your box while you wait — about two minutes.",
            "Ask for a lid if you are carrying it further than ten minutes.",
        ],
    },
    "grocery": {
        "headline": "Perfectly good food, past its shelf label",
        "about": (
            "Fruit and vegetables that are a day past their display date, or "
            "packs that lost their box in the storeroom. Nothing here is spoiled "
            "— it is just no longer sellable at full price, so it goes into a "
            "SaveBite bag instead."
        ),
        "good_to_know": [
            "Expect a mix of fruit, vegetables and pantry items.",
            "Bring a bag — produce goes straight from the crate.",
            "Eat or freeze fresh items within a couple of days.",
        ],
        "packaging": [
            "Reusable crate liner bag, tied at the counter.",
            "Delicate produce is wrapped separately.",
        ],
        "allergens": ["Check individual item labels"],
        "instructions": [
            "Show your 4-digit code at the billing counter.",
            "Staff pick the bag from the day's surplus crate.",
            "Weigh your bag at the counter if you want to know what you saved.",
        ],
    },
}

_DEFAULT = {
    "headline": "Local surplus, rescued daily",
    "about": (
        "A neighbourhood kitchen that would rather see good food eaten than "
        "thrown away. Its SaveBite box is a surprise selection of what is left "
        "at the end of the day, packed fresh for collection."
    ),
    "good_to_know": [
        "Boxes are packed at the end of the day from that day's surplus.",
        "The contents are a surprise — the shop decides what goes in.",
        "Collect inside the window shown on your pass.",
    ],
    "packaging": ["Sealed takeaway packaging, handed over at the counter."],
    "allergens": ["Ask the shop about specific allergies"],
    "instructions": [
        "Show your 4-digit code at the counter.",
        "Staff hand over the box packed for you.",
        "Collect within the pickup window.",
    ],
}


def profile_for(shop_category: str | None) -> dict:
    """Returns the storefront copy for a shop category (never fails)."""
    key = (shop_category or "").strip().lower()
    for name, profile in _PROFILES.items():
        if name in key or key in name:
            return profile
    if "sweet" in key or "dessert" in key or "cake" in key:
        return _PROFILES["bakery"]
    if "coffee" in key or "tea" in key:
        return _PROFILES["cafe"]
    if "meal" in key or "tiffin" in key or "food" in key:
        return _PROFILES["restaurant"]
    if "fruit" in key or "veg" in key or "mart" in key or "store" in key:
        return _PROFILES["grocery"]
    return _DEFAULT
