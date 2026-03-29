# 🔐 Secure Payment API — AWS Digital Signature & Audit Pipeline

A production-grade secure payment API built on AWS that uses **KMS asymmetric digital signatures** to ensure payment integrity and **serverless audit logging** for regulatory compliance.

> **Built entirely via AWS CLI** — no console clicks. Fully reproducible with `deploy.sh` and `cleanup.sh`.

---

## 📐 Architecture

```
                          ┌──────────┐
                          │ AWS KMS  │
                          │ RSA 2048 │
                          └────┬─────┘
                               │ Sign / Verify
                               │
┌────────┐    POST    ┌────────┴───────┐   Signed Req   ┌─────────────┐
│ Client ├───────────►│ API Gateway    ├───────────────►│ API Gateway │
│  App   │◄───────────┤ + Lambda(Sign) │◄───────────────┤ + Lambda    │
└────────┘  Response  └───────┬────────┘   Response     │  (Verify)   │
                              │                         └─────────────┘
                              │ Logs                        [Bank Side]
                              ▼
                     ┌─────────────────┐
                     │ Kinesis Data    │
                     │ Firehose        │
                     └────────┬────────┘
                              │
                              ▼
                     ┌─────────────────┐      ┌──────────────┐
                     │   Amazon S3     │◄─────┤ AWS Glue     │
                     │ (Payment Logs)  │      │ Crawler      │
                     └────────┬────────┘      └──────┬───────┘
                              │                      │
                              │              ┌───────▼───────┐
                              │              │ Glue Data     │
                              │              │ Catalog       │
                              │              └───────┬───────┘
                              │                      │
                              ▼                      ▼
                     ┌─────────────────────────────────────┐
                     │         Amazon Athena               │
                     │    (SQL queries on payment logs)    │
                     └─────────────────────────────────────┘
                                      │
                                      ▼
                                 [ Auditors ]
```

---

## 🛡️ Security Features

| Feature | Implementation | Why It Matters |
|---------|---------------|----------------|
| **Digital Signatures** | KMS RSA_2048 asymmetric key with RSASSA_PKCS1_V1_5_SHA_256 | Ensures payment integrity — any tampering is detected |
| **Key Protection** | Private key never leaves KMS HSM (FIPS 140-2 Level 3) | Even AWS employees cannot access the key material |
| **Least Privilege IAM** | Separate roles per service, scoped to specific resource ARNs | No wildcard permissions — PCI-DSS compliant |
| **Tamper Detection** | Signature verification fails if even 1 bit is modified | Prevents man-in-the-middle attacks on payment amounts |
| **Audit Trail** | Every transaction logged via Firehose → S3 | Regulatory compliance (RBI, PCI-DSS) |
| **Serverless SQL Audit** | Athena queries directly on S3 logs | Cost-effective audit without maintaining a database |

---

## 🏗️ AWS Services Used

| Service | Role in Architecture |
|---------|---------------------|
| **AWS KMS** | Asymmetric key pair (RSA 2048) for sign/verify operations |
| **AWS Lambda** | Two functions — `PaymentSign` (signs requests) and `PaymentVerify` (verifies signatures) |
| **Amazon API Gateway** | REST API with Lambda Proxy Integration — exposes `/sign` and `/verify` endpoints |
| **Amazon Kinesis Data Firehose** | Real-time streaming of payment logs to S3 with 60-second buffering |
| **Amazon S3** | Durable storage for payment transaction logs, auto-partitioned by year/month/day/hour |
| **AWS Glue** | Crawler auto-detects schema from S3 JSON logs → creates Data Catalog table |
| **Amazon Athena** | Serverless SQL engine to query payment logs for audit and analysis |
| **AWS IAM** | Least-privilege roles for Lambda, Firehose, and Glue Crawler |

---

## 🚀 Quick Start

### Prerequisites

- AWS CLI configured (`aws configure`)
- AWS Account with appropriate permissions
- Region: `ap-south-1` (Mumbai) — configurable in scripts
- Bash shell (macOS/Linux)

### Deploy

```bash
chmod +x deploy.sh cleanup.sh
./deploy.sh
```

