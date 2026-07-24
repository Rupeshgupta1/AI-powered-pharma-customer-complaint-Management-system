#!/bin/bash
set -e
echo "Updating AIVOA project with bonus features (CAPA, Completeness Checker, Duplicate Detection)..."

# Remove old DB so the new capa_recommendation column gets created fresh
rm -f backend/aivoa.db
echo "Removed old aivoa.db (will be recreated automatically on next backend start)"

mkdir -p "$(dirname "backend/app/models.py")"
cat > "backend/app/models.py" << 'AIVOA_FILE_EOF'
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
AIVOA_FILE_EOF
echo "Updated: backend/app/models.py"

mkdir -p "$(dirname "backend/app/schemas.py")"
cat > "backend/app/schemas.py" << 'AIVOA_FILE_EOF'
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
AIVOA_FILE_EOF
echo "Updated: backend/app/schemas.py"

mkdir -p "$(dirname "backend/app/agent.py")"
cat > "backend/app/agent.py" << 'AIVOA_FILE_EOF'
import os
import json
from typing import TypedDict, List, Optional
from langchain_groq import ChatGroq
from langgraph.graph import StateGraph, END

# NOTE ON MODEL CHOICE:
# The assignment brief specifies "gemma2-9b-it" (and llama-3.3-70b-versatile for
# context). Both were deprecated by Groq (gemma2-9b-it on Aug 8 2025, and
# llama-3.3-70b-versatile on Jun 17 2026) before this assessment was attempted.
# We use openai/gpt-oss-20b, Groq's current recommended replacement, so the
# application actually works. See README for details.
GROQ_MODEL = os.getenv("GROQ_MODEL", "openai/gpt-oss-20b")

FIELD_KEYS = [
    "complaint_source",
    "customer_name",
    "product_name",
    "product_strength",
    "batch_lot_number",
    "manufacturing_date",
    "expiry_date",
    "affected_quantity",
    "originating_site_block",
    "impacted_npm",
    "complaint_category",
    "structured_defect_summary",
]

FIELD_LABELS = {
    "complaint_source": "Complaint Source",
    "customer_name": "Customer Name",
    "product_name": "Product Name",
    "product_strength": "Product Strength",
    "batch_lot_number": "Batch / Lot Number",
    "manufacturing_date": "Manufacturing Date",
    "expiry_date": "Expiry Date",
    "affected_quantity": "Affected Quantity",
    "originating_site_block": "Originating Site Block",
    "impacted_npm": "Impacted Non-Product Materials (NPM)",
    "complaint_category": "Complaint Category",
    "structured_defect_summary": "Structured Defect Summary",
}


def get_llm(temperature: float = 0.2, json_mode: bool = False) -> ChatGroq:
    kwargs = {}
    if json_mode:
        kwargs["model_kwargs"] = {"response_format": {"type": "json_object"}}
    return ChatGroq(
        model=GROQ_MODEL,
        temperature=temperature,
        api_key=os.getenv("GROQ_API_KEY"),
        **kwargs,
    )


class AgentState(TypedDict):
    user_input: str
    current_complaint: dict
    conversation_history: List[dict]
    intent: str
    updated_complaint: dict
    updated_fields: List[str]
    reply: str


def _safe_json_parse(raw: str, fallback: dict) -> dict:
    try:
        cleaned = raw.strip()
        if cleaned.startswith("```"):
            cleaned = cleaned.strip("`")
            if cleaned.lower().startswith("json"):
                cleaned = cleaned[4:]
        return json.loads(cleaned)
    except Exception:
        return fallback


# ---------------------------------------------------------------------------
# Node 1: Intent classification
# ---------------------------------------------------------------------------
def classify_intent_node(state: AgentState) -> AgentState:
    has_data = any(state["current_complaint"].get(k) for k in FIELD_KEYS)
    llm = get_llm(temperature=0, json_mode=True)
    prompt = f"""You are an intent classifier for a pharmaceutical QMS complaint intake copilot.

Current complaint form already has data filled in: {has_data}

User message: \"\"\"{state['user_input']}\"\"\"

Classify the intent into exactly one of:
- "NEW_COMPLAINT": user is describing a new complaint, pasting an email, or the message is extracted document text containing complaint details.
- "EDIT_COMPLAINT": user is correcting or adding specific details to a complaint already being processed (e.g. "sorry the batch number is X", "actually it's 50kg").
- "GENERAL_QUESTION": user is asking a question that should not add/change complaint data (e.g. "what does NPM mean?").

Respond ONLY with JSON: {{"intent": "NEW_COMPLAINT"}} (or EDIT_COMPLAINT / GENERAL_QUESTION)."""
    result = llm.invoke(prompt)
    parsed = _safe_json_parse(result.content, {"intent": "NEW_COMPLAINT"})
    intent = parsed.get("intent", "NEW_COMPLAINT")

    if not has_data and intent == "EDIT_COMPLAINT":
        intent = "NEW_COMPLAINT"

    state["intent"] = intent
    return state


