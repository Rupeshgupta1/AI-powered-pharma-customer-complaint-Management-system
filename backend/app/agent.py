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