The script outputs:
- API Gateway URLs for `/sign` and `/verify`
- KMS Key ID
- Test commands ready to copy-paste

### Test — Sign a Payment

```bash
curl -s -X POST "https://<API_ID>.execute-api.ap-south-1.amazonaws.com/dev/sign" \
  -H "Content-Type: application/json" \
  -d '{"amount": 5000, "from": "shashank", "to": "rajesh", "currency": "INR"}'
```

### Test — Verify (Genuine Request)

```bash
curl -s -X POST "https://<API_ID>.execute-api.ap-south-1.amazonaws.com/dev/verify" \
  -H "Content-Type: application/json" \
  -d '{"message": {...}, "signature": "...", "algorithm": "...", "key_id": "..."}'
```

**Result:** `{ "verified": true, "status": "APPROVED" }`

### Test — Tamper Detection

Change the amount from `5000` to `50` in the verify request while keeping the same signature.

**Result:** `{ "verified": false, "status": "REJECTED" }` — KMS detects the tampered payload!

### Audit Query (after sending requests)

```bash
# Run Glue Crawler to detect schema
aws glue start-crawler --name PaymentLogsCrawler

# Wait 1-2 minutes, then query with Athena
aws athena start-query-execution \
  --query-string "SELECT * FROM payment_api_db.payment_logs LIMIT 10;" \
  --result-configuration "OutputLocation=s3://athena-results-<ACCOUNT_ID>/"
```

### Cleanup

```bash
./cleanup.sh
```

Deletes **all** resources. KMS key is scheduled for deletion after 7 days (AWS minimum). No billing impact.

---

## 📂 Project Structure

```
payment-api-lab/
├── deploy.sh                    # One-click full deployment
├── cleanup.sh                   # One-click full teardown
├── README.md                    # This file
├── lambda-sign/
│   └── index.py                 # Lambda: Sign payment requests using KMS
├── lambda-verify/
│   └── index.py                 # Lambda: Verify digital signatures
├── lambda-trust-policy.json     # IAM trust policy for Lambda
├── kms-policy.json              # KMS sign/verify permissions
├── firehose-trust-policy.json   # IAM trust policy for Firehose
├── firehose-s3-policy.json      # S3 write permissions for Firehose
├── firehose-lambda-policy.json  # Firehose put permissions for Lambda
├── glue-trust-policy.json       # IAM trust policy for Glue
├── glue-s3-policy.json          # S3 read permissions for Glue
└── .gitignore
```

---

## 💡 Key Concepts for Interviews

### Why Asymmetric Keys (not Symmetric)?

Symmetric keys use the **same key** for both signing and verifying. This means the verifier (bank) needs access to the same key — a security risk. With asymmetric keys, the **private key signs** (never leaves KMS) and the **public key verifies** (can be shared safely).

### Why Lambda Proxy Integration?

`AWS_PROXY` integration passes the **entire HTTP request** (headers, body, query params) to Lambda, giving full control over request processing. The alternative (`AWS` integration) requires mapping templates in API Gateway — more complex and less flexible.

### Why Firehose over Direct S3 Writes?

Direct `s3:PutObject` from Lambda creates one S3 object per request — expensive at scale (millions of transactions = millions of PUT requests). Firehose **buffers** data (1 MB or 60 seconds) and batches writes, dramatically reducing costs.

### Why Glue Crawler + Athena over a Database?

A traditional database (RDS, DynamoDB) requires provisioning, scaling, and maintenance. Athena is **serverless** — no infrastructure to manage, pay only per TB scanned. For audit use cases (infrequent but heavy queries), this is 10-100x cheaper.

---

## 🔄 Reproducibility

This project follows **Infrastructure as Code** principles:

```
Need to practice? → ./deploy.sh  → Everything created in ~2 minutes
Done practicing?  → ./cleanup.sh → Everything deleted, zero cost
Want to redo?     → ./deploy.sh  → Fresh environment, same setup
```

---

## 📝 License

This project is for educational purposes — built as part of AWS Skill Builder lab practice.
# Secure-Payment-API
