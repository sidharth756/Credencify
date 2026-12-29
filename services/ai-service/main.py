import re
import os
import cv2
import spacy
import pymupdf as fitz  # PyMuPDF
import numpy as np
from fastapi import FastAPI, UploadFile, File, HTTPException
from fastapi.middleware.cors import CORSMiddleware

app = FastAPI(title="Credencify High-Performance AI OCR Service")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Global OCR engine lazy loader
easy_ocr_reader = None

def get_easyocr_reader():
    global easy_ocr_reader
    if easy_ocr_reader is None:
        try:
            import easyocr
            easy_ocr_reader = easyocr.Reader(['en'], gpu=False)
            print("[AI ENGINE] Lazy-loaded EasyOCR reader.")
        except Exception as ex:
            print(f"[AI ENGINE] EasyOCR load notice: {ex}")
    return easy_ocr_reader

# Initialize SpaCy NER engine
try:
    nlp = spacy.load("en_core_web_sm")
except Exception as e:
    print(f"[AI ENGINE] Loading fallback SpaCy model: {e}")
    import subprocess
    subprocess.run(["python", "-m", "spacy", "download", "en_core_web_sm"])
    nlp = spacy.load("en_core_web_sm")

@app.get("/health")
def health_check():
    return {"status": "UP", "service": "Credencify AI OCR Service", "port": 8059}

@app.post("/api/v1.0/ai/ocr-extract")
async def extract_ocr_entities(file: UploadFile = File(...)):
    ext = os.path.splitext(file.filename)[1].lower()
    if ext not in [".png", ".jpg", ".jpeg", ".pdf"]:
        raise HTTPException(status_code=400, detail="Only PNG, JPG, JPEG, or PDF files are supported.")

    try:
        content = await file.read()
        temp_filename = f"temp_{file.filename}"
        with open(temp_filename, "wb") as f:
            f.write(content)

        extracted_lines = []
        qr_id = None
        image_paths = []

        # FAST PATH 1: PyMuPDF Direct Text Extraction for PDFs (< 10ms)
        if ext == ".pdf":
            try:
                pdf_doc = fitz.open(temp_filename)
                full_pdf_text = ""
                for page_num in range(len(pdf_doc)):
                    page = pdf_doc[page_num]
                    text = page.get_text("text")
                    if text and text.strip():
                        full_pdf_text += text + "\n"
                        for line in text.splitlines():
                            line_str = line.strip()
                            if line_str:
                                extracted_lines.append(line_str)
                    
                    # Also render images for QR code check
                    mat = fitz.Matrix(2, 2)
                    pix = page.get_pixmap(matrix=mat)
                    img_path = f"temp_page_{page_num}_{file.filename}.png"
                    pix.save(img_path)
                    image_paths.append(img_path)
                pdf_doc.close()
            except Exception as pdf_err:
                print(f"[AI ENGINE] Fast PyMuPDF extraction notice: {pdf_err}")
        else:
            image_paths = [temp_filename]

        # FAST PATH 2: OpenCV QR Code Detection (< 20ms)
        try:
            for img_path in image_paths:
                if os.path.exists(img_path):
                    img = cv2.imread(img_path)
                    if img is not None:
                        detector = cv2.QRCodeDetector()
                        val, points, straight_qrcode = detector.detectAndDecode(img)
                        if val:
                            match = re.search(r'[?&]id=([^&]+)', val)
                            if match:
                                qr_id = match.group(1).upper()
                                print(f"[AI ENGINE] Fast QR decoded Certificate ID: {qr_id}")
                                break
                            elif "CERT-" in val or "CRT" in val:
                                id_m = re.search(r'(CERT-\d+|CRT\d+)', val, re.IGNORECASE)
                                if id_m:
                                    qr_id = id_m.group(1).upper()
                                    break
        except Exception as qre:
            print(f"[AI ENGINE] QR detection skipped: {qre}")

        # FAST PATH 3: If lines already extracted from PDF text layer, skip heavy EasyOCR!
        if not extracted_lines and image_paths:
            reader = get_easyocr_reader()
            if reader:
                for img_path in image_paths:
                    if os.path.exists(img_path):
                        ocr_result = reader.readtext(img_path)
                        if ocr_result:
                            for line in ocr_result:
                                text = line[1].strip()
                                if text:
                                    extracted_lines.append(text)

        # Cleanup temp files
        for img_path in image_paths:
            if os.path.exists(img_path):
                try: os.remove(img_path)
                except: pass
        if ext == ".pdf" and os.path.exists(temp_filename):
            try: os.remove(temp_filename)
            except: pass

        full_text = " ".join(extracted_lines)

        # Extract Certificate ID regex
        certificate_id = None
        id_match = re.search(r'(CERT-\d+|CRT\d+)', full_text, re.IGNORECASE)
        if id_match:
            certificate_id = id_match.group(1).upper()
        else:
            for line in extracted_lines:
                line_match = re.search(r'(CERT-\d+|CRT\d+)', line, re.IGNORECASE)
                if line_match:
                    certificate_id = line_match.group(1).upper()
                    break

        # SpaCy NER Extraction
        doc = nlp(full_text)
        persons = [ent.text.strip() for ent in doc.ents if ent.label_ == "PERSON"]
        noise_words = ["certified", "ledger", "registry", "authority", "verification", "academy", "university", "republic", "blockchain"]
        clean_persons = [p for p in persons if len(p.split()) >= 2 and not any(w in p.lower() for w in noise_words)]
        
        learner_name = clean_persons[0] if clean_persons else None
        if not learner_name:
            for i, line in enumerate(extracted_lines):
                low_line = line.lower()
                if "certifies that" in low_line or "awarded to" in low_line or "presented to" in low_line:
                    if i + 1 < len(extracted_lines):
                        learner_name = extracted_lines[i + 1].strip()
                        break

        orgs = [ent.text.strip() for ent in doc.ents if ent.label_ == "ORG"]
        inst_keywords = ["university", "academy", "college", "institute", "school", "center", "global", "tech"]
        clean_orgs = [o for o in orgs if any(k in o.lower() for k in inst_keywords)]
        institution_name = clean_orgs[0] if clean_orgs else None
        if not institution_name:
            for line in extracted_lines:
                if any(k in line.lower() for k in inst_keywords):
                    institution_name = line.strip()
                    break

        course_name = None
        course_keywords = ["completion of", "development", "engineering", "science", "programming", "course", "degree", "diploma", "technology", "analytics"]
        for line in extracted_lines:
            if learner_name and learner_name.lower() in line.lower(): continue
            if institution_name and institution_name.lower() in line.lower(): continue
            if any(k in line.lower() for k in course_keywords) and len(line.split()) >= 2:
                course_name = line.strip()
                clean_match = re.search(r'(?:completion of|course in|program in|for)\s+(.+)', course_name, re.IGNORECASE)
                if clean_match:
                    course_name = clean_match.group(1).strip()
                break

        return {
            "certificateId": certificate_id,
            "qrCertificateId": qr_id,
            "learnerName": learner_name,
            "courseName": course_name,
            "institutionName": institution_name,
            "rawText": full_text
        }

    except Exception as e:
        if 'temp_filename' in locals() and os.path.exists(temp_filename):
            try: os.remove(temp_filename)
            except: pass
        raise HTTPException(status_code=500, detail=f"OCR parsing error: {str(e)}")

if __name__ == "__main__":
    import uvicorn
    uvicorn.run("main:app", host="0.0.0.0", port=8059, reload=True)
