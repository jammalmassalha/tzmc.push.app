# TZMC Push App

Real-time push notification and messaging platform for the TZMC community. Built with a Node.js/Express backend, Angular 21 frontend, MySQL for persistence, and Redis for message queuing.

## Architecture

```
┌─────────────────────────────────────────────────────────┐
│  Frontend (Angular 21 PWA)                              │
│  • Signal-based state management (ChatStoreService)     │
│  • Realtime: WebSocket → SSE → Polling fallback         │
│  • IndexedDB persistence (Dexie.js)                     │
│  • Angular Material + Tailwind CSS                      │
└────────────────────┬────────────────────────────────────┘
                     │  HTTP / WebSocket / SSE
┌────────────────────▼────────────────────────────────────┐
│  Backend (Node.js + Express)                            │
│  server.js ── Controllers ── TypeScript Services        │
│  • Auth, Message, Shuttle, Helpdesk controllers         │
│  • Session (JWE tokens), Notification (web-push)        │
│  • Upload security (worker-thread scanning)             │
└────┬───────────────────────────────────┬────────────────┘
     │                                   │
┌────▼─────┐                      ┌──────▼──────┐
│  MySQL   │                      │   Redis     │
│  Logs,   │                      │  Message    │
│  State,  │                      │  queues,    │
│  Helpdesk│                      │  pub/sub    │
└──────────┘                      └─────────────┘
```

## Prerequisites

- **Node.js** 20+
- **MySQL** 8.0+
- **Redis** 7+ (optional – app degrades gracefully without it)

Or simply use **Docker** (see below).

## Quick Start

### 1. Clone and install

```bash
git clone https://github.com/jmassalha/tzmc.push.app.git
cd tzmc.push.app

# Root dependencies (backend runtime)
npm install

# Frontend dependencies
cd frontend && npm install && cd ..
```

### 2. Configure environment

```bash
cp backend/.env.example .env
# Edit .env and fill in all required values
```

