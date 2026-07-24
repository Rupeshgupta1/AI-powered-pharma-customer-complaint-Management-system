# AIVOA - Customer Complaint Management System

### 🎥 Demo Video

[![Watch the demo](https://img.youtube.com/vi/82e5FCuhC50/maxresdefault.jpg)](https://youtu.be/82e5FCuhC50)

Click the thumbnail above to watch the full walkthrough — all 3 AI tools, bonus features, and code architecture explained.



This is my submission for the AIVOA Round 1 Full Stack Developer Assessment - an AI-powered
customer complaint intake system for pharmaceutical manufacturing (API & FDF products).

The core idea: the left form (Log Customer Complaint) is never filled by hand. Everything
goes through the AI assistant on the right (AIVOA Copilot) - you paste a complaint, upload
a document, or type a correction, and it handles the rest.

## What's built here

- **Log Complaint Tool** - paste a raw complaint/email, AI extracts every field and fills the form
- **Edit Complaint Tool** - send a follow-up correction ("sorry the batch number is X"), and only
  that field updates, everything else stays untouched
- **Document Extraction Tool** - drag in a PDF, DOCX, TXT or EML and it gets parsed and extracted
  the same way
- **AI Copilot Risk Assessment** - severity, suggested next action, root-cause reasoning and a CAPA
  recommendation, generated automatically after every extraction
- Plus two more bonus features: a completeness checker (flags missing fields) and duplicate
  complaint detection (flags if you're logging something against a batch that's already in the
  system)

## Stack

- Frontend: React (Vite) + Redux Toolkit
- Backend: FastAPI (Python)
- Agent orchestration: LangGraph
- LLM: Groq
- DB: SQLite via SQLAlchemy (more on why below)
- Font: Inter

### About the LLM model

The brief asks for `gemma2-9b-it`. Turns out Groq deprecated that model back in August 2025,
and even its suggested replacement (`llama-3.3-70b-versatile`) got deprecated in June 2026,
right before I started this assessment. So both models specified in the brief simply don't
exist on Groq anymore - using them would just throw an API error on every request.

I switched to `openai/gpt-oss-20b`, which is what Groq currently points people to. It's set
via an env var (`GROQ_MODEL`) so it's a one-line change if you want to try a different model.

### About the database

Brief says MySQL/Postgres. I used SQLite instead, mainly because I was working against a tight
deadline and didn't want a database install to be the thing standing between someone and running
this project. Everything goes through SQLAlchemy's ORM, so nothing in the app code cares which
database is actually behind it. Swapping in Postgres is really just:

1. `pip install psycopg2-binary`
2. change the connection string in `backend/app/database.py`

That's it, no model or query code needs to change.

## How it's structured

The interesting part is that all three "tools" (log, edit, document extraction) run through
the exact same LangGraph pipeline, not three separate code paths. When you think about it, they're
really the same operation - "here's the current form state, here's some new information, give
me back an updated form." The only thing that differs is where the "new information" comes from
(a fresh message, a correction, or parsed document text).

The graph looks roughly like this:

```
classify_intent
      |
      +--> extract_fields --> risk_assessment --> generate_reply --> done
      |
      +--> general_question --> done
```

- `classify_intent` figures out if the user is starting a new complaint, correcting an existing
  one, or just asking a question
- `extract_fields` pulls out/updates all 12 form fields. For edits, it's specifically told to
  leave everything alone except what the user is correcting
- `risk_assessment` looks at the complaint data and generates severity, next action, root-cause
  reasoning, and the CAPA recommendation - all in one LLM call
- `generate_reply` writes the natural-language confirmation message you see in the chat

The app assumes one complaint draft is active at a time, which matches how the demo video works -
follow-up messages apply to whatever's currently on the form, until you hit Reset or Commit.

## Setup

You'll need:
- Node 18+ and npm
- Python 3.11+
- A Groq API key (free at console.groq.com)

### Backend

```bash
cd backend
python3 -m venv venv
source venv/bin/activate        # on Windows: venv\Scripts\activate
pip install -r requirements.txt

cp .env.example .env
```

Now open `.env` and paste in your Groq API key.

```bash
uvicorn app.main:app --reload --port 8000
```

Backend should be running at `http://localhost:8000`. You can check `/docs` for the interactive
API explorer if you want to poke at the endpoints directly.

### Frontend

Open a second terminal:

```bash
cd frontend
npm install
npm run dev
```

Go to `http://localhost:5173` - that's the app.

### Trying it out

1. Paste something into the AI Copilot chat, e.g.:

   > Apollo Pharmacy reported discolored capsules in Amoxicillin Capsules 500mg, batch AMX240602, manufactured March 2026, expiry February 2028

2. Watch the form fill in on the left, including the risk assessment box.
3. Send a correction:

   > Sorry, the batch number is BMX240602 and affected quantity is 48 capsules

   Only those two fields should change - everything else stays as it was.
4. Try dragging one of the sample files from `/sample-documents` into the upload zone.
5. Once the required fields are filled, the status badge switches to "Ready to Commit" -
   hit the commit button to finalize it.

If you send the exact same batch number again after committing, you should see a duplicate
warning pop up.

## Project layout

```
backend/
  app/
    main.py              - FastAPI app, CORS, error handling
    database.py           - SQLAlchemy engine/session setup
    models.py             - the Complaint table
    schemas.py             - request/response models
    agent.py                - the LangGraph pipeline, all the AI logic lives here
    document_parser.py       - pulls text out of PDF/DOCX/TXT/EML
    routers/
      complaints.py          - plain CRUD + the commit endpoint
      chat.py                  - where the AI assistant endpoints live
  requirements.txt
  .env.example

frontend/
  src/
    components/
      ComplaintForm.jsx        - the left panel
      CopilotPanel.jsx           - the right panel / chat
    store/
      complaintSlice.js          - redux state for the form + chat
    api/client.js                - axios wrapper for the backend
    App.jsx / main.jsx

sample-documents/
  sample_complaint_email.txt
  sample_complaint_report.pdf
```

## A few things I didn't get to / deliberately left out

- No multi-complaint queue in this round - the UI works off a single active draft, matching what
  was shown in the demo
- OCR for scanned documents isn't implemented, since the brief said it wasn't required. Text-based
  PDF/DOCX/TXT/EML extraction only
- Of the bonus features listed in the brief, I built the CAPA recommendation, completeness checker,
  and duplicate detection. Didn't get to a standalone root-cause tool or a separate summary view -
  though honestly the structured defect summary and risk assessment already cover a good chunk of
  what those would do, so I prioritized polish on the mandatory tools instead

## If something's not working

- **Groq errors on every request** - double check `GROQ_API_KEY` is actually set in `backend/.env`
  and that you copied the whole key
- **CORS errors in the browser console** - make sure the frontend is running on port 5173 (that's
  what's whitelisted in `main.py`); if you changed the Vite port, update the CORS origins there too
- **Old data acting weird after pulling updates** - delete `backend/aivoa.db` and restart the
  backend, it'll recreate a fresh one
