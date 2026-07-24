from fastapi import APIRouter, Depends, HTTPException, UploadFile, File, Form
from sqlalchemy.orm import Session
from sqlalchemy import or_
from typing import Optional
from .. import models, schemas
from ..database import get_db
from ..agent import run_agent, FIELD_KEYS
from ..document_parser import extract_text_from_file

router = APIRouter(prefix="/api/chat", tags=["chat"])

# --- Completeness Checker -------------------------------------------------
ALL_CHECKED_FIELDS = {
    "complaint_source": "Complaint Source",
    "customer_name": "Customer Name",
    "product_name": "Product Name",
    "product_strength": "Product Strength/Grade",
    "batch_lot_number": "Batch/Lot Number",
    "manufacturing_date": "Manufacturing Date",
    "expiry_date": "Expiry Date",
    "affected_quantity": "Affected Quantity",
    "originating_site_block": "Originating Site/Block",
    "impacted_npm": "Impacted Non-Product Materials",
}


def get_missing_fields(complaint_dict: dict) -> list[str]:
    """Bonus feature: Complaint Completeness Checker.
    Deterministic (non-LLM) check so it's always reliable/consistent,
    rather than relying on a model call that could hallucinate."""
    return [
        label
        for field, label in ALL_CHECKED_FIELDS.items()
        if not complaint_dict.get(field)
    ]


def find_duplicates(db: Session, complaint: models.Complaint) -> list[schemas.DuplicateMatch]:
    """Bonus feature: Duplicate Complaint Detection.
    Flags other complaints sharing the same batch/lot number (strong signal),
    or the same product + complaint category (weaker signal)."""
    if not complaint.batch_lot_number and not complaint.product_name:
        return []

    query = db.query(models.Complaint).filter(models.Complaint.id != complaint.id)

    candidates = []
    if complaint.batch_lot_number:
        candidates += query.filter(
            models.Complaint.batch_lot_number == complaint.batch_lot_number
        ).all()

    if complaint.product_name and complaint.complaint_category:
        candidates += (
            db.query(models.Complaint)
            .filter(
                models.Complaint.id != complaint.id,
                models.Complaint.product_name == complaint.product_name,
                models.Complaint.complaint_category == complaint.complaint_category,
            )
            .all()
        )

    seen_ids = set()
    matches = []
    for c in candidates:
        if c.id in seen_ids:
            continue
        seen_ids.add(c.id)
        if complaint.batch_lot_number and c.batch_lot_number == complaint.batch_lot_number:
            reason = "Same Batch/Lot Number"
        else:
            reason = "Same Product & Complaint Category"
        matches.append(
            schemas.DuplicateMatch(
                id=c.id,
                product_name=c.product_name or "",
                batch_lot_number=c.batch_lot_number or "",
                customer_name=c.customer_name or "",
                status=c.status or "",
                match_reason=reason,
            )
        )
    return matches


def complaint_to_dict(c: models.Complaint) -> dict:
    return {k: getattr(c, k) or "" for k in FIELD_KEYS}


def determine_status(complaint_dict: dict) -> str:
    required = [
        "product_name",
        "batch_lot_number",
        "complaint_category",
        "structured_defect_summary",
    ]
    if all(complaint_dict.get(f) for f in required):
        return "Ready to Commit"
    return "Pending Triage"


def _run_and_persist(user_text: str, complaint_id: Optional[int], db: Session):
    complaint = None
    if complaint_id:
        complaint = (
            db.query(models.Complaint).filter(models.Complaint.id == complaint_id).first()
        )

    current_dict = complaint_to_dict(complaint) if complaint else {k: "" for k in FIELD_KEYS}

    result = run_agent(user_text, current_dict, [])

    updated = result["updated_complaint"]
    status = determine_status(updated)

    if complaint:
        for k, v in updated.items():
            setattr(complaint, k, v)
        complaint.status = status
        db.commit()
        db.refresh(complaint)
    else:
        complaint = models.Complaint(**updated, status=status)
        db.add(complaint)
        db.commit()
        db.refresh(complaint)

    missing = get_missing_fields(complaint_to_dict(complaint))
    duplicates = find_duplicates(db, complaint)

    return result, complaint, missing, duplicates


@router.post("/message", response_model=schemas.ChatResponse)
def chat_message(payload: schemas.ChatRequest, db: Session = Depends(get_db)):
    """
    Handles both:
      - Log Complaint Tool (no complaint_id yet, or empty form): natural language -> new complaint
      - Edit Complaint Tool (complaint_id provided): natural language correction -> partial update
    """
    result, complaint, missing, duplicates = _run_and_persist(
        payload.message, payload.complaint_id, db
    )

    return schemas.ChatResponse(
        reply=result["reply"],
        complaint=complaint,
        updated_fields=result.get("updated_fields", []),
        missing_fields=missing,
        duplicate_matches=duplicates,
    )


@router.post("/upload", response_model=schemas.ChatResponse)
async def chat_upload(
    file: UploadFile = File(...),
    complaint_id: Optional[int] = Form(None),
    db: Session = Depends(get_db),
):
    """Document Extraction Tool: PDF / DOCX / TXT / EML upload -> extract text -> run agent."""
    file_bytes = await file.read()

    if len(file_bytes) > 10 * 1024 * 1024:
        raise HTTPException(400, "File exceeds 10MB size limit.")

    try:
        text = extract_text_from_file(file.filename, file_bytes)
    except ValueError as e:
        raise HTTPException(400, str(e))

    if not text.strip():
        raise HTTPException(400, "Could not extract any text from the uploaded file.")

    result, complaint, missing, duplicates = _run_and_persist(text, complaint_id, db)

    return schemas.ChatResponse(
        reply=result["reply"],
        complaint=complaint,
        updated_fields=result.get("updated_fields", []),
        missing_fields=missing,
        duplicate_matches=duplicates,
    )