# ---------------------------------------------------------------------------
# Node 2: Field extraction / merge (handles NEW_COMPLAINT and EDIT_COMPLAINT)
# ---------------------------------------------------------------------------
EXTRACTION_SYSTEM = """You are an AI intake assistant for a pharmaceutical manufacturing Quality Management System (QMS), handling Customer Complaints for API (Active Pharmaceutical Ingredient) and FDF (Finished Dosage Form) products.

You are given:
1. CURRENT_COMPLAINT: JSON with the current state of the complaint form (fields may be empty strings).
2. USER_MESSAGE: a new message - could be a full complaint description, a pasted email, extracted document text, or a short correction/addition.

Produce an UPDATED_COMPLAINT JSON with exactly these fields:
- complaint_source: who reported it (e.g. "Pharmacy", "Hospital", "Distributor", "Patient")
- customer_name: name of the reporting customer/organization
- product_name: product name (include API/FDF designation if mentioned)
- product_strength: strength or grade (e.g. "500 mg", "IP/BP")
- batch_lot_number: batch or lot number
- manufacturing_date: manufacturing date as stated
- expiry_date: expiry date as stated
- affected_quantity: quantity affected, INCLUDING units (e.g. "48 capsules", "50 kg in 2 HDPE drums")
- originating_site_block: manufacturing site/block if mentioned or reasonably inferable, else ""
- impacted_npm: impacted non-product materials, e.g. "Primary packaging", "Secondary packaging", else ""
- complaint_category: a short formal QMS category, e.g. "Product Defect - Discoloration", "Product Defect - Contamination", "Packaging Defect", "Adverse Event"
- structured_defect_summary: a formal, well-written 1-3 sentence QMS-style summary synthesizing all known complaint facts, the way a QA analyst would record it.

RULES:
- If USER_MESSAGE is a full new complaint, extract everything you can from it.
- If USER_MESSAGE is a small correction/addition to an existing complaint, KEEP all existing CURRENT_COMPLAINT values EXACTLY as-is, and ONLY change the fields being explicitly corrected/added. Do not touch unrelated fields.
- Never invent data that isn't mentioned or reasonably inferable. Leave a field "" if unknown.
- Regenerate structured_defect_summary whenever relevant facts changed, so it stays consistent.
- Respond ONLY with a valid JSON object with exactly these 12 keys. No markdown, no commentary."""


def extract_fields_node(state: AgentState) -> AgentState:
    llm = get_llm(temperature=0.2, json_mode=True)
    prompt = f"""{EXTRACTION_SYSTEM}

CURRENT_COMPLAINT:
{json.dumps(state['current_complaint'], indent=2)}

USER_MESSAGE:
\"\"\"{state['user_input']}\"\"\"

Respond with UPDATED_COMPLAINT JSON only."""
    result = llm.invoke(prompt)
    updated = _safe_json_parse(result.content, state["current_complaint"])

    merged = dict(state["current_complaint"])
    changed_fields = []
    for k in FIELD_KEYS:
        new_val = updated.get(k, merged.get(k, ""))
        if (new_val or "") != (merged.get(k, "") or ""):
            changed_fields.append(k)
        merged[k] = new_val or ""

    state["updated_complaint"] = merged
    state["updated_fields"] = changed_fields
    return state


# ---------------------------------------------------------------------------
# Node 3: AI Copilot Risk Assessment
# ---------------------------------------------------------------------------
RISK_SYSTEM = """You are the AI Copilot Risk Assessment engine inside a pharmaceutical QMS Customer Complaint module.

Given the complaint data below, produce a risk assessment as JSON with exactly these keys:
- severity_suggested: one of "Critical", "Major", "Minor"
- suggested_next_action: a short, actionable QA next step (e.g. "Route to QA Investigation & Issue Replacement", "Log for Trend Monitoring, No Immediate Action")
- initial_risk_assessment: 1-2 sentence plausible root-cause hypothesis and risk rationale, written the way a QA reviewer would (e.g. "Potential moisture ingress or primary packaging seal failure leading to capsule discoloration. Requires batch retention sample review.")
- capa_recommendation: 1-2 sentence suggested Corrective and Preventive Action (CAPA), e.g. "Corrective: Quarantine and re-inspect remaining batch stock. Preventive: Review primary packaging seal integrity checks at the affected manufacturing stage."

Consider severity based on: patient safety impact, whether it involves a sterile/injectable vs oral solid product, whether contamination/mix-up is involved (higher severity) vs a cosmetic/labeling issue (lower severity).

Respond ONLY with valid JSON, no markdown, no commentary."""


