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
`backend/migrations/07-analytics-activity.sql` and
`backend/migrations/09-analytics-client-platform.sql`, and
`backend/migrations/10-analytics-client-events.sql`, and
`backend/migrations/11-analytics-client-outbox.sql`,
`backend/migrations/12-analytics-push-attempts.sql`, and
`backend/migrations/13-analytics-http-health.sql`, and
`backend/migrations/14-analytics-worker-heartbeats.sql`, and
`backend/migrations/15-analytics-upload-scans.sql` before starting the server.
`backend/migrations/08-analytics-indexes.sql` adds query indexes; apply it
during a maintenance window after the subscriber, message and helpdesk tables
exist, since indexing large tables may take time.
`ANALYTICS_ADMIN_USER_IDS` is a comma-separated allowlist; if unset it defaults
to `0546799693,0505203520` (an empty value denies everyone). Authenticated
session responses provide the client navigation capability; missing or
unverifiable capabilities deny access. The server independently checks the
validated session, the allowlist and account restrictions on each dashboard
request. An unavailable audit store denies access.
Live dashboards also receive a payload-free Socket.IO invalidation every
30 seconds when connected. Each fanout rechecks the allowlist, account
restriction and original socket session; polling remains the fallback.
The optional MySQL integration test runs when `ANALYTICS_TEST_MYSQL_URL` points
to a disposable test database; it creates connection-scoped temporary tables.
For a local Unix socket, also set `ANALYTICS_TEST_MYSQL_SOCKET`. Without the URL,
the test is skipped.

The `/api/admin/dashboard/summary`, `/timeseries`, `/breakdowns`,
`/message-heatmap`, `/failed-resets`, `/stuck-outbox`, `/workers`, `/worker-heartbeats`, `/user-activity`, `/http-errors` and
`/audit/export` endpoints audit each request. Most accept `range=today|7d|30d|custom`
with inclusive `start` and `end` dates (`YYYY-MM-DD`) for custom ranges, bounded
to 366 days. `/user-activity` additionally requires `userId`; `/audit/export`
accepts `format=json|csv`. `/stuck-outbox` and `/workers` report current state
and do not accept date filters. Ranges use UTC; registration timestamps are
interpreted as UTC. Subscriber status counts are current, not historical.
The registration delta compares the selected period with the immediately
preceding UTC period of equal length; a zero previous count has no percentage.

Activity and login-method counts start only after the activity migration and
deployment; older activity cannot be reconstructed. Message receipt counts are
per stored message record, not per recipient, and tickets, resets and shuttle
breakdowns are cohorts created during the selected range. A missing source is
reported as unavailable, never as zero. The breakdown response and client
exports also identify requested metrics not currently collected: pending or
suspended users, dormant high-value users, iPad-specific counts, push delivery
and open rates, broadcast messages separately from grouped messages, stale
threads, AI deflection, abandoned resets, shuttle cancellations/no-shows/
utilization, and offline sync conflicts. These are not
zero-valued metrics; they require reliable sources or additional instrumentation.

