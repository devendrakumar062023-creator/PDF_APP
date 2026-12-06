import io
import zipfile
import fitz
from fastapi import APIRouter, UploadFile, File, Form, Response, HTTPException

router = APIRouter()


@router.post("/info")
async def pdf_info(file: UploadFile = File(...)):
    """Read PDF metadata, page count, and extracted text preview."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    pages_text = [page.get_text("text").strip() for page in doc]
    info = {
        "filename": file.filename,
        "page_count": len(doc),
        "metadata": doc.metadata,
        "text_preview": pages_text,
    }
    doc.close()
    return info


@router.post("/compress")
async def compress_pdf(file: UploadFile = File(...)):
    """Compress an uploaded PDF using PyMuPDF garbage collection & deflate."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    compressed_bytes = doc.tobytes(garbage=4, deflate=True, clean=True)
    doc.close()

    return Response(
        content=compressed_bytes,
        media_type="application/pdf",
        headers={
            "Content-Disposition": f'attachment; filename="compressed_{file.filename}"',
            "X-Original-Bytes": str(len(content)),
            "X-Compressed-Bytes": str(len(compressed_bytes)),
        },
    )


@router.post("/merge")
async def merge_pdfs(files: list[UploadFile] = File(...)):
    """Merge multiple uploaded PDFs into a single PDF."""
    merged = fitz.open()
    for f in files:
        content = await f.read()
        src = fitz.open(stream=content, filetype="pdf")
        merged.insert_pdf(src)
        src.close()

    output_bytes = merged.tobytes(deflate=True)
    merged.close()

    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": 'attachment; filename="merged.pdf"'},
    )


@router.post("/split")
async def split_pdf(
    file: UploadFile = File(...),
    pages: str = Form("1"),
):
    """Extract specific 1-based pages (e.g. '1-2' or '1,3') into a new PDF."""
    content = await file.read()
    src = fitz.open(stream=content, filetype="pdf")
    total = len(src)

    selected: list[int] = []
    for part in pages.split(","):
        part = part.strip()
        if "-" in part:
            start_s, end_s = part.split("-", 1)
            start, end = int(start_s) - 1, int(end_s) - 1
            selected.extend(range(start, end + 1))
        else:
            selected.append(int(part) - 1)

    if not selected or any(p < 0 or p >= total for p in selected):
        src.close()
        raise HTTPException(status_code=400, detail=f"Invalid page selection '{pages}' for {total}-page PDF.")

    out = fitz.open()
    for p in selected:
        out.insert_pdf(src, from_page=p, to_page=p)

    output_bytes = out.tobytes(deflate=True)
    out.close()
    src.close()

    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="split_{file.filename}"'},
    )


@router.post("/watermark")
async def watermark_pdf(
    file: UploadFile = File(...),
    text: str = Form("CONFIDENTIAL"),
):
    """Add a text watermark to every page of the uploaded PDF."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")

    for page in doc:
        rect = page.rect
        page.insert_text(
            fitz.Point(rect.width / 4, rect.height / 2),
            text,
            fontsize=36,
            color=(0.75, 0.75, 0.75),
            rotate=0,
        )

    output_bytes = doc.tobytes(deflate=True)
    doc.close()

    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="watermarked_{file.filename}"'},
    )


@router.post("/remove-watermark")
async def remove_watermark(
    file: UploadFile = File(...),
    text: str = Form("CONFIDENTIAL"),
):
    """Remove watermark annotations or matching watermark text from every page."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    for page in doc:
        for annot in list(page.annots() or []):
            if annot.type[0] in (fitz.PDF_ANNOT_STAMP, fitz.PDF_ANNOT_WATERMARK, fitz.PDF_ANNOT_FREE_TEXT):
                page.delete_annot(annot)
        if text.strip():
            for rect in page.search_for(text.strip()):
                page.add_redact_annot(rect, fill=(1, 1, 1))
            page.apply_redactions()
    output_bytes = doc.tobytes(deflate=True)
    doc.close()
    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="unwatermarked_{file.filename}"'},
    )


