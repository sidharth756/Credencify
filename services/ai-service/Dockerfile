FROM python:3.10-slim

# Install system libraries needed by OpenCV and EasyOCR
RUN apt-get update && apt-get install -y --no-install-recommends \
    libgl1 \
    libglib2.0-0 \
    libgomp1 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Upgrade pip packaging tools so wheel installs never fail on build deps
RUN pip install --no-cache-dir --upgrade pip setuptools wheel

# Install CPU-only PyTorch first (with NumPy 1.x for OpenCV 4.9 / SpaCy 3.7 compatibility)
RUN pip install --no-cache-dir \
    "numpy>=1.24.0,<2.0.0" \
    torch==2.5.1+cpu \
    torchvision==0.20.1+cpu \
    --extra-index-url https://download.pytorch.org/whl/cpu

COPY requirements.txt .

# Install remaining Python dependencies
RUN pip install --no-cache-dir -r requirements.txt

# Pre-download SpaCy lightweight NER english model directly (avoids compatibility-API 404s)
RUN pip install --no-cache-dir \
    https://github.com/explosion/spacy-models/releases/download/en_core_web_sm-3.7.1/en_core_web_sm-3.7.1-py3-none-any.whl

# Create folder for EasyOCR model cache
RUN mkdir -p /root/.EasyOCR

COPY . .

EXPOSE 8059

CMD ["sh", "-c", "uvicorn main:app --host 0.0.0.0 --port ${PORT:-8059}"]