See [Environment Variables](#environment-variables) for details.

### 3. Build

```bash
# Backend TypeScript services
npm run build:backend

# Frontend production build
cd frontend && npx ng build --configuration production && cd ..
```

### 4. Run

```bash
npm start
# Server runs on http://localhost:3000
```

## Docker (Recommended for Local Dev)

```bash
# Copy and edit your .env
cp backend/.env.example .env

# Start MySQL, Redis, and the app
docker compose up -d

# View logs
docker compose logs -f app
```

## Scripts

| Command | Description |
|---------|-------------|
| `npm start` | Start the backend server |
| `npm run build:backend` | Compile backend TypeScript to `backend/dist/` |
| `cd frontend && npm start` | Angular dev server at `localhost:4200` |
| `cd frontend && npx ng build` | Production frontend build |
| `cd frontend && npx ng test --watch=false` | Run frontend unit tests (vitest) |

### Subscribe sheet sync

The server syncs the `Subscribe` sheet to MySQL at startup and every five minutes.
To trigger it manually, send `POST /subscribe/sync` with the `x-admin-token`
header set to `APP_SERVER_TOKEN`. The response reports the number of sheet rows
processed, or HTTP 500 on failure; inspect `[SUBSCRIBE-SYNC]` logs for details.
Pages are committed separately, so a failed run may have applied earlier pages.
The sync updates sheet-managed fields including exception status and 2FA; it
preserves directory-managed status and identity fields.

## Environment Variables

Copy `backend/.env.example` to `.env` in the project root. Required variables:

| Variable | Description |
|----------|-------------|
| `GEMINI_API_KEY` | Google Gemini API key for the accreditation and IT Helpdesk agents (create one at [Google AI Studio](https://aistudio.google.com/app/apikey)) |
| `GOOGLE_SHEET_URL` | Google Apps Script endpoint for contacts |
| `APP_SERVER_TOKEN` | Shared secret for server-to-server auth |
| `CHECK_QUEUE_SERVER_TOKEN` | Token for queue-check endpoint |
| `LOGS_DB_HOST` | MySQL host |
| `LOGS_DB_PORT` | MySQL port (default `3306`) |
| `LOGS_DB_USER` | MySQL user |
| `LOGS_DB_PASSWORD` | MySQL password |
| `LOGS_DB_NAME` | MySQL database name |
| `SESSION_SIGNING_SECRET` | Secret for session token signing |
| `SESSION_JWE_SECRET` | Secret for session token encryption |
| `VAPID_PUBLIC_KEY` | VAPID public key for web push |
| `VAPID_PRIVATE_KEY` | VAPID private key for web push |

Optional variables: `REDIS_URL`, `LOGS_BACKUP_SHEET_URL`, `SHUTTLE_USER_ORDERS_URL`, `WEBHOOK_REGISTRY_JSON`.

### Executive activity dashboard

Apply `backend/migrations/06-analytics-audit.sql` and
`backend/migrations/07-analytics-activity.sql` before starting the server.
`backend/migrations/08-analytics-indexes.sql` adds query indexes; apply it
during a maintenance window after the subscriber, message and helpdesk tables
exist, since indexing large tables may take time.
`ANALYTICS_ADMIN_USER_IDS` is a comma-separated allowlist; if unset it defaults
to `0546799693,0505203520` (an empty value denies everyone). Authenticated
session responses provide the client navigation capability; missing or
unverifiable capabilities deny access. The server independently checks the
validated session, the allowlist and account restrictions on each dashboard
request. An unavailable audit store denies access.

The `/api/admin/dashboard/summary`, `/timeseries`, `/breakdowns`,
`/failed-resets`, `/stuck-outbox`, `/workers`, `/user-activity` and
`/audit/export` endpoints audit each request. Most accept `range=today|7d|30d|custom`
with inclusive `start` and `end` dates (`YYYY-MM-DD`) for custom ranges, bounded
to 366 days. `/user-activity` additionally requires `userId`; `/audit/export`
accepts `format=json|csv`. `/stuck-outbox` and `/workers` report current state
and do not accept date filters. Ranges use UTC; registration timestamps are
interpreted as UTC. Subscriber status counts are current, not historical.

Activity and login-method counts start only after the activity migration and
deployment; older activity cannot be reconstructed. Message receipt counts are
per stored message record, not per recipient, and tickets, resets and shuttle
breakdowns are cohorts created during the selected range. A missing source is
reported as unavailable, never as zero. Other requested operational telemetry,
including platform, push-open, scanner, SLA and API latency data, is not yet
collected.

`CORS_ALLOWED_ORIGINS` is a comma-separated list of exact browser origins
allowed to call the API with credentials. It defaults to the TZMC web app
domains. Keep it separate from `ALLOWED_HOSTS`: the latter validates incoming
request and forwarded host headers. If the deployed web app uses another
hostname, add its full origin (for example `https://app.example.org`) and
restart the backend.

### IT Helpdesk Agent

The IT Helpdesk Agent is available to Helpdesk Admins and users assigned to the
`מערכות מידע` department. It searches resolved/closed tickets in that department
and `.md`, `.txt`, `.docx`, and `.pdf` knowledge files in
`uploads/IT-Helpdesk-Knowledge/`. PNG, JPEG, GIF, and WebP files are sent to
Gemini as visual context; scanned PDFs with no extractable text are also sent
visually. Add approved troubleshooting guidance to that directory; the
directory is created when the agent first runs. Knowledge documents are limited
to 8 MB each (images 4 MB), with at most eight visual files per request.
Extracted text and the question have detected email addresses and phone numbers
redacted before being sent to Gemini; text inside image pixels is not locally
redacted, so do not place sensitive personal information in image files. The
agent only provides troubleshooting suggestions and does not run commands or
modify tickets. Configure `GEMINI_API_KEY` and restart the backend to enable it.

## Project Structure

```
.
├── server.js                   # Main backend entry point
├── backend/
│   ├── controllers/            # Express route handlers (JS)
│   ├── middleware/              # Express middleware (JS)
│   └── src/services/           # TypeScript service layer
├── frontend/                   # Angular 21 standalone app
│   └── src/app/
│       ├── core/services/      # ChatStoreService, API, transport
│       └── features/chat/      # Chat UI components & dialogs
├── .github/workflows/ci.yml   # CI pipeline
├── Dockerfile                  # Container build
└── docker-compose.yml          # Local dev stack
```

## CI / CD

GitHub Actions runs on every PR and push to `main`:
- **Backend**: TypeScript compilation check
- **Frontend**: Type-check → Production build → Unit tests

## License

ISC