@router.post("/to-images")
async def pdf_to_images(
    file: UploadFile = File(...),
    dpi: int = Form(150),
):
    """Convert every page of a PDF into JPEG images and return a ZIP archive."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")

    zip_buffer = io.BytesIO()
    with zipfile.ZipFile(zip_buffer, "w", zipfile.ZIP_DEFLATED) as zf:
        for idx, page in enumerate(doc, start=1):
            pix = page.get_pixmap(dpi=dpi)
            img_bytes = pix.tobytes("jpeg")
            zf.writestr(f"page_{idx}.jpg", img_bytes)
    doc.close()

    return Response(
        content=zip_buffer.getvalue(),
        media_type="application/zip",
        headers={"Content-Disposition": 'attachment; filename="pdf_images.zip"'},
    )


@router.post("/to-long-image")
async def pdf_to_long_image(
    file: UploadFile = File(...),
    dpi: int = Form(120),
):
    """Stitch all PDF pages vertically into a single tall JPEG image."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    pixmaps = [page.get_pixmap(dpi=dpi) for page in doc]
    doc.close()

    if not pixmaps:
        raise HTTPException(status_code=400, detail="PDF has no pages.")

    total_w = max(p.width for p in pixmaps)
    total_h = sum(p.height for p in pixmaps)
    out = fitz.Pixmap(fitz.csRGB, fitz.IRect(0, 0, total_w, total_h), 0)
    out.set_rect(out.irect, (255, 255, 255))

    y_offset = 0
    for p in pixmaps:
        p.set_origin(0, y_offset)
        out.copy(p, p.irect)
        y_offset += p.height

    return Response(
        content=out.tobytes("jpeg", jpg_quality=85),
        media_type="image/jpeg",
        headers={"Content-Disposition": 'attachment; filename="long_picture.jpg"'},
    )


@router.post("/to-text")
async def pdf_to_text(file: UploadFile = File(...)):
    """Extract all text from a PDF into a downloadable .txt file."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    full_text = "\n\n".join(
        f"--- Page {i} ---\n{page.get_text('text').strip()}"
        for i, page in enumerate(doc, start=1)
    )
    doc.close()

    return Response(
        content=full_text.encode("utf-8"),
        media_type="text/plain; charset=utf-8",
        headers={"Content-Disposition": 'attachment; filename="extracted.txt"'},
    )


@router.post("/rotate")
async def rotate_pdf(
    file: UploadFile = File(...),
    angle: int = Form(90),
):
    """Rotate all pages in a PDF by 90, 180, or 270 degrees."""
    if angle not in (90, 180, 270):
        raise HTTPException(status_code=400, detail="Angle must be 90, 180, or 270.")
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    for page in doc:
        page.set_rotation((page.rotation + angle) % 360)
    output_bytes = doc.tobytes(deflate=True)
    doc.close()
    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="rotated_{file.filename}"'},
    )


@router.post("/page-numbers")
async def add_page_numbers(file: UploadFile = File(...)):
    """Stamp 'Page X of N' at the bottom center of every page."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    total = len(doc)
    for idx, page in enumerate(doc, start=1):
        rect = page.rect
        page.insert_text(
            fitz.Point(rect.width / 2 - 25, rect.height - 24),
            f"{idx} / {total}",
            fontsize=11,
            color=(0.3, 0.3, 0.3),
        )
    output_bytes = doc.tobytes(deflate=True)
    doc.close()
    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="numbered_{file.filename}"'},
    )


@router.post("/remove-pages")
async def remove_pages(
    file: UploadFile = File(...),
    pages: str = Form("1"),
):
    """Remove specific 1-based pages (e.g. '1,3') from a PDF."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    total = len(doc)
    to_remove = sorted({int(p.strip()) - 1 for p in pages.split(",") if p.strip()}, reverse=True)
    if not to_remove or any(p < 0 or p >= total for p in to_remove):
        doc.close()
        raise HTTPException(status_code=400, detail=f"Invalid page selection '{pages}' for {total}-page PDF.")
    for p in to_remove:
        doc.delete_page(p)
    output_bytes = doc.tobytes(deflate=True)
    doc.close()
    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="trimmed_{file.filename}"'},
    )


@router.post("/from-images")
async def images_to_pdf(files: list[UploadFile] = File(...)):
    """Convert one or more uploaded images (JPG/PNG) into a single PDF."""
    out = fitz.open()
    for f in files:
        img_bytes = await f.read()
        img_doc = fitz.open(stream=img_bytes, filetype=f.filename.split(".")[-1].lower())
        pdf_bytes = img_doc.convert_to_pdf()
        img_doc.close()
        src = fitz.open("pdf", pdf_bytes)
        out.insert_pdf(src)
        src.close()
    output_bytes = out.tobytes(deflate=True)
    out.close()
    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": 'attachment; filename="images.pdf"'},
    )


@router.post("/protect")
async def protect_pdf(
    file: UploadFile = File(...),
    password: str = Form(...),
):
    """Encrypt a PDF with a user password."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    output_bytes = doc.tobytes(
        encryption=fitz.PDF_ENCRYPT_AES_256,
        user_pw=password,
        owner_pw=password,
    )
    doc.close()
    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="protected_{file.filename}"'},
    )


