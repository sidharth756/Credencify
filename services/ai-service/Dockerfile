FROM python:3.10-slim

# Install system libraries needed by OpenCV and EasyOCR
RUN apt-get update && apt-get install -y --no-install-recommends \
    libgl1 \
    libglib2.0-0 \
    libgomp1 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY requirements.txt .

# Install CPU-only PyTorch first to avoid pulling large CUDA wheels, then remaining deps
RUN pip install --no-cache-dir torch torchvision --index-url https://download.pytorch.org/whl/cpu \
    && pip install --no-cache-dir -r requirements.txt

# Pre-download SpaCy lightweight NER english model
RUN python -m spacy download en_core_web_sm

# Create folder for EasyOCR model cache
RUN mkdir -p /root/.EasyOCR

COPY . .

EXPOSE 8059

CMD ["sh", "-c", "uvicorn main:app --host 0.0.0.0 --port ${PORT:-8059}"]
