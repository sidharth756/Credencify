# Credencify — Trusted Credential Verification

[![Live Demo](https://img.shields.io/badge/Live%20Demo-credencify.vercel.app-00C853?style=for-the-badge&logo=vercel&logoColor=white)](https://credencify.vercel.app/)
[![Backend Health](https://img.shields.io/badge/API%20Gateway-Live%20on%20Railway-7B2CBF?style=for-the-badge&logo=railway&logoColor=white)](https://credencify-core-production.up.railway.app/actuator/health)
[![Blockchain](https://img.shields.io/badge/Ethereum-Sepolia%20Testnet-3C3C3D?style=for-the-badge&logo=ethereum&logoColor=white)](https://sepolia.etherscan.io/address/0x1220b92B69B4284BA2875A5D89b341FEb3316582)

**Credencify** is a decentralized, tamper-proof digital credential issuance, verification, and AI hard-copy auditing platform. It combines **Spring Boot microservices**, **AI-powered OCR & NER entity extraction**, **MySQL**, and the **Ethereum Sepolia blockchain** to prevent certificate forgery and enable instant verification.

---

## Live Deployment

| Component | URL / Status | Hosting |
| :--- | :--- | :--- |
| **Frontend (React + Vite)** | [https://credencify.vercel.app/](https://credencify.vercel.app/) | Vercel |
| **API Gateway Health** | [https://credencify-core-production.up.railway.app/actuator/health](https://credencify-core-production.up.railway.app/actuator/health) | Railway (`credencify-core`) |
| **App Microservices** | Private network (`credencify-apps`) | Railway (`credencify-apps`) |
| **AI OCR Service** | Private network (`ai-service`) | Railway (`ai-service`) |
| **Database** | MySQL 9 (`auth_db`, `credential_db`, `verification_db`) | Railway (`MySQL`) |
| **Smart Contract** | `0x1220b92B69B4284BA2875A5D89b341FEb3316582` | Ethereum Sepolia (via Alchemy) |

---

## Architecture Overview

```mermaid
flowchart TB
    User["User / Institution / Verifier"] --> FE["React + Vite Frontend<br/>(Vercel: credencify.vercel.app)"]

    FE -->|"HTTPS REST + CORS<br/>(VITE_API_URL)"| GW["API Gateway<br/>(Spring Cloud Gateway :8080)"]

    subgraph CORE["Railway: credencify-core (ROLE=core)"]
        GW
        EU["Eureka Server<br/>(Service Registry :8761)"]
        AUTH["Auth Service<br/>(JWT + Security :8060)"]
        GW -->|"/api/v1.0/**"| AUTH
        AUTH -.->|"Register"| EU
        GW -.->|"Register"| EU
    end

    subgraph APPS["Railway: credencify-apps (ROLE=apps)"]
        CRED["Credential Service<br/>(:8051)"]
        VER["Verification Service<br/>(:8053)"]
        BC["Blockchain Service<br/>(Web3j :8052)"]
        CRED -->|"OpenFeign (localhost:8052)"| BC
        VER -->|"OpenFeign (localhost:8051)"| CRED
        VER -->|"OpenFeign (localhost:8052)"| BC
    end

    GW -->|"/api/certificates/**"| CRED
    GW -->|"/api/v1.0/verify/**"| VER

    subgraph AI["Railway: ai-service"]
        OCR["FastAPI OCR Engine<br/>(PyMuPDF + OpenCV QR + EasyOCR + SpaCy :8059)"]
    end

    VER -->|"POST /api/v1.0/ai/ocr-extract"| OCR

    subgraph DB["Railway: MySQL 9"]
        AUTH_DB[("auth_db")]
        CRED_DB[("credential_db")]
        VER_DB[("verification_db")]
    end

    AUTH --> AUTH_DB
    CRED --> CRED_DB
    VER --> VER_DB

    BC -->|"JSON-RPC (Alchemy)"| ETH(("Ethereum Sepolia<br/>CertificateStorage.sol"))
```

### Services Breakdown

| Service | Default Port | Stack | Database | Responsibility |
| :--- | :---: | :--- | :--- | :--- |
| **`frontend`** | `5173` (dev) | React 19, Vite 8 | — | Landing page, dashboards (Admin / Institution / Learner), digital & OCR verification UI |
| **`eureka-server`** | `8761` | Spring Cloud Netflix Eureka | — | Service discovery & registry |
| **`gateway_service`** | `9000` (`8080` prod) | Spring Cloud Gateway | — | Single public entry point, routing & global CORS |
| **`auth-service`** | `8060` | Spring Boot, Security, JWT | `auth_db` | User registration, login, roles (`ADMIN`, `INSTITUTION`, `LEARNER`), profiles |
| **`credential-service`** | `8051` | Spring Boot, JPA, OpenFeign | `credential_db` | Certificate issuance, SHA-256 hashing, off-chain metadata management |
| **`blockchain-service`** | `8052` | Spring Boot, Web3j | — | Smart contract reads/writes on Ethereum Sepolia via Alchemy |
| **`verification-service`** | `8053` | Spring Boot, JPA, PDFBox, OpenFeign | `verification_db` | Digital hash verification, AI hard-copy audit orchestration, logs & health checks |
| **`ai-service`** | `8059` | Python, FastAPI, PyMuPDF, OpenCV, EasyOCR, SpaCy | — | PDF text extraction, QR decoding, OCR fallback for images/scans, NER parsing |

---

## Key Features

- **Tamper-Proof Issuance:** Computes a deterministic SHA-256 hash of certificate metadata and anchors it immutably on Ethereum Sepolia.
- **Instant Digital Verification:** Compares on-chain hashes against database records by Certificate ID.
- **AI Hard-Copy Fraud Audit:** Upload a PDF or image certificate; extracts text (PyMuPDF fast path + EasyOCR fallback), decodes QR codes (OpenCV), parses entities (SpaCy NER), and computes a match score with anomaly reporting.
- **Role-Based Dashboards:** Dedicated portals for Admins, Institutions, and Learners backed by JWT authentication.
- **Verification & Audit Logs:** Tracks every digital verification and AI audit with verdict (`AUTHENTIC`, `VERIFIED`, `MISMATCH`, `TAMPERED`), match score, and timestamp.
- **System Health Monitoring:** Live actuator health aggregation across all backend services.

---

## Core Workflows

### 1. Certificate Issuance (`POST /api/certificates`)
1. Institution submits certificate details via the frontend to the API Gateway.
2. `credential-service` computes the **SHA-256 hash** of the canonical certificate fields.
3. Calls `blockchain-service` (`POST /internal/blockchain`) via OpenFeign to execute `storeHash(certificateId, hash)` on `CertificateStorage.sol`.
4. Saves metadata, `certificate_hash`, and Ethereum `transaction_hash` in `credential_db.certificates`.

### 2. Digital Verification (`GET /api/v1.0/verify/{certificateId}`)
1. Verifier submits a Certificate ID.
2. `verification-service` fetches the record from `credential-service` and the stored `bytes32` hash from `blockchain-service` (Sepolia).
3. Verifies the on-chain hash matches and records the result in `verification_db.verification_log`.

### 3. AI Hard-Copy OCR Audit (`POST /api/v1.0/verify/ai-audit`)
1. User uploads a PNG, JPG, JPEG, or PDF certificate.
2. `verification-service` forwards the file to `ai-service` (`POST /api/v1.0/ai/ocr-extract`).
3. `ai-service` runs PyMuPDF text extraction → OpenCV QR detection → EasyOCR (if scanned/image) → SpaCy NER (`en_core_web_sm`).
4. `verification-service` cross-checks extracted fields against `credential_db` and Sepolia, calculates a similarity/match score, logs anomalies in `verification_db.audit_log`, and returns the verdict.

---

## Database Design (Hybrid Off-Chain + On-Chain)

- **On-chain (Ethereum Sepolia):** Stores only the immutable `bytes32` SHA-256 hash per `certificateId`.
- **Off-chain (MySQL 9):**
  - **`auth_db`**: `user_entity`, `institution_profiles`, `learner_profiles`
  - **`credential_db`**: `certificates` (`certificate_id`, `learner_name`, `course_name`, `institution_name`, `certificate_hash`, `transaction_hash`, `status`, `created_at`)
  - **`verification_db`**: `verification_log`, `audit_log`

---

## Repository Structure

```text
Credencify/
├── Dockerfile                 # Multi-service Spring Boot build (supports ROLE=core | apps | all)
├── start-backend.sh           # Sequential low-memory startup script for Railway containers
├── .dockerignore
├── frontend/                  # React 19 + Vite 8 web app (deployed to Vercel)
│   ├── vercel.json            # SPA routing rewrites
│   └── src/
└── services/
    ├── eureka-server/         # Service Registry (:8761)
    ├── gateway_service/       # API Gateway (:9000 / $PORT)
    ├── auth-service/          # Auth & JWT (:8060)
    ├── credential-service/    # Credentials (:8051)
    ├── blockchain-service/    # Web3j + Sepolia (:8052)
    ├── verification-service/  # Verification & AI Audit (:8053)
    └── ai-service/            # FastAPI + EasyOCR + SpaCy + OpenCV (:8059)
```

---

## Environment Variables (Production)

Never commit secrets to Git. Set these in your hosting dashboard:

### Railway — `credencify-core` (`ROLE=core`)
| Variable | Purpose |
| :--- | :--- |
| `ROLE` | `core` |
| `CORE_HOST` | `credencify-core.railway.internal` |
| `APPS_HOST` | `credencify-apps.railway.internal` |
| `MYSQL_HOST`, `MYSQL_PORT`, `MYSQL_USER`, `MYSQL_PASSWORD` | Railway MySQL credentials (`auth_db`) |
| `JWT_SECRET_KEY` | Secret key used by `auth-service` to sign JWTs |

### Railway — `credencify-apps` (`ROLE=apps`)
| Variable | Purpose |
| :--- | :--- |
| `ROLE` | `apps` |
| `CORE_HOST` | `credencify-core.railway.internal` |
| `APPS_HOST` | `credencify-apps.railway.internal` |
| `MYSQL_HOST`, `MYSQL_PORT`, `MYSQL_USER`, `MYSQL_PASSWORD` | Railway MySQL credentials (`credential_db`, `verification_db`) |
| `AI_SERVICE_URL` | `http://ai-service.railway.internal:8059/api/v1.0/ai/ocr-extract` |
| `ALCHEMY_URL` | Alchemy Ethereum Sepolia RPC URL |
| `CONTRACT_ADDRESS` | Deployed `CertificateStorage` contract address |
| `WALLET_PRIVATE_KEY` | Sepolia wallet private key for signing transactions |
| `CHAIN_ID` | `11155111` (Sepolia) |

### Vercel — `frontend`
| Variable | Purpose |
| :--- | :--- |
| `VITE_API_URL` | `https://credencify-core-production.up.railway.app` |

---

## Local Development

### Prerequisites
- Java 17+, Maven (or included `./mvnw`)
- Node.js 20+
- Python 3.10+
- MySQL (e.g. XAMPP) with databases `auth_db`, `credential_db`, and `verification_db`

### Run Backend Services
Start in order:
1. `services/eureka-server` (`8761`)
2. `services/auth-service` (`8060`)
3. `services/credential-service` (`8051`)
4. `services/blockchain-service` (`8052`)
5. `services/verification-service` (`8053`)
6. `services/gateway_service` (`9000`)

### Run AI OCR Service
```bash
cd services/ai-service
pip install -r requirements.txt
python -m spacy download en_core_web_sm
uvicorn main:app --host 0.0.0.0 --port 8059 --reload
```

### Run Frontend
```bash
cd frontend
npm install
npm run dev
```
*(Without `VITE_API_URL`, the frontend automatically falls back to `http://<hostname>:9000`.)*

---

## Extending the Smart Contract (Solidity)

If you modify `CertificateStorage.sol`:
1. **Recompile** to generate updated `.abi` and `.bin` files:
   ```bash
   solc --abi --bin -o build/ CertificateStorage.sol
   ```
2. **Regenerate the Web3j Java wrapper**:
   ```bash
   web3j generate java -a build/CertificateStorage.abi -b build/CertificateStorage.bin -o src/main/java -p com.credencify.blockchainservice.wrapper
   ```
3. **Redeploy** to Sepolia and update `CONTRACT_ADDRESS` in Railway (or `application.properties` for local dev).

---

## API Quick Reference

All public requests go through the API Gateway (`VITE_API_URL`):

| Method | Endpoint | Description |
| :--- | :--- | :--- |
| `GET` | `/actuator/health` | API Gateway health check |
| `POST` | `/api/v1.0/login` | Authenticate user & receive JWT |
| `POST` | `/api/v1.0/register` | Register a new account |
| `GET` | `/api/certificates/find/{certificateId}` | Fetch certificate metadata from `credential_db` |
| `GET` | `/api/certificates/{certificateId}` | Verify certificate against Sepolia blockchain |
| `GET` | `/api/v1.0/verify/{certificateId}` | Full digital verification & log entry |
| `POST` | `/api/v1.0/verify/ai-audit` | Upload PDF/image for AI OCR & fraud audit |
| `GET` | `/api/v1.0/verify/logs` | Retrieve verification history logs |
| `GET` | `/api/v1.0/verify/audit-logs` | Retrieve AI OCR audit logs |
| `GET` | `/api/v1.0/verify/system-health` | Aggregate health of backend services |
