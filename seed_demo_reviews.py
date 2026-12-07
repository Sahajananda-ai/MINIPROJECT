"""Seeds the demo shop pages with a handful of reviews each.

The storefront aggregates real rows from `vendor_reviews`; this script fills
that table for the seeded demo shops (Midnight Boulangerie, Cafe Mocha Lane,
Spice Court Tiffin House, Gupta Bakery) so the shop page shows live scores
instead of "no reviews yet". Run it once against the demo database:

    .venv/Scripts/python.exe seed_demo_reviews.py

It never touches real customers' reviews: rows are keyed by (vendor, student)
and skipped when that pair already exists.
"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

from sqlalchemy import func

from backend import models
from backend.database import SessionLocal

# (shop id, [ (stars, collection, quality, variety, quantity, comment, days ago) ])
REVIEWS: dict[int, list[tuple[float, float, float, float, float, str, int]]] = {
    16: [
        (5.0, 5.0, 5.0, 4.0, 5.0, "The bread was still warm. Easily the best box on my street.", 2),
        (4.5, 4.0, 5.0, 4.0, 4.5, "Two loaves, four pastries and a cinnamon roll for ₹110.", 9),
        (4.0, 4.0, 4.0, 3.5, 4.5, "Slightly later pickup than promised, but the box was generous.", 21),
    ],
    17: [
        (5.0, 5.0, 4.5, 4.5, 4.0, "Sandwich, brownie and a cold brew voucher. Staff were lovely.", 4),
        (4.5, 4.5, 4.5, 4.0, 4.0, "Perfect after-work rescue. Box was packed in front of me.", 12),
    ],
    18: [
        (4.5, 4.0, 5.0, 4.5, 5.0, "A full thali for the price of a coffee. Collected in two minutes.", 3),
        (4.0, 4.0, 4.0, 4.0, 4.5, "Great value, a bit spicy — worth it.", 17),
    ],
    19: [
        (5.0, 4.5, 5.0, 4.0, 5.0, "Fresh pav and cakes at closing. My weekly ritual now.", 6),
    ],
}


def _utc(days_ago: int) -> datetime:
    return datetime.now(timezone.utc) - timedelta(days=days_ago)


def main() -> None:
    db = SessionLocal()
    created = 0
    try:
        # Prefer named demo customers over the "Test …" accounts that older
        # smoke tests left behind, so the shop page reads like a real shop.
        candidates = db.query(models.Student).order_by(models.Student.id.asc()).all()
        students = [s for s in candidates if not (s.name or "").lower().startswith("test")] or candidates
        students = students[:4]
        if not students:
            print("No customers in the database — register one first, then re-run.")
            return

        for vendor_id, rows in REVIEWS.items():
            vendor = db.query(models.Vendor).filter(models.Vendor.id == vendor_id).first()
            if vendor is None:
                print(f"Skipping vendor {vendor_id}: not found")
                continue

            for index, (stars, collection, quality, variety, quantity, comment, days) in enumerate(rows):
                student = students[index % len(students)]
                exists = (
                    db.query(models.VendorReview)
                    .filter(
                        models.VendorReview.vendor_id == vendor_id,
                        models.VendorReview.student_id == student.id,
                    )
                    .first()
                )
                if exists:
                    continue
                db.add(
                    models.VendorReview(
                        vendor_id=vendor_id,
                        student_id=student.id,
                        stars=stars,
                        collection=collection,
                        quality=quality,
                        variety=variety,
                        quantity=quantity,
                        comment=comment,
                        created_at=_utc(days),
                    )
                )
                created += 1

            db.flush()
            average = (
                db.query(func.avg(models.VendorReview.stars))
                .filter(models.VendorReview.vendor_id == vendor_id)
                .scalar()
            )
            if average is not None:
                vendor.rating = round(float(average), 2)

        db.commit()
        print(f"Seeded {created} demo review(s).")
    finally:
        db.close()


if __name__ == "__main__":
    main()
