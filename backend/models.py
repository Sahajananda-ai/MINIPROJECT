from sqlalchemy import Column, Integer, String, Float, Boolean, DateTime, ForeignKey, Text, UniqueConstraint
from sqlalchemy.orm import relationship
from geoalchemy2 import Geometry
from datetime import datetime, timezone

from .database import Base

class Vendor(Base):
    __tablename__ = "vendors"

    id = Column(Integer, primary_key=True, index=True)
    name = Column(String, index=True)
    email = Column(String, unique=True, index=True, nullable=True)
    password_hash = Column(String, nullable=True)
    fssai_license = Column(String, unique=True, index=True)
    shop_category = Column(String)
    
    # We use PostGIS 'POINT' geometry to store exact GPS coordinates (Longitude, Latitude)
    # spatial_index=True makes spatial queries (like 'find users within 2km') extremely fast
    location = Column(Geometry(geometry_type='POINT', srid=4326))
    
    rating = Column(Float, default=5.0)
    is_suspended = Column(Boolean, default=False)

    # Relationship to deals
    deals = relationship("Deal", back_populates="vendor")

class Student(Base):
    __tablename__ = "students"

    id = Column(Integer, primary_key=True, index=True)
    name = Column(String)
    email = Column(String, unique=True, index=True)
    password_hash = Column(String, nullable=True)
    
    # Stores the student's last known location for geofencing notifications
    last_location = Column(Geometry(geometry_type='POINT', srid=4326))

class Deal(Base):
    __tablename__ = "deals"

    id = Column(Integer, primary_key=True, index=True)
    vendor_id = Column(Integer, ForeignKey("vendors.id"))
    
    title = Column(String, default="Surplus Mystery Box")
    description = Column(String, nullable=True)
    dietary_tag = Column(String, default="Vegetarian")
    image_url = Column(String, nullable=True)
    
    original_value = Column(Float)
    start_price = Column(Float)
    min_price = Column(Float)
    
    quantity = Column(Integer)
    closing_time = Column(DateTime(timezone=True))
    created_at = Column(DateTime(timezone=True), default=lambda: datetime.now(timezone.utc))
    
    is_active = Column(Boolean, default=True)

    vendor = relationship("Vendor", back_populates="deals")


class Order(Base):
    __tablename__ = "orders"

    id = Column(Integer, primary_key=True, index=True)
    deal_id = Column(Integer, ForeignKey("deals.id"), index=True)
    student_id = Column(Integer, ForeignKey("students.id"), index=True)
    vendor_id = Column(Integer, ForeignKey("vendors.id"), index=True)

    # Short 4-digit code, unique per vendor among live orders only
    # (see routers/deals.py::_new_pickup_code). Not globally unique.
    pickup_code = Column(String, index=True)
    status = Column(String, default="PAID")  # RESERVED, PAID, COLLECTED, CANCELLED
    paid_price = Column(Float)
    original_value = Column(Float)
    client_request_id = Column(String, unique=True, nullable=True, index=True)

    # Razorpay references. Set only after the gateway signature is verified, so
    # their presence is proof the payment was real. `razorpay_payment_id` is
    # unique because one captured payment may only ever fund one box.
    razorpay_order_id = Column(String, index=True, nullable=True)
    razorpay_payment_id = Column(String, unique=True, index=True, nullable=True)

    # Refunds. `refund_id` is Razorpay's rfnd_… only when the money really went
    # back; a demo order records the amount with no gateway id.
    refund_id = Column(String, index=True, nullable=True)
    refund_amount = Column(Float, nullable=True)
    refunded_at = Column(DateTime(timezone=True), nullable=True)

    reserved_at = Column(DateTime(timezone=True), default=lambda: datetime.now(timezone.utc))
    collected_at = Column(DateTime(timezone=True), nullable=True)
    # Set when the customer cancels a not-yet-collected box (full refund).
    # A cancelled order releases its stock and its 4-digit code.
    cancelled_at = Column(DateTime(timezone=True), nullable=True)

    deal = relationship("Deal", backref="orders")
    student = relationship("Student", backref="orders")
    vendor = relationship("Vendor", backref="orders")