@router.post("/unlock")
async def unlock_pdf(
    file: UploadFile = File(...),
    password: str = Form(...),
):
    """Remove password protection from an encrypted PDF."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    if doc.needs_pass and not doc.authenticate(password):
        doc.close()
        raise HTTPException(status_code=401, detail="Incorrect PDF password.")
    output_bytes = doc.tobytes(deflate=True)
    doc.close()
    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="unlocked_{file.filename}"'},
    )


@router.post("/to-markdown")
async def pdf_to_markdown(file: UploadFile = File(...)):
    """Extract PDF content as a Markdown (.md) file."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    md = "\n\n".join(
        f"## Page {i}\n\n{page.get_text('text').strip()}"
        for i, page in enumerate(doc, start=1)
    )
    doc.close()
    return Response(
        content=md.encode("utf-8"),
        media_type="text/markdown; charset=utf-8",
        headers={"Content-Disposition": 'attachment; filename="extracted.md"'},
    )


@router.post("/to-word")
async def pdf_to_word(file: UploadFile = File(...)):
    """Convert an uploaded PDF into an editable .docx Word document."""
    import tempfile
    import os
    from pdf2docx import Converter

    content = await file.read()
    with tempfile.NamedTemporaryFile(suffix=".pdf", delete=False) as pdf_tmp:
        pdf_tmp.write(content)
        pdf_path = pdf_tmp.name
    docx_path = pdf_path.replace(".pdf", ".docx")
    try:
        cv = Converter(pdf_path)
        cv.convert(docx_path)
        cv.close()
        with open(docx_path, "rb") as f:
            docx_bytes = f.read()
    finally:
        if os.path.exists(pdf_path):
            os.remove(pdf_path)
        if os.path.exists(docx_path):
            os.remove(docx_path)

    return Response(
        content=docx_bytes,
        media_type="application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        headers={"Content-Disposition": 'attachment; filename="converted.docx"'},
    )