def risk_assessment_node(state: AgentState) -> AgentState:
    complaint = state["updated_complaint"]
    llm = get_llm(temperature=0.3, json_mode=True)
    prompt = f"""{RISK_SYSTEM}

COMPLAINT DATA:
{json.dumps(complaint, indent=2)}"""
    result = llm.invoke(prompt)
    fallback = {
        "severity_suggested": "Major",
        "suggested_next_action": "Route to QA Investigation",
        "initial_risk_assessment": "Automated risk assessment unavailable; manual QA review required.",
        "capa_recommendation": "Manual CAPA review required.",
    }
    risk = _safe_json_parse(result.content, fallback)

    state["updated_complaint"]["severity_suggested"] = risk.get(
        "severity_suggested", fallback["severity_suggested"]
    )
    state["updated_complaint"]["suggested_next_action"] = risk.get(
        "suggested_next_action", fallback["suggested_next_action"]
    )
    state["updated_complaint"]["initial_risk_assessment"] = risk.get(
        "initial_risk_assessment", fallback["initial_risk_assessment"]
    )
    state["updated_complaint"]["capa_recommendation"] = risk.get(
        "capa_recommendation", fallback["capa_recommendation"]
    )
    return state


# ---------------------------------------------------------------------------
# Node 4: Natural language reply generation
# ---------------------------------------------------------------------------
def generate_reply_node(state: AgentState) -> AgentState:
    llm = get_llm(temperature=0.4)
    intent = state["intent"]

    if intent == "EDIT_COMPLAINT":
        changed = [FIELD_LABELS.get(f, f) for f in state["updated_fields"]]
        changed_values = {
            f: state["updated_complaint"].get(f) for f in state["updated_fields"]
        }
        prompt = f"""Write a short (1-2 sentence) friendly confirmation message as the AIVOA Copilot.
Tell the user you updated these fields: {', '.join(changed) if changed else 'the complaint'}.
New values: {json.dumps(changed_values)}.
Keep it concise and professional, similar in style to:
"Got it. I have updated the Batch / Lot Number to 'BMX240602' and the Affected Quantity to '48 capsules' in the form." """
    else:
        prompt = """Write a short (2-3 sentence) friendly confirmation message as the AIVOA Copilot.
Tell the user the complaint was parsed successfully, that you extracted the product details, mapped the batch information, and generated an initial risk assessment.
Do not repeat every field value verbatim - keep it natural and concise, similar in tone to:
"Complaint parsed successfully. I've extracted the product details, mapped the batch information, and generated an initial risk assessment for the discolored capsules." """

    result = llm.invoke(prompt)
    state["reply"] = result.content.strip()
    return state


# ---------------------------------------------------------------------------
# Node 5 (branch): General question answering (no form mutation)
# ---------------------------------------------------------------------------
def general_question_node(state: AgentState) -> AgentState:
    llm = get_llm(temperature=0.3)
    prompt = f"""You are the AIVOA Copilot, an AI assistant inside a pharmaceutical QMS Customer Complaint module.
Answer the user's question helpfully and concisely, using the current complaint context if relevant.

Current complaint data:
{json.dumps(state['current_complaint'], indent=2)}

User question: {state['user_input']}"""
    result = llm.invoke(prompt)
    state["reply"] = result.content.strip()
    state["updated_complaint"] = state["current_complaint"]
    state["updated_fields"] = []
    return state


def route_after_intent(state: AgentState) -> str:
    if state["intent"] == "GENERAL_QUESTION":
        return "general_question"
    return "extract_fields"


def build_agent_graph():
    graph = StateGraph(AgentState)
    graph.add_node("classify_intent", classify_intent_node)
    graph.add_node("extract_fields", extract_fields_node)
    graph.add_node("risk_assessment", risk_assessment_node)
    graph.add_node("generate_reply", generate_reply_node)
    graph.add_node("general_question", general_question_node)

    graph.set_entry_point("classify_intent")
    graph.add_conditional_edges(
        "classify_intent",
        route_after_intent,
        {
            "extract_fields": "extract_fields",
            "general_question": "general_question",
        },
    )
    graph.add_edge("extract_fields", "risk_assessment")
    graph.add_edge("risk_assessment", "generate_reply")
    graph.add_edge("generate_reply", END)
    graph.add_edge("general_question", END)

    return graph.compile()


agent_graph = build_agent_graph()