class RevenueEntry(Base):
    """The money split for one box that was actually rescued.

    A row is written exactly once, when the vendor verifies the pickup. The
    unique `order_id` makes that idempotent: a retried verification can never
    book the commission twice. Nothing is booked for a paid-but-uncollected
    order, because a full refund is issued in that case.
    """

    __tablename__ = "revenue_entries"

    id = Column(Integer, primary_key=True, index=True)
    order_id = Column(Integer, ForeignKey("orders.id"), unique=True, index=True)
    vendor_id = Column(Integer, ForeignKey("vendors.id"), index=True)
    student_id = Column(Integer, ForeignKey("students.id"), index=True)
    deal_id = Column(Integer, ForeignKey("deals.id"), index=True)

    gross_amount = Column(Float, nullable=False)
    # Company cut for the platform, fixed at PLATFORM_SHARE_RATE of gross.
    platform_share_rate = Column(Float, nullable=False)
    platform_share = Column(Float, nullable=False)
    vendor_payout = Column(Float, nullable=False)
    status = Column(String, default="BOOKED")  # BOOKED, REVERSED
    booked_at = Column(DateTime(timezone=True), default=lambda: datetime.now(timezone.utc))
    reversed_at = Column(DateTime(timezone=True), nullable=True)

    order = relationship("Order", backref="revenue_entry")


class Favourite(Base):
    """A customer's saved shop.

    The heart sits on a listing but saves the *shop*, because a surplus
    marketplace replaces its boxes every day. The unique pair means a shop can
    only be saved once, so a double tap cannot duplicate it.
    """

    __tablename__ = "favourites"
    __table_args__ = (
        UniqueConstraint("student_id", "vendor_id", name="uq_favourite_student_vendor"),
    )

    id = Column(Integer, primary_key=True, index=True)
    student_id = Column(Integer, ForeignKey("students.id"), index=True, nullable=False)
    vendor_id = Column(Integer, ForeignKey("vendors.id"), index=True, nullable=False)
    created_at = Column(DateTime(timezone=True), default=lambda: datetime.now(timezone.utc))


class VendorReview(Base):
    """A customer's rating of one shop, with the four storefront sub-scores.

    The stars are the headline; `collection`, `quality`, `variety` and
    `quantity` are what the storefront breaks down. A review is written by a
    verified customer, so `student_id` is always set from the signed token.
    """

    __tablename__ = "vendor_reviews"

    id = Column(Integer, primary_key=True, index=True)
    vendor_id = Column(Integer, ForeignKey("vendors.id"), index=True, nullable=False)
    student_id = Column(Integer, ForeignKey("students.id"), index=True, nullable=False)
    order_id = Column(Integer, ForeignKey("orders.id"), index=True, nullable=True)

    stars = Column(Float, nullable=False)
    collection = Column(Float, nullable=True)
    quality = Column(Float, nullable=True)
    variety = Column(Float, nullable=True)
    quantity = Column(Float, nullable=True)

    comment = Column(Text, nullable=True)
    created_at = Column(DateTime(timezone=True), default=lambda: datetime.now(timezone.utc))


class AgentRun(Base):
    """One decision made by the rescue agent, with the full tool trace.

    The trace is the product: it lets a student (and an examiner) see exactly
    which listings were inspected, what the agent predicted and why it chose
    the box it chose.
    """

    __tablename__ = "agent_runs"

    id = Column(Integer, primary_key=True, index=True)
    student_id = Column(Integer, ForeignKey("students.id"), index=True)
    goal = Column(String, nullable=False)
    budget = Column(Float, nullable=True)
    decision = Column(String, default="NO_MATCH")
    deal_id = Column(Integer, ForeignKey("deals.id"), nullable=True)
    trace = Column(Text, nullable=False, default="[]")  # JSON array of steps
    summary = Column(Text, nullable=True)
    created_at = Column(DateTime(timezone=True), default=lambda: datetime.now(timezone.utc))


class AgentWatch(Base):
    """A standing goal the agent can re-run without the student retyping it."""

    __tablename__ = "agent_watchlist"

    id = Column(Integer, primary_key=True, index=True)
    student_id = Column(Integer, ForeignKey("students.id"), index=True)
    label = Column(String, nullable=False)
    max_budget = Column(Float, nullable=True)
    dietary = Column(String, nullable=True)
    max_walk_minutes = Column(Integer, default=12)
    auto_reserve = Column(Boolean, default=False)
    is_active = Column(Boolean, default=True)
    created_at = Column(DateTime(timezone=True), default=lambda: datetime.now(timezone.utc))
    last_run_at = Column(DateTime(timezone=True), nullable=True)