Platform breakdowns count distinct authenticated users reporting each platform
in the selected period, starting after deployment and migration 09. A user can
appear under more than one platform, and iPads are included in iOS. These are
client-reported platforms, not device counts; older clients do not report them.
App-version counts likewise reflect distinct reporting users per version in the
selected period, not installs; versions unavailable to the client are omitted.
The version and helpdesk department breakdowns show up to 100 groups; the
department counts describe tickets created in the selected period.
Reset latency is the mean from request creation to the recorded successful AD
status update, excluding missing or negative timings. The average is omitted
when no valid samples exist; AD error codes reflect failed requests in the
selected cohort.
Scanner counts are successfully reported online barcode detections and OCR
completions after migration 10. Only the event type and a random id are sent;
the scanned barcode, recognized text and image are never included. Offline
or failed reports are not replayed and therefore are not included.
Push counts start after migration 12 and represent FCM and web-push attempt
results through the main server path, including retries. Accepted means the
push provider accepted an attempt, not that a device received or opened it.
Web-push failures also include skipped subscription attempts; only FCM token
pruning is measured. Standalone worker sends and failed telemetry writes are
not included. Flutter additionally reports foreground FCM receipts and opens
while an authenticated session and network are available; these reports omit
notification contents and are not replayed. Background receipts, browser
service-worker events and opens before authentication are not measured, so
these counts do not represent total delivery or a valid CTR.
HTTP health counts completed responses from instrumented server processes,
including static and dashboard requests. Latencies are bucket upper bounds,
not exact percentiles; values above 10 seconds are reported as greater than
10 seconds. Aborted and still-open responses are excluded. Batches flush every
30 seconds; crashes, buffer exhaustion, failed writes or ambiguous retries may
lose or duplicate measurements. The error feed contains up to 100 HTTP 5xx
responses, their generated correlation IDs, methods and statuses, not error
messages, URLs, request bodies or user identifiers.
Median read latency uses message rows sent during the selected period with
valid nonnegative send-to-read timestamps, rounded to milliseconds; its sample
count excludes unread rows and rows with invalid timestamps. Group rows are
not individual recipient receipts.
Stickiness is current UTC DAU divided by current UTC MAU, expressed as a
rounded percentage; it is omitted when MAU is zero.
Shuttle sync latency is the mean creation-to-sync time for successfully synced
orders created in the selected range. Backlog counts and oldest age are current
snapshots across all orders, not historical values for the selected range.
Recorded shuttle operation booking and cancellation submissions count the
standard status values sent by the current clients in the selected period. They
are submission counts, not unique bookings or confirmed cancellations:
retries may be counted more than once, other status values are excluded, and
the optional database backup can miss submissions accepted by Google Sheets.
Helpdesk timing percentiles use nearest-rank p50/p90 for tickets created in the
selected period. First-note timing uses the first note by someone other than
the creator; it is a proxy, not necessarily the first response in another
channel. Resolution timing uses the latest recorded terminal transition for
currently terminal tickets, using current department status definitions.
Missing or failed history writes and later status-definition changes can make
the samples incomplete.
The registration cards for today, the last seven days and the last 30 days
use UTC calendar days including today, regardless of the selected period.
Message records without a group ID are not necessarily one-to-one messages:
older or incomplete records may also be missing that identifier.
The platform filter applies only to reporting-platform and app-version
counts. The helpdesk department filter applies only to helpdesk status, SLA,
first-note and resolution metrics; the department breakdown remains unfiltered.
Other sections cannot be attributed reliably and remain unfiltered. Both
filters are recorded in the dashboard audit log.
Helpdesk SLA risk is unavailable unless both
`ANALYTICS_HELPDESK_SLA_TARGET_MINUTES` and
`ANALYTICS_HELPDESK_SLA_RISK_MINUTES` are configured as positive whole minutes,
with the risk window no larger than the target. For open tickets created in the
selected period, “at risk” means within that window before the target, and
“overdue” means at or past the target. This is a global elapsed-time policy,
not a department-specific or business-hours SLA.
Upload inspection counts start after migration 15 and cover file-content
validation through the main server upload paths, including thumbnails.
Rejected files are deleted, not quarantined; preliminary type rejections are
not counted. Percentages use completed inspections (passed plus rejected),
excluding inspection errors. Byte totals include only reports with a known
size. Data is buffered and can be lost on crashes, buffer exhaustion or failed
writes, or duplicated after ambiguous retries.
Password-reset pending-past-expiry counts are a snapshot of still-stored,
incomplete requests; cleanup can delete expired rows, and this is not proof
that a user abandoned the flow.
Shuttle operations counts cover only orders recorded in the MySQL backup
table. The direct Google Sheets submission can succeed even if that backup
write fails. Its sync status describes the database outbox, not the original
Sheets submission. Cancellations, no-shows and shift capacity are not captured
reliably by these tables and are not inferred.
To show live async-worker Redis metrics, set `ANALYTICS_WORKER_REDIS_URL` to
the Redis instance used by those workers. It may differ from `REDIS_URL`.
The dashboard reads only the `message-events` / `websocket-group` stream and
the default `bull:fcm-notifications` queue. Missing Redis, group or queue is
shown as unavailable; stream lag is omitted when Redis cannot determine it.
Queue counts are current snapshots, not period totals. Delayed jobs can include
scheduled jobs as well as retries, and retained failed jobs depend on queue
cleanup. No message content, tokens or job payloads are read.
The standalone FCM and WebSocket worker scripts and the worker manager
(when a database pool is configured) report process heartbeats
every 30 seconds; reports are considered fresh for 90 seconds. A heartbeat
does not prove a worker is processing jobs. The dashboard lists at most 100
instances seen in the last 30 days; old database rows are not automatically
deleted. Shuttle worker status is shown separately.
Client outbox totals are snapshots reported by authenticated installations:
pending and retrying totals include only reports from the last 10 minutes.
Stale reports are counted separately for the prior 30 days. Offline devices
and devices that have not reported are not included, and the same installation
can temporarily have separate reports when different accounts use it.

The message heatmap groups message records by UTC weekday (Monday first) and
hour. Password reset stage counts are current flags for the selected creation
cohort, not sequential conversion rates.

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
