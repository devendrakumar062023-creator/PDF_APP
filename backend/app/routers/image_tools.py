import fitz
from fastapi import APIRouter, UploadFile, File, Form, Response, HTTPException

router = APIRouter()


@router.post("/compress")
async def compress_image(
    file: UploadFile = File(...),
    quality: int = Form(60),
):
    """Compress an uploaded image (JPEG/PNG) by re-encoding at the given JPEG quality (1-100)."""
    if quality < 1 or quality > 100:
        raise HTTPException(status_code=400, detail="Quality must be between 1 and 100.")
    img_bytes = await file.read()
    pix = fitz.Pixmap(img_bytes)
    if pix.alpha:
        pix = fitz.Pixmap(fitz.csRGB, pix)
    out_bytes = pix.tobytes("jpeg", jpg_quality=quality)

    return Response(
        content=out_bytes,
        media_type="image/jpeg",
        headers={
            "Content-Disposition": 'attachment; filename="compressed.jpg"',
            "X-Original-Bytes": str(len(img_bytes)),
            "X-Compressed-Bytes": str(len(out_bytes)),
        },
    )


@router.post("/crop-ratio")
async def crop_image_ratio(
    file: UploadFile = File(...),
    ratio: str = Form("1:1"),
):
    """Center-crop an image to a target aspect ratio (e.g. '1:1', '4:3', '16:9')."""
    try:
        rw, rh = (float(x) for x in ratio.split(":"))
        target_ratio = rw / rh
    except Exception:
        raise HTTPException(status_code=400, detail="Invalid ratio format. Use e.g. '1:1', '4:3', '16:9'.")

    img_bytes = await file.read()
    pix = fitz.Pixmap(img_bytes)
    if pix.alpha:
        pix = fitz.Pixmap(fitz.csRGB, pix)

    w, h = pix.width, pix.height
    current_ratio = w / h

    if current_ratio > target_ratio:
        new_w = int(h * target_ratio)
        new_h = h
    else:
        new_w = w
        new_h = int(w / target_ratio)

    x0 = (w - new_w) // 2
    y0 = (h - new_h) // 2

    # Use a temporary 1-page PDF to crop cleanly in PyMuPDF
    doc = fitz.open()
    page = doc.new_page(width=new_w, height=new_h)
    page.insert_image(fitz.Rect(-x0, -y0, w - x0, h - y0), stream=img_bytes)
    out_pix = page.get_pixmap()
    out_bytes = out_pix.tobytes("jpeg", jpg_quality=90)
    doc.close()

    return Response(
        content=out_bytes,
        media_type="image/jpeg",
        headers={"Content-Disposition": 'attachment; filename="cropped.jpg"'},
    )