def run_agent(
    user_input: str,
    current_complaint: Optional[dict] = None,
    conversation_history: Optional[list] = None,
) -> dict:
    initial_state: AgentState = {
        "user_input": user_input,
        "current_complaint": current_complaint or {k: "" for k in FIELD_KEYS},
        "conversation_history": conversation_history or [],
        "intent": "",
        "updated_complaint": {},
        "updated_fields": [],
        "reply": "",
    }
    return agent_graph.invoke(initial_state)
AIVOA_FILE_EOF
echo "Updated: backend/app/agent.py"

mkdir -p "$(dirname "backend/app/routers/chat.py")"
cat > "backend/app/routers/chat.py" << 'AIVOA_FILE_EOF'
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
AIVOA_FILE_EOF
echo "Updated: backend/app/routers/chat.py"

mkdir -p "$(dirname "frontend/src/store/complaintSlice.js")"
cat > "frontend/src/store/complaintSlice.js" << 'AIVOA_FILE_EOF'
import { createSlice } from "@reduxjs/toolkit";

export const emptyComplaint = {
  id: null,
  complaint_source: "",
  customer_name: "",
  product_name: "",
  product_strength: "",
  batch_lot_number: "",
  manufacturing_date: "",
  expiry_date: "",
  affected_quantity: "",
  originating_site_block: "",
  impacted_npm: "",
  complaint_category: "",
  structured_defect_summary: "",
  severity_suggested: "",
  suggested_next_action: "",
  initial_risk_assessment: "",
  capa_recommendation: "",
  status: "Pending Triage",
};

const initialState = {
  complaint: { ...emptyComplaint },
  messages: [
    {
      role: "assistant",
      content:
        "Ready to process new complaints. You can paste the raw email from the customer, or upload a PDF of the complaint report. I will extract the data and run the initial risk assessment.",
    },
  ],
  recentlyUpdatedFields: [],
  isProcessing: false,
  extractionProgress: 0,
  missingFields: [],
  duplicateMatches: [],
};

const complaintSlice = createSlice({
  name: "complaint",
  initialState,
  reducers: {
    setProcessing(state, action) {
      state.isProcessing = action.payload;
    },
    setExtractionProgress(state, action) {
      state.extractionProgress = action.payload;
    },
    addUserMessage(state, action) {
      state.messages.push({ role: "user", content: action.payload });
    },
    applyAgentResult(state, action) {
      const { complaint, reply, updated_fields, missing_fields, duplicate_matches } =
        action.payload;
      state.complaint = { ...state.complaint, ...complaint };
      state.messages.push({ role: "assistant", content: reply });
      state.recentlyUpdatedFields = updated_fields || [];
      state.missingFields = missing_fields || [];
      state.duplicateMatches = duplicate_matches || [];
      state.isProcessing = false;
      state.extractionProgress = 0;
    },
    addErrorMessage(state, action) {
      state.messages.push({
        role: "assistant",
        content: action.payload || "Something went wrong. Please try again.",
        isError: true,
      });
      state.isProcessing = false;
      state.extractionProgress = 0;
    },
    resetForm(state) {
      state.complaint = { ...emptyComplaint };
      state.recentlyUpdatedFields = [];
      state.missingFields = [];
      state.duplicateMatches = [];
      state.messages = [...initialState.messages];
    },
    manualFieldEdit(state, action) {
      const { field, value } = action.payload;
      state.complaint[field] = value;
    },
  },
});

export const {
  setProcessing,
  setExtractionProgress,
  addUserMessage,
  applyAgentResult,
  addErrorMessage,
  resetForm,
  manualFieldEdit,
} = complaintSlice.actions;

export default complaintSlice.reducer;
AIVOA_FILE_EOF
echo "Updated: frontend/src/store/complaintSlice.js"

mkdir -p "$(dirname "frontend/src/components/ComplaintForm.jsx")"
cat > "frontend/src/components/ComplaintForm.jsx" << 'AIVOA_FILE_EOF'
import { useDispatch, useSelector } from "react-redux";
import { useEffect, useState } from "react";
import { ShieldCheck, RotateCcw, CheckCircle2, AlertTriangle, Copy } from "lucide-react";
import { manualFieldEdit, resetForm } from "../store/complaintSlice";
import { commitComplaint } from "../api/client";

const STATUS_CLASS = {
  "Pending Triage": "status-badge--pending",
  "Ready to Commit": "status-badge--ready",
  Committed: "status-badge--committed",
};

function Field({ id, label, complaint, recentlyUpdated, onChange, placeholder, textarea, full }) {
  const value = complaint[id] || "";
  const flashed = recentlyUpdated.includes(id);
  const Tag = textarea ? "textarea" : "input";

  return (
    <div className={`form-field ${full ? "form-field--full" : ""}`}>
      <label htmlFor={id}>{label}</label>
      <Tag
        id={id}
        key={flashed ? `${id}-flash` : id}
        className={flashed ? "field-flash" : ""}
        value={value}
        placeholder={placeholder || "Awaiting AI extraction..."}
        onChange={(e) => onChange(id, e.target.value)}
      />
    </div>
  );
}

export default function ComplaintForm() {
  const dispatch = useDispatch();
  const { complaint, recentlyUpdatedFields, missingFields, duplicateMatches } = useSelector(
    (s) => s.complaint
  );
  const [committing, setCommitting] = useState(false);

  const handleChange = (field, value) => {
    dispatch(manualFieldEdit({ field, value }));
  };

  const handleReset = () => {
    if (window.confirm("Reset the form? This will clear the current complaint draft.")) {
      dispatch(resetForm());
    }
  };

  const handleCommit = async () => {
    if (!complaint.id) return;
    setCommitting(true);
    try {
      await commitComplaint(complaint.id);
      dispatch(manualFieldEdit({ field: "status", value: "Committed" }));
    } catch (e) {
      alert("Failed to commit complaint. Is the backend running?");
    } finally {
      setCommitting(false);
    }
  };

  const canCommit =
    complaint.status === "Ready to Commit" && !committing && complaint.id;

  return (
    <section className="panel">
      <div className="form-panel__header">
        <div>
          <h1 className="form-panel__title">Log Customer Complaint</h1>
          <p className="form-panel__subtitle">API &amp; FDF Quality Assurance Module</p>
        </div>
        <span className={`status-badge ${STATUS_CLASS[complaint.status] || "status-badge--pending"}`}>
          {complaint.status}
        </span>
      </div>

      <div className="form-panel__body">
        {duplicateMatches.length > 0 && (
          <div className="alert-banner alert-banner--danger">
            <Copy size={15} />
            <div>
              <strong>Possible duplicate complaint{duplicateMatches.length > 1 ? "s" : ""} detected.</strong>{" "}
              {duplicateMatches.map((d, i) => (
                <span key={d.id}>
                  {i > 0 && ", "}
                  #{d.id} ({d.match_reason})
                </span>
              ))}
              . Please verify before committing.
            </div>
          </div>
        )}

        {missingFields.length > 0 && complaint.product_name && (
          <div className="alert-banner alert-banner--warning">
            <AlertTriangle size={15} />
            <div>
              <strong>Completeness check:</strong> missing {missingFields.join(", ")}.
            </div>
          </div>
        )}

        <div className="form-section">
          <div className="form-section__label">1. Origin &amp; Customer Details</div>
          <div className="form-grid">
            <Field id="complaint_source" label="Complaint Source" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="customer_name" label="Customer Name" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
          </div>
        </div>

        <div className="form-section">
          <div className="form-section__label">2. Product &amp; Batch Identification</div>
          <div className="form-grid">
            <Field id="product_name" label="Product Name (API/FDF)" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="product_strength" label="Product Strength / Grade" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="batch_lot_number" label="Batch / Lot Number" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="affected_quantity" label="Affected Quantity" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="manufacturing_date" label="Manufacturing Date" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="expiry_date" label="Expiry Date" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
          </div>
        </div>

        <div className="form-section">
          <div className="form-section__label">3. Facility &amp; Material Impact</div>
          <div className="form-grid">
            <Field id="originating_site_block" label="Originating Site / Block" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} placeholder="Awaiting AI classification..." />
            <Field id="impacted_npm" label="Impacted Non-Product Materials (NPM)" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} placeholder="e.g., Primary packaging..." />
          </div>
        </div>

        <div className="form-section">
          <div className="form-section__label">4. Defect Analysis</div>
          <div className="form-grid" style={{ marginBottom: 14 }}>
            <Field id="complaint_category" label="Complaint Category" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} full />
          </div>
          <div className="form-grid">
            <Field
              id="structured_defect_summary"
              label="Structured Defect Summary"
              complaint={complaint}
              recentlyUpdated={recentlyUpdatedFields}
              onChange={handleChange}
              placeholder="AI will synthesize the complaint into a formal QMS description..."
              textarea
              full
            />
          </div>

          <div className="risk-box" style={{ marginTop: 18 }}>
            <div className="risk-box__heading">
              <ShieldCheck size={15} /> AI Copilot Risk Assessment
            </div>
            <div className="form-grid">
              <Field id="severity_suggested" label="Severity (Suggested)" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
              <Field id="suggested_next_action" label="Suggested Next Action" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            </div>
            <div className="form-grid">
              <Field
                id="initial_risk_assessment"
                label="Initial Risk Assessment"
                complaint={complaint}
                recentlyUpdated={recentlyUpdatedFields}
                onChange={handleChange}
                textarea
                full
              />
            </div>
            <div className="form-grid">
              <Field
                id="capa_recommendation"
                label="CAPA Recommendation"
                complaint={complaint}
                recentlyUpdated={recentlyUpdatedFields}
                onChange={handleChange}
                placeholder="Awaiting AI extraction..."
                textarea
                full
              />
            </div>
          </div>
        </div>
      </div>

      <div className="form-panel__footer">
        <button className="btn btn--ghost" onClick={handleReset}>
          <RotateCcw size={14} /> Reset Form
        </button>
        <button className="btn btn--primary" onClick={handleCommit} disabled={!canCommit}>
          <CheckCircle2 size={14} />
          {complaint.status === "Committed" ? "Committed" : committing ? "Committing..." : "Commit to QMS Ledger"}
        </button>
      </div>
    </section>
  );
}
AIVOA_FILE_EOF
echo "Updated: frontend/src/components/ComplaintForm.jsx"

