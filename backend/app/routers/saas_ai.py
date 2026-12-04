from fastapi import APIRouter, UploadFile, File
from pydantic import BaseModel

router = APIRouter()


class ChatRequest(BaseModel):
    document_id: str
    question: str


@router.post("/ocr")
async def cloud_ocr(file: UploadFile = File(...)):
    """Cloud OCR endpoint for scanned documents & receipts."""
    return {
        "filename": file.filename,
        "extracted_text": "Sample OCR output. Connect Tesseract or Cloud Vision here.",
        "credits_used": 1,
    }


@router.post("/chat")
async def chat_with_pdf(req: ChatRequest):
    """AI Chat with PDF endpoint (connect OpenAI / Gemini API)."""
    return {
        "document_id": req.document_id,
        "answer": f"AI response placeholder for: '{req.question}'",
        "credits_used": 1,
    }
