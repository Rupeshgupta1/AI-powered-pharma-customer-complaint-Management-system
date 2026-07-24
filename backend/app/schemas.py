from pydantic import BaseModel
from typing import Optional, List
from datetime import datetime


class ComplaintBase(BaseModel):
    complaint_source: Optional[str] = ""
    customer_name: Optional[str] = ""
    product_name: Optional[str] = ""
    product_strength: Optional[str] = ""
    batch_lot_number: Optional[str] = ""
    manufacturing_date: Optional[str] = ""
    expiry_date: Optional[str] = ""
    affected_quantity: Optional[str] = ""
    originating_site_block: Optional[str] = ""
    impacted_npm: Optional[str] = ""
    complaint_category: Optional[str] = ""
    structured_defect_summary: Optional[str] = ""
    severity_suggested: Optional[str] = ""
    suggested_next_action: Optional[str] = ""
    initial_risk_assessment: Optional[str] = ""
    capa_recommendation: Optional[str] = ""
    status: Optional[str] = "Pending Triage"


class ComplaintCreate(ComplaintBase):
    pass


class ComplaintUpdate(ComplaintBase):
    pass


class ComplaintOut(ComplaintBase):
    id: int
    created_at: datetime
    updated_at: datetime

    class Config:
        from_attributes = True


class ChatMessage(BaseModel):
    role: str  # "user" | "assistant"
    content: str


class ChatRequest(BaseModel):
    message: str
    complaint_id: Optional[int] = None
    conversation_history: Optional[List[ChatMessage]] = []


class DuplicateMatch(BaseModel):
    id: int
    product_name: str
    batch_lot_number: str
    customer_name: str
    status: str
    match_reason: str


class ChatResponse(BaseModel):
    reply: str
    complaint: ComplaintOut
    updated_fields: List[str] = []
    missing_fields: List[str] = []
    duplicate_matches: List[DuplicateMatch] = []