mkdir -p "$(dirname "frontend/src/index.css")"
cat > "frontend/src/index.css" << 'AIVOA_FILE_EOF'
:root {
  --color-bg: #f6f7fb;
  --color-surface: #ffffff;
  --color-border: #e4e7ee;
  --color-text: #1a1d29;
  --color-text-muted: #6b7280;
  --color-text-faint: #9ca3af;
  --color-primary: #6d28d9;
  --color-primary-light: #f3edff;
  --color-primary-hover: #5b21b6;
  --color-success-bg: #ecfdf5;
  --color-success-text: #059669;
  --color-warning-bg: #fffbeb;
  --color-warning-text: #b45309;
  --color-info-bg: #eff6ff;
  --color-danger-text: #dc2626;
  --radius-sm: 8px;
  --radius-md: 12px;
  --radius-lg: 16px;
  --shadow-sm: 0 1px 2px rgba(16, 24, 40, 0.05);
  --shadow-md: 0 4px 16px rgba(16, 24, 40, 0.08);
}

* {
  box-sizing: border-box;
}

html,
body,
#root {
  height: 100%;
}

body {
  margin: 0;
  font-family: "Inter", -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
  background: var(--color-bg);
  color: var(--color-text);
  -webkit-font-smoothing: antialiased;
}

input,
textarea,
select,
button {
  font-family: inherit;
}

::selection {
  background: var(--color-primary-light);
}

.app-shell {
  min-height: 100vh;
  display: flex;
  flex-direction: column;
}

.app-header {
  padding: 18px 32px;
  border-bottom: 1px solid var(--color-border);
  background: var(--color-surface);
  display: flex;
  align-items: center;
  gap: 12px;
}