@router.post("/generate-invoice")
async def generate_invoice(
    company_name: str = Form("My Company"),
    customer_name: str = Form("Customer"),
    template: str = Form("Service"),
    invoice_no: str = Form("INV-0001"),
    currency: str = Form("INR "),
    notes: str = Form("Thank you for your business."),
    items_json: str = Form('[{"name":"Service","qty":1,"price":500}]'),
    discount_percent: float = Form(0.0),
    gst_percent: float = Form(18.0),
    logo: UploadFile | None = File(None),
):
    """Generate a styled A4 invoice PDF with industry template, logo, items, discount, and GST."""
    import json

    items = json.loads(items_json)
    doc = fitz.open()
    page = doc.new_page(width=595, height=842)

    presets = {
        "Service": ((0.71, 0.33, 0.04), "PROFORMA INVOICE"),
        "Retail": ((0.12, 0.23, 0.54), "TAX INVOICE"),
        "Construction": ((0.02, 0.37, 0.27), "CONSTRUCTION INVOICE"),
        "Medical": ((0.09, 0.64, 0.29), "MEDICAL INVOICE"),
        "Hotel": ((0.15, 0.39, 0.92), "HOTEL INVOICE"),
        "Delivery": ((0.11, 0.31, 0.85), "DELIVERY INVOICE"),
    }
    hdr_color, title_text = presets.get(template, presets["Service"])
    page.draw_rect(fitz.Rect(0, 0, 595, 85), color=hdr_color, fill=hdr_color)

    if logo is not None:
        logo_bytes = await logo.read()
        if logo_bytes:
            page.insert_image(fitz.Rect(20, 15, 72, 67), stream=logo_bytes)

    page.insert_text((85, 38), company_name, fontsize=18, color=(1, 1, 1))
    page.insert_text((85, 60), title_text, fontsize=11, color=(0.9, 0.9, 0.9))
    page.insert_text((430, 45), invoice_no, fontsize=12, color=(1, 1, 1))
    page.insert_text((30, 112), f"Bill To: {customer_name}", fontsize=12)

    page.draw_rect(fitz.Rect(30, 132, 565, 154), color=hdr_color, fill=hdr_color)
    page.insert_text((38, 147), "Item                                Qty        Price         Total", fontsize=10, color=(1, 1, 1))

    y = 172
    subtotal = 0.0
    for it in items:
        qty = float(it.get("qty", 1))
        price = float(it.get("price", 0))
        line_total = qty * price
        subtotal += line_total
        name = str(it.get("name", "Item"))[:28]
        page.insert_text((38, y), f"{name:<28}  {qty:<8g}  {currency}{price:<9.2f}  {currency}{line_total:.2f}", fontsize=10)
        y += 20

    discount = subtotal * (discount_percent / 100.0)
    taxable = subtotal - discount
    gst = taxable * (gst_percent / 100.0)
    grand_total = taxable + gst

    y += 20
    page.draw_line(fitz.Point(330, y), fitz.Point(565, y))
    y += 20
    for label, val in [
        ("Subtotal:", f"{currency}{subtotal:.2f}"),
        (f"Discount ({discount_percent:g}%):", f"-{currency}{discount:.2f}"),
        (f"GST ({gst_percent:g}%):", f"+{currency}{gst:.2f}"),
    ]:
        page.insert_text((335, y), f"{label} {val}", fontsize=10)
        y += 18

    page.draw_rect(fitz.Rect(330, y, 565, y + 26), color=hdr_color, fill=hdr_color)
    page.insert_text((338, y + 17), f"Balance Due: {currency}{grand_total:.2f}", fontsize=11, color=(1, 1, 1))
    page.insert_text((30, y + 40), f"Notes: {notes}", fontsize=9, color=(0.35, 0.35, 0.35))

    out_bytes = doc.tobytes(deflate=True)
    doc.close()
    return Response(
        content=out_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": 'attachment; filename="invoice.pdf"'},
    )


@router.post("/crop")
async def crop_pdf(
    file: UploadFile = File(...),
    margin: float = Form(20.0),
):
    """Crop every page by trimming `margin` points from all 4 sides."""
    content = await file.read()
    doc = fitz.open(stream=content, filetype="pdf")
    for page in doc:
        r = page.rect
        new_rect = fitz.Rect(
            r.x0 + margin,
            r.y0 + margin,
            max(r.x0 + margin + 10, r.x1 - margin),
            max(r.y0 + margin + 10, r.y1 - margin),
        )
        page.set_cropbox(new_rect)
    output_bytes = doc.tobytes(deflate=True)
    doc.close()
    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="cropped_{file.filename}"'},
    )


@router.post("/sign-image")
async def sign_or_add_image(
    file: UploadFile = File(...),
    image: UploadFile = File(...),
    page_number: int = Form(1),
    x: float = Form(50.0),
    y: float = Form(50.0),
    width: float = Form(120.0),
    height: float = Form(60.0),
):
    """Stamp a signature or image onto a specific 1-based page of a PDF."""
    pdf_bytes = await file.read()
    img_bytes = await image.read()
    doc = fitz.open(stream=pdf_bytes, filetype="pdf")
    if page_number < 1 or page_number > len(doc):
        doc.close()
        raise HTTPException(status_code=400, detail=f"Invalid page_number {page_number} for {len(doc)}-page PDF.")
    page = doc[page_number - 1]
    rect = fitz.Rect(x, y, x + width, y + height)
    page.insert_image(rect, stream=img_bytes)
    output_bytes = doc.tobytes(deflate=True)
    doc.close()
    return Response(
        content=output_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="signed_{file.filename}"'},
    )
