# PDF & CamScanner SaaS Platform

Cross-platform **Android & iOS** PDF + Document Scanner app with a **FastAPI SaaS backend** and **Next.js Admin Panel**.

## Project Structure

- `mobile/` — Flutter app (Android & iOS): Camera scanner, on-device PDF tools, cloud sync, AI Chat/OCR.
- `backend/` — FastAPI SaaS API: Auth, subscription/credit tracking, cloud OCR, AI PDF intelligence, and PDF processing.
- `admin/` — Next.js Admin Dashboard: Manage users, subscriptions, AI/OCR credits, and analytics.

## Quick Start (Backend + Admin)

```bash
docker-compose up --build
```

- Backend API: http://localhost:8000/docs
- Admin Panel: http://localhost:3000

## Mobile App (Flutter)

```bash
cd mobile
flutter pub get
flutter run
```
