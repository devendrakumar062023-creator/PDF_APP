from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from app.routers import pdf_tools, saas_ai, admin, image_tools

app = FastAPI(
    title="PDF & CamScanner SaaS API",
    version="0.1.0",
    description="Backend API for Android/iOS PDF & Scanner App + Admin Panel",
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(pdf_tools.router, prefix="/api/v1/pdf", tags=["PDF Tools"])
app.include_router(image_tools.router, prefix="/api/v1/image", tags=["Image Tools"])
app.include_router(saas_ai.router, prefix="/api/v1/ai", tags=["SaaS AI & OCR"])
app.include_router(admin.router, prefix="/api/v1/admin", tags=["Admin"])


@app.get("/health")
def health_check():
    return {"status": "ok", "service": "pdf-saas-backend"}
