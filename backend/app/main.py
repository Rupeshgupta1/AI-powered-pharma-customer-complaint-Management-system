from dotenv import load_dotenv

load_dotenv()

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from .database import Base, engine
from .routers import complaints, chat

Base.metadata.create_all(bind=engine)

app = FastAPI(title="AIVOA Customer Complaint Management System")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["http://localhost:5173", "http://127.0.0.1:5173"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.exception_handler(Exception)
async def global_exception_handler(request: Request, exc: Exception):
    return JSONResponse(
        status_code=500,
        content={
            "detail": "The AI assistant hit an error processing that request. "
            "This is usually a Groq API key / network issue - check your .env file. "
            f"({type(exc).__name__}: {str(exc)[:200]})"
        },
    )


app.include_router(complaints.router)
app.include_router(chat.router)


@app.get("/")
def root():
    return {"status": "AIVOA backend running"}
