from sqlalchemy import Column, Integer, String, Text, DateTime
from sqlalchemy.sql import func
from .database import Base


class Complaint(Base):
    __tablename__ = "complaints"

    id = Column(Integer, primary_key=True, index=True)

    # Section 1: Origin & Customer Details
    complaint_source = Column(String(255), default="")
    customer_name = Column(String(255), default="")

    # Section 2: Product & Batch Identification
    product_name = Column(String(255), default="")
    product_strength = Column(String(255), default="")
    batch_lot_number = Column(String(255), default="")
    manufacturing_date = Column(String(100), default="")
    expiry_date = Column(String(100), default="")
    affected_quantity = Column(String(255), default="")

    # Section 3: Facility & Material Impact
    originating_site_block = Column(String(255), default="")
    impacted_npm = Column(String(255), default="")

    # Section 4: Defect Analysis
    complaint_category = Column(String(255), default="")
    structured_defect_summary = Column(Text, default="")

    # AI Copilot Risk Assessment
    severity_suggested = Column(String(50), default="")
    suggested_next_action = Column(Text, default="")
    initial_risk_assessment = Column(Text, default="")
    capa_recommendation = Column(Text, default="")

    # Pending Triage -> Ready to Commit -> Committed
    status = Column(String(50), default="Pending Triage")

    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )
