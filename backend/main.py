from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from contextlib import asynccontextmanager
import asyncio
from .routers import vendors, deals, students, auth, ai, payments, revenue, agent, favourites
from .database import engine, SessionLocal
from .services import decay_pricing
from . import models

from sqlalchemy import text

def init_database_and_migrations():
    """Initializes tables and ensures newly added columns exist in PostgreSQL."""
    try:
        models.Base.metadata.create_all(bind=engine)
        with engine.connect() as conn:
            migration_sqls = [
                # Deals: AI curation columns
                "ALTER TABLE deals ADD COLUMN IF NOT EXISTS title VARCHAR DEFAULT 'Surplus Mystery Box';",
                "ALTER TABLE deals ADD COLUMN IF NOT EXISTS description TEXT;",
                "ALTER TABLE deals ADD COLUMN IF NOT EXISTS dietary_tag VARCHAR DEFAULT 'Vegetarian';",
                "ALTER TABLE deals ADD COLUMN IF NOT EXISTS image_url VARCHAR;",
                # Auth columns
                "ALTER TABLE students ADD COLUMN IF NOT EXISTS password_hash VARCHAR;",
                "ALTER TABLE vendors ADD COLUMN IF NOT EXISTS email VARCHAR;",
                "ALTER TABLE vendors ADD COLUMN IF NOT EXISTS password_hash VARCHAR;",
                # Pickup codes are 4 digits and only need to be unique per store
                # while an order is live, so drop the old global uniqueness.
                "ALTER TABLE orders DROP CONSTRAINT IF EXISTS orders_pickup_code_key;",
                "DROP INDEX IF EXISTS ix_orders_pickup_code;",
                "CREATE INDEX IF NOT EXISTS ix_orders_pickup_code ON orders (pickup_code);",
                "CREATE UNIQUE INDEX IF NOT EXISTS ix_orders_vendor_live_pickup "
                "ON orders (vendor_id, pickup_code) WHERE status IN ('RESERVED', 'PAID');",
                # Idempotency key for order creation
                "ALTER TABLE orders ADD COLUMN IF NOT EXISTS client_request_id VARCHAR;",
                # Customer cancellations (full refund, stock released)
                "ALTER TABLE orders ADD COLUMN IF NOT EXISTS cancelled_at timestamptz;",
                # Razorpay references (only ever set after a signature check)
                "ALTER TABLE orders ADD COLUMN IF NOT EXISTS razorpay_order_id VARCHAR;",
                "ALTER TABLE orders ADD COLUMN IF NOT EXISTS razorpay_payment_id VARCHAR;",
                "CREATE UNIQUE INDEX IF NOT EXISTS ix_orders_razorpay_payment_id "
                "ON orders (razorpay_payment_id) WHERE razorpay_payment_id IS NOT NULL;",
                "CREATE UNIQUE INDEX IF NOT EXISTS ix_orders_client_request_id ON orders (client_request_id);",
                # Refund provenance: a gateway refund id only exists when money moved
                "ALTER TABLE orders ADD COLUMN IF NOT EXISTS refund_id VARCHAR;",
                "ALTER TABLE orders ADD COLUMN IF NOT EXISTS refund_amount DOUBLE PRECISION;",
                "ALTER TABLE orders ADD COLUMN IF NOT EXISTS refunded_at timestamptz;",
                # Idempotency: one live order per student per deal
                "CREATE UNIQUE INDEX IF NOT EXISTS ix_orders_live_deal_student ON orders (deal_id, student_id) "
                "WHERE status IN ('RESERVED', 'PAID');",
                # Timezone correctness: convert naive UTC timestamps to timestamptz
                "ALTER TABLE deals ALTER COLUMN closing_time TYPE timestamptz "
                "USING closing_time AT TIME ZONE 'UTC';",
                "ALTER TABLE deals ALTER COLUMN created_at TYPE timestamptz "
                "USING created_at AT TIME ZONE 'UTC';",
                "ALTER TABLE orders ALTER COLUMN reserved_at TYPE timestamptz "
                "USING reserved_at AT TIME ZONE 'UTC';",
                "ALTER TABLE orders ALTER COLUMN collected_at TYPE timestamptz "
                "USING collected_at AT TIME ZONE 'UTC';",
            ]
            for sql in migration_sqls:
                conn.execute(text(sql))
            conn.commit()
    except Exception as e:
        print(f"Database init notice: {e}")

    _normalise_legacy_pickup_codes()


def _normalise_legacy_pickup_codes():
    """Re-issues 4-digit codes for live orders created before that change.

    Old passes look like `SB-4F9K2XQ1`, which the vendor's 4-digit input can
    never submit — the customer would hold an unrelocatable box. Only live
    (RESERVED/PAID) orders are touched, and the new code is still unique among
    that vendor's live orders.
    """
    import re
    import secrets

    db = SessionLocal()
    try:
        live_orders = (
            db.query(models.Order)
            .filter(models.Order.status.in_(["RESERVED", "PAID"]))
            .all()
        )
        changed = 0
        for order in live_orders:
            if re.fullmatch(r"\d{4}", order.pickup_code or ""):
                continue
            for _ in range(200):
                candidate = f"{secrets.randbelow(9000) + 1000}"
                clash = (
                    db.query(models.Order.id)
                    .filter(
                        models.Order.vendor_id == order.vendor_id,
                        models.Order.pickup_code == candidate,
                        models.Order.status.in_(["RESERVED", "PAID"]),
                    )
                    .first()
                )
                if not clash:
                    order.pickup_code = candidate
                    changed += 1
                    break
        if changed:
            db.commit()
            print(f"Re-issued {changed} legacy pickup code(s) as 4 digits")
    except Exception as e:
        db.rollback()
        print(f"Pickup code normalisation notice: {e}")
    finally:
        db.close()

async def periodic_pricing_updater():
    """Background task to run decay pricing updates every 15 minutes."""
    while True:
        try:
            db = SessionLocal()
            print("--- Running Decay Pricing Update ---")
            decay_pricing.run_pricing_update_job(db)
            db.close()
        except Exception as e:
            print(f"Error in pricing job: {e}")
            
        # Wait 15 minutes (900 seconds) before running again
        await asyncio.sleep(900)

@asynccontextmanager
async def lifespan(app: FastAPI):
    # Initialize DB tables and migrations safely on startup
    init_database_and_migrations()
    # Start the background task when the app starts
    task = asyncio.create_task(periodic_pricing_updater())
    yield
    # Clean up when the app shuts down
    task.cancel()


app = FastAPI(
    title="Mystery Box API",
    description="Hyperlocal surplus food marketplace API",
    version="1.0.0",
    lifespan=lifespan,
)

# Configure CORS
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],  # In production, specify the exact domains
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Include our new API routers
app.include_router(vendors.router)
app.include_router(deals.router)
app.include_router(students.router)
app.include_router(auth.router)
app.include_router(payments.router)
app.include_router(ai.router)
app.include_router(revenue.router)
app.include_router(agent.router)
app.include_router(favourites.router)

@app.get("/")
def read_root():
    return {"message": "Welcome to the Mystery Box API!"}