.app-header__logo {
  width: 34px;
  height: 34px;
  border-radius: 9px;
  background: linear-gradient(135deg, #7c3aed, #4f46e5);
  display: flex;
  align-items: center;
  justify-content: center;
  color: white;
  font-weight: 700;
  font-size: 14px;
}

.app-header__title {
  font-weight: 700;
  font-size: 15px;
  letter-spacing: -0.01em;
}

.app-header__subtitle {
  font-size: 12px;
  color: var(--color-text-muted);
}

.app-main {
  flex: 1;
  display: grid;
  grid-template-columns: 1.15fr 0.85fr;
  gap: 20px;
  padding: 24px 32px 40px;
  max-width: 1400px;
  margin: 0 auto;
  width: 100%;
}

@media (max-width: 980px) {
  .app-main {
    grid-template-columns: 1fr;
  }
}

.panel {
  background: var(--color-surface);
  border: 1px solid var(--color-border);
  border-radius: var(--radius-lg);
  box-shadow: var(--shadow-sm);
  display: flex;
  flex-direction: column;
  overflow: hidden;
}

.form-panel__header {
  padding: 22px 26px 18px;
  border-bottom: 1px solid var(--color-border);
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
}

.form-panel__title {
  font-size: 19px;
  font-weight: 700;
  letter-spacing: -0.015em;
  margin: 0 0 4px;
}

.form-panel__subtitle {
  font-size: 12.5px;
  color: var(--color-text-muted);
  margin: 0;
}

.status-badge {
  font-size: 11.5px;
  font-weight: 600;
  padding: 5px 11px;
  border-radius: 999px;
  white-space: nowrap;
  display: inline-flex;
  align-items: center;
  gap: 6px;
}

.status-badge::before {
  content: "";
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: currentColor;
}

.status-badge--pending {
  background: var(--color-warning-bg);
  color: var(--color-warning-text);
}

.status-badge--ready {
  background: var(--color-success-bg);
  color: var(--color-success-text);
}

.status-badge--committed {
  background: var(--color-primary-light);
  color: var(--color-primary);
}

.form-panel__body {
  padding: 20px 26px 26px;
  overflow-y: auto;
  flex: 1;
}

.alert-banner {
  display: flex;
  align-items: flex-start;
  gap: 9px;
  padding: 11px 14px;
  border-radius: var(--radius-sm);
  font-size: 12.5px;
  line-height: 1.5;
  margin-bottom: 16px;
}

.alert-banner strong {
  font-weight: 700;
}

.alert-banner--warning {
  background: var(--color-warning-bg);
  color: #92400e;
  border: 1px solid #fde3a7;
}

.alert-banner--danger {
  background: #fef2f2;
  color: #991b1b;
  border: 1px solid #fecaca;
}

.form-section {
  margin-bottom: 22px;
}

.form-section__label {
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 0.06em;
  color: var(--color-text-faint);
  text-transform: uppercase;
  margin-bottom: 12px;
}

.form-grid {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 14px;
}

.form-field {
  display: flex;
  flex-direction: column;
  gap: 6px;
}

.form-field--full {
  grid-column: 1 / -1;
}

.form-field label {
  font-size: 12.5px;
  font-weight: 600;
  color: var(--color-text);
}

.form-field input,
.form-field textarea {
  border: 1px solid var(--color-border);
  border-radius: var(--radius-sm);
  padding: 9px 11px;
  font-size: 13.5px;
  color: var(--color-text);
  background: var(--color-surface);
  transition: border-color 0.15s, background 0.4s;
  outline: none;
}

.form-field input::placeholder,
.form-field textarea::placeholder {
  color: var(--color-text-faint);
}

.form-field input:focus,
.form-field textarea:focus {
  border-color: var(--color-primary);
}

.form-field textarea {
  resize: vertical;
  min-height: 64px;
  line-height: 1.5;
}

.field-flash {
  animation: flash-update 1.6s ease;
}

@keyframes flash-update {
  0% {
    background: #ede4ff;
    border-color: var(--color-primary);
  }
  100% {
    background: var(--color-surface);
  }
}

.risk-box {
  background: var(--color-primary-light);
  border: 1px solid #ddd0fb;
  border-radius: var(--radius-md);
  padding: 16px 18px;
  margin-top: 4px;
}

.risk-box__heading {
  display: flex;
  align-items: center;
  gap: 8px;
  font-size: 12.5px;
  font-weight: 700;
  color: var(--color-primary);
  margin-bottom: 14px;
}

.risk-box .form-grid {
  margin-bottom: 14px;
}

.risk-box .form-grid:last-child {
  margin-bottom: 0;
}

.form-panel__footer {
  padding: 16px 26px;
  border-top: 1px solid var(--color-border);
  display: flex;
  justify-content: space-between;
  gap: 12px;
}

.btn {
  border: none;
  border-radius: var(--radius-sm);
  padding: 10px 18px;
  font-size: 13.5px;
  font-weight: 600;
  cursor: pointer;
  transition: opacity 0.15s, transform 0.05s;
  display: inline-flex;
  align-items: center;
  gap: 6px;
}

.btn:active {
  transform: scale(0.98);
}

.btn:disabled {
  opacity: 0.5;
  cursor: not-allowed;
}

.btn--ghost {
  background: transparent;
  border: 1px solid var(--color-border);
  color: var(--color-text-muted);
}

.btn--primary {
  background: var(--color-primary);
  color: white;
}

.btn--primary:hover:not(:disabled) {
  background: var(--color-primary-hover);
}

.copilot-panel {
  height: calc(100vh - 130px);
  min-height: 560px;
}

.copilot-panel__header {
  padding: 20px 22px 16px;
  border-bottom: 1px solid var(--color-border);
}

.copilot-panel__title-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
}

.copilot-panel__title {
  display: flex;
  align-items: center;
  gap: 8px;
  font-weight: 700;
  font-size: 15px;
}

.beta-tag {
  font-size: 10px;
  font-weight: 700;
  color: var(--color-primary);
  background: var(--color-primary-light);
  padding: 2px 7px;
  border-radius: 5px;
  letter-spacing: 0.03em;
}

.copilot-panel__subtitle {
  font-size: 12px;
  color: var(--color-text-muted);
  margin-top: 3px;
}

.dropzone {
  margin: 16px 20px 0;
  border: 1.5px dashed var(--color-border);
  border-radius: var(--radius-md);
  padding: 22px 16px;
  text-align: center;
  cursor: pointer;
  transition: border-color 0.15s, background 0.15s;
}

.dropzone:hover,
.dropzone--active {
  border-color: var(--color-primary);
  background: var(--color-primary-light);
}

.dropzone__icon {
  color: var(--color-text-faint);
  margin-bottom: 8px;
}

.dropzone__text {
  font-size: 13px;
  font-weight: 500;
}

.dropzone__hint {
  font-size: 11.5px;
  color: var(--color-primary);
  cursor: pointer;
}

.dropzone__formats {
  margin: 10px 20px 0;
  background: var(--color-success-bg);
  color: var(--color-success-text);
  font-size: 11px;
  padding: 8px 12px;
  border-radius: var(--radius-sm);
  display: flex;
  gap: 6px;
  align-items: flex-start;
}

.progress-wrap {
  margin: 14px 20px 0;
}

.progress-wrap__label {
  display: flex;
  justify-content: space-between;
  font-size: 10.5px;
  font-weight: 700;
  letter-spacing: 0.05em;
  color: var(--color-text-faint);
  margin-bottom: 6px;
}

.progress-track {
  height: 6px;
  background: #eee9fb;
  border-radius: 999px;
  overflow: hidden;
}

.progress-fill {
  height: 100%;
  background: var(--color-primary);
  transition: width 0.25s ease;
}

.progress-wrap__status {
  font-size: 11.5px;
  color: var(--color-text-muted);
  margin-top: 6px;
}

.chat-thread {
  flex: 1;
  overflow-y: auto;
  padding: 18px 20px;
  display: flex;
  flex-direction: column;
  gap: 12px;
}

.chat-msg {
  display: flex;
  gap: 9px;
  max-width: 90%;
}

.chat-msg--assistant {
  align-self: flex-start;
}

.chat-msg--user {
  align-self: flex-end;
  flex-direction: row-reverse;
}

.chat-msg__avatar {
  width: 26px;
  height: 26px;
  border-radius: 50%;
  flex-shrink: 0;
  display: flex;
  align-items: center;
  justify-content: center;
}

.chat-msg--assistant .chat-msg__avatar {
  background: var(--color-primary-light);
  color: var(--color-primary);
}

.chat-msg--user .chat-msg__avatar {
  background: #e5e7eb;
  color: #4b5563;
}

.chat-msg__bubble {
  padding: 10px 13px;
  border-radius: var(--radius-md);
  font-size: 13.2px;
  line-height: 1.5;
}

.chat-msg--assistant .chat-msg__bubble {
  background: #f4f2fc;
  color: var(--color-text);
  border-bottom-left-radius: 4px;
}

.chat-msg--user .chat-msg__bubble {
  background: var(--color-primary);
  color: white;
  border-bottom-right-radius: 4px;
}

.chat-msg--error .chat-msg__bubble {
  background: #fef2f2;
  color: var(--color-danger-text);
}

.typing-dots {
  display: inline-flex;
  gap: 4px;
  padding: 4px 2px;
}

.typing-dots span {
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--color-primary);
  opacity: 0.4;
  animation: typing-bounce 1.1s infinite ease-in-out;
}

.typing-dots span:nth-child(2) {
  animation-delay: 0.15s;
}
.typing-dots span:nth-child(3) {
  animation-delay: 0.3s;
}

@keyframes typing-bounce {
  0%,
  60%,
  100% {
    transform: translateY(0);
    opacity: 0.4;
  }
  30% {
    transform: translateY(-4px);
    opacity: 1;
  }
}

.chat-input-row {
  padding: 14px 20px 8px;
  border-top: 1px solid var(--color-border);
  display: flex;
  align-items: center;
  gap: 8px;
}

.chat-input-row input[type="text"] {
  flex: 1;
  border: 1px solid var(--color-border);
  border-radius: 999px;
  padding: 10px 16px;
  font-size: 13px;
  outline: none;
}

.chat-input-row input[type="text"]:focus {
  border-color: var(--color-primary);
}

.icon-btn {
  width: 36px;
  height: 36px;
  border-radius: 50%;
  border: none;
  background: var(--color-primary);
  color: white;
  display: flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  flex-shrink: 0;
}

.icon-btn:disabled {
  opacity: 0.4;
  cursor: not-allowed;
}

.icon-btn--ghost {
  background: transparent;
  color: var(--color-text-faint);
  border: 1px solid var(--color-border);
}

.chat-disclaimer {
  text-align: center;
  font-size: 10.5px;
  color: var(--color-text-faint);
  padding: 6px 20px 14px;
}

.powered-by {
  text-align: center;
  font-size: 10px;
  letter-spacing: 0.04em;
  color: var(--color-text-faint);
  padding: 0 20px 14px;
  font-weight: 600;
}
AIVOA_FILE_EOF
echo "Updated: frontend/src/index.css"

echo ""
echo "All files updated successfully."
echo "Now restart your backend (Ctrl+C then re-run: uvicorn app.main:app --reload --port 8000)"
echo "Frontend (npm run dev) will hot-reload automatically - no restart needed."
