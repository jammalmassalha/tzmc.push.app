# TZMC Push App - API Documentation

This document describes the backend API endpoints used by the Flutter mobile client. The endpoints are derived from the existing Angular frontend's `ChatApiService` and `RealtimeTransportService`.

## Base URL

- **Production:** `https://www.tzmc.co.il/notify`

## Request method policy (Flutter client)

The Flutter app (Android, iOS, Web/PWA, Windows) sends **every API call as
`POST`**, including data reads. Parameters that used to travel in the query
string are now sent in the JSON request body, so user identifiers never appear
in URLs (which leak into reverse-proxy access logs, browser history and
referrer headers).

Server side, each read endpoint is registered for **both** verbs:

- `GET  <path>` – unchanged, still used by the Angular frontend.
- `POST <path>` – same handler; the JSON body is merged into `req.query`
  (scalars/arrays only, prototype-polluting keys rejected) and the response is
  returned with `Cache-Control: no-store`.

When a path already served a `POST` mutation, the read twin is mounted on a
dedicated path instead:

| Read (GET, web)                          | Read (POST, Flutter)                          |
| ---------------------------------------- | --------------------------------------------- |
| `GET /auth/session`                       | `POST /auth/session/status`                   |
| `GET /helpdesk/users`                     | `POST /helpdesk/users/list`                   |
| `GET /helpdesk/departments`               | `POST /helpdesk/departments/list`             |
| `GET /helpdesk/departments/{id}/permissions` | `POST /helpdesk/departments/{id}/permissions/list` |
| `GET /helpdesk/tickets/{id}/notes`        | `POST /helpdesk/tickets/{id}/notes/list`      |
| `GET /admin/community-groups`             | `POST /admin/community-groups/list`           |
| `GET /api/admin/secretaries`              | `POST /api/admin/secretaries/list`            |
| `GET /webhook-registry`                   | `POST /webhook-registry/list`                 |

Two endpoints intentionally stay `GET`-only, because they do not carry request
parameters that could leak and cannot be expressed as a POST body:

- `GET /stream` – Server-Sent Events fallback (streaming response).
- Uploaded media/file downloads (`/uploads/...`) fetched as binary blobs.

Mutating requests (`POST`/`PUT`/`DELETE`) also carry the acting user in the
body rather than the query string, and every non-`GET` request sends the
`X-CSRF-Token` header issued with the session (enforced server side when
`CSRF_PROTECTION_ENABLED=true`).

## Authentication

### Session Management

All authenticated endpoints use cookie-based session management with CSRF protection.

#### Check Session
```
GET /auth/session
```

**Response:**
```json
{
  "authenticated": true,
  "user": "0501234567",
  "csrfToken": "abc123..."
}
```

#### Create Session (Login)
```
POST /auth/session
Content-Type: application/json
```

**Request:**
```json
{
  "user": "0501234567"
}
```

**Response (Success - Direct Auth):**
```json
{
  "authenticated": true,
  "user": "0501234567",
  "csrfToken": "abc123..."
}
```

**Response (SMS Verification Required):**
```json
{
  "verificationRequired": true,
  "expiresInSeconds": 300
}
```

#### Request SMS Code

The server creates a missing `Subscribe` record in MySQL with `Staus=0` and
`ExeptionStatus=0`, without changing existing subscriber details. It checks
the employee directory and updates the record before sending a code. It also
writes the login code to the Google Subscribe sheet before sending the SMS.
Both writes must succeed; if the sheet write fails after the MySQL write, the
MySQL record remains and a later request can retry. If
`AUTH_CODE_REQUIRE_REGISTERED_USER=true`, the existing registration check
still applies before a record is created.

```
POST /auth/session/request-code
Content-Type: application/json
```

**Request:**
```json
{
  "user": "0501234567"
}
```

**Response:**
```json
{
  "codeSent": true,
  "expiresInSeconds": 300
}
```

#### Restricted accounts (not in the employee directory)

An account with `Staus=0` and `ExeptionStatus` blank or `0`, which is not an
active secretary (`Secretaries.Status=1`), receives `"isRestricted": true` and
may only exchange direct messages with active secretaries:

- `/contacts` lists the active secretaries only; `/groups` is empty.
- Message history is filtered to direct secretary conversations.
- Replies, typing, reactions and receipts aimed at anyone else return `403`.
- Other modules (helpdesk, shuttle, HR, password reset, edit/delete, group
  management) return `403`.
- Messages and pushes from non-secretaries are not delivered to the account.
- If the access check cannot reach the database, the request returns `503`.

Status changes apply without a new login. The server checks every request, and
the app re-reads `/auth/session` every 60 seconds, on startup and on resume.
`isRestricted` is omitted when the status cannot be determined; clients keep
their current value.

#### Verify SMS Code

Before sending the code, the server queries `USER_DETAILS_URL` and updates the
subscriber's `Staus`, `FullName`, `YearOfBirth`, `UserName`, and `EmployeeID`.
After a valid code it checks the saved status before issuing a session. The response's picture fields are not written by this
server. Directory-managed fields are not overwritten by later Subscribe sheet
syncs; `ExeptionStatus` remains independent. If the directory is unavailable,
invalid, or the database update fails, no code is sent. The Node SQL API `/user-details` implementation may itself
attempt a photo upload. Configure `USER_DETAILS_URL` to use a protected network
and preferably HTTPS.
If `USER_DETAILS_URL` is unset, the server uses the configured installation's
legacy internal endpoint at `http://10.221.120.110:3000/user-details`.

```
POST /auth/session/verify-code
Content-Type: application/json
```

**Request:**
```json
{
  "user": "0501234567",
  "code": "123456"
}
```

**Response:**
```json
{
  "authenticated": true,
  "user": "0501234567",
  "csrfToken": "abc123..."
}
```

#### Clear Session (Logout)
```
DELETE /auth/session
```

---

## Contacts & Groups

### Get Contacts
```
GET /contacts?user={username}
```

**Response:**
```json
{
  "users": [
    {
      "username": "user1",
      "fullName": "John Doe",
      "phone": "0501234567",
      "upic": "https://...",
      "status": 1
    }
  ]
}
```

### Get Groups
```
GET /groups?user={username}
```

**Response:**
```json
{
  "groups": [
    {
      "id": "group-123",
      "name": "Team Chat",
      "members": ["user1", "user2"],
      "admins": ["user1"],
      "createdBy": "user1",
      "updatedAt": 1699999999999,
      "type": "group"
    }
  ]
}
```

### Get User Chat Groups
```
GET /user-chat-groups
```

### Get Community Group Configs
```
GET /community-group-configs
```

---

## Messages

### Poll Messages
```
GET /messages?user={username}
```

**Response:**
```json
{
  "messages": [
    {
      "messageId": "msg-123",
      "sender": "user1",
      "body": "Hello!",
      "timestamp": 1699999999999,
      "groupId": null
    }
  ]
}
```

### Sync Messages and Chats (History Sync)
```
POST /messages/sync
Content-Type: application/json
```

**Request:**
```json
{
  "user": "<username>",
  "last_sync_timestamp": 0
}
```

**Response (Full Sync):**
```json
{
  "mode": "full",
  "messages": [
    {
      "messageId": "msg-123",
      "sender": "user1",
      "body": "Hello!",
      "timestamp": 1699999999999,
      "groupId": null
    }
  ],
  "chats": [
    {
      "chatId": "user1",
      "otherUser": "user1",
      "lastMessage": "Hello!",
      "lastTimestamp": 1699999999999,
      "unreadCount": 0
    }
  ],
  "last_seq": 100,
  "highest_pts": 100,
  "next_sync_timestamp": 1700000000000
}
```

**Response (Delta Sync):**
```json
{
  "mode": "delta",
  "newMessages": [],
  "updatedChats": [],
  "last_seq": 105,
  "highest_pts": 105,
  "next_sync_timestamp": 1700000050000
}
```

### Report Message Received
```
POST /messages/received
Content-Type: application/json
```

**Request:**
```json
{
  "msgId": "msg-123",
  "receivedAt": 1699999999999
}
```

### Report Messages Received (Batch)
```
POST /messages/received-batch
Content-Type: application/json
```

**Request:**
```json
{
  "entries": [
    { "msgId": "msg-123", "receivedAt": 1699999999999 },
    { "msgId": "msg-124", "receivedAt": 1699999999999 }
  ]
}
```

---

## Message Actions

### Send Direct Message
```
POST /reply
Content-Type: application/json
X-CSRF-Token: {csrfToken}
```

**Request:**
```json
{
  "user": "recipient",
  "senderName": "John Doe",
  "reply": "Hello!",
  "imageUrl": null,
  "fileUrl": null,
  "originalSender": "sender",
  "messageId": "msg-uuid"
}
```

### Send Group Message
```
POST /reply
Content-Type: application/json
X-CSRF-Token: {csrfToken}
```

**Request:**
```json
{
  "user": "recipient",
  "senderName": "John Doe",
  "reply": "Hello group!",
  "messageId": "msg-uuid",
  "groupId": "group-123",
  "groupName": "Team Chat",
  "groupMembers": ["user1", "user2"],
  "groupCreatedBy": "user1",
  "membersToNotify": ["user2"]
}
```

### Send Group Update
```
POST /group-update
Content-Type: application/json
X-CSRF-Token: {csrfToken}
```

**Request:**
```json
{
  "groupId": "group-123",
  "groupName": "New Name",
  "groupMembers": ["user1", "user2", "user3"],
  "groupCreatedBy": "user1",
  "groupAdmins": ["user1"],
  "groupUpdatedAt": 1699999999999,
  "groupType": "group",
  "membersToNotify": ["user2", "user3"]
}
```

### Send Reaction
```
POST /reaction
Content-Type: application/json
X-CSRF-Token: {csrfToken}
```

**Request:**
```json
{
  "targetMessageId": "msg-123",
  "emoji": "👍",
  "reactor": "user1",
  "reactorName": "John Doe",
  "targetUser": "user2"
}
```

### Send Typing State
```
POST /typing
Content-Type: application/json
```

**Request:**
```json
{
  "user": "user1",
  "isTyping": true,
  "targetUser": "user2"
}
```

### Send Read Receipt
```
POST /read
Content-Type: application/json
X-CSRF-Token: {csrfToken}
```

**Request:**
```json
{
  "reader": "user1",
  "sender": "user2",
  "messageIds": ["msg-123", "msg-124"],
  "readAt": 1699999999999
}
```

### Edit Message
```
POST /edit
Content-Type: application/json
X-CSRF-Token: {csrfToken}
```

**Request:**
```json
{
  "sender": "user1",
  "messageId": "msg-123",
  "body": "Edited message",
  "editedAt": 1699999999999,
  "recipient": "user2"
}
```

### Delete Message
```
POST /delete
Content-Type: application/json
X-CSRF-Token: {csrfToken}
```

**Request:**
```json
{
  "sender": "user1",
  "messageId": "msg-123",
  "deletedAt": 1699999999999,
  "recipient": "user2"
}
```

### Mark Messages Seen
```
POST /mark-seen
Content-Type: application/json
```

**Request:**
```json
{
  "user": "user1",
  "chatId": "user2"
}
```

---

## File Upload

### Upload File
```
POST /upload
Content-Type: multipart/form-data
```

Requires an authenticated session. The `/notify/upload` alias has the same
requirements. Accepted main files are images and PDFs; an optional thumbnail
must be an image. Each file is limited to 40 MiB and is content-checked before
it is accepted.

**Form Fields:**
- `file` - Main file to upload
- `thumbnail` - Optional thumbnail for images

**Response:**
```json
{
  "status": "success",
  "url": "https://...",
  "thumbUrl": "https://...",
  "type": "image"
}
```

### Upload User Profile Picture
```
POST /notify/upload/users
Content-Type: multipart/form-data
```

Requires an authenticated session.

**Form Fields:**
- `file` - Profile image file to upload
- `user` / `username` / `phone` - Optional user identifier; if supplied, it must match the authenticated session

**Response:**
```json
{
  "success": true,
  "status": "success",
  "message": "Profile picture updated successfully",
  "user": "0546799693",
  "url": "/notify/uploads/users/example.jpg",
  "upic": "/notify/uploads/users/example.jpg",
  "thumbUrl": null,
  "type": "image/jpeg"
}
```

---

## Device Registration

### Register Device
```
POST /register-device
Content-Type: application/json
```

**Request (Web Push):**
```json
{
  "username": "user1",
  "subscription": { "endpoint": "...", "keys": {...} },
  "deviceType": "Mobile",
  "platform": "Android",
  "action": "subscribe"
}
```

**Request (FCM - Mobile):**
```json
{
  "username": "user1",
  "fcmToken": "fcm-token-string",
  "deviceType": "Mobile",
  "platform": "Android",
  "action": "subscribe"
}
```

### Reset Badge
```
POST /reset-badge
Content-Type: application/json
```

**Request:**
```json
{
  "user": "user1"
}
```

---

## Realtime Transport

### SSE Stream
```
GET /stream?user={username}
Accept: text/event-stream
```

**Events:**
```
event: connected
data: {}

event: message
data: {"messageId":"msg-123","sender":"user1",...}
```

### Socket.IO
```
Server: wss://www.tzmc.co.il
Path: /notify/socket.io
Transports: [polling, websocket]
```

**Auth:**
```json
{
  "user": "username"
}
```

**Events Received:**
- `connect` - Connection established
- `chat:connected` - Chat service ready
- `chat:message` - Incoming message

**Events Sent:**
- Standard socket.io events with ack support

---

## Shuttle

### Get Employees
```
GET /shuttle/employees?user={username}
```

### Get Stations
```
GET /shuttle/stations?user={username}
```

### Submit Order
```
POST /shuttle/orders
Content-Type: application/json
```

**Request:**
```json
{
  "employee": "John Doe",
  "date": "01/01/2024",
  "dateAlt": "2024-01-01",
  "shift": "בוקר",
  "station": "Station A",
  "status": "הזמנה"
}
```

### Get User Orders
```
GET /shuttle/orders/user?user={username}&force=1
```

### Get Operations Orders
```
GET /shuttle/orders/operations?fromDate=2024-01-01&force=1
```

---

## Helpdesk

### Get User Tickets (Dashboard)
```
GET /helpdesk/tickets/user?user={username}
```

**Response:**
```json
{
  "result": "success",
  "ongoing": [...],
  "past": [...],
  "assigned": [...],
  "myRole": { "role": "Editor", "department": "IT" },
  "editorTickets": [...],
  "handlers": [...]
}
```

### Create Ticket
```
POST /helpdesk/tickets
Content-Type: application/json
```

**Request:**
```json
{
  "department": "מערכות מידע",
  "title": "Issue title",
  "description": "Issue description"
}
```

### Update Ticket Status
```
PUT /helpdesk/tickets/{id}/status
Content-Type: application/json
```

**Request:**
```json
{
  "status": "in_progress"
}
```

### Get Ticket History
```
GET /helpdesk/tickets/{id}/history
```

### Get Ticket Notes
```
GET /helpdesk/tickets/{id}/notes
```

### Add Ticket Note
```
POST /helpdesk/tickets/{id}/notes
Content-Type: application/json
```

**Request:**
```json
{
  "note_text": "Note content"
}
```

---

## Utilities

### Get Version
```
GET /version
```

**Response:**
```json
{
  "version": "1.74",
  "notes": ["Bug fixes", "New features"]
}
```

### Client Log
```
POST /log
Content-Type: application/json
```

**Request:**
```json
{
  "event": "app_open",
  "payload": { "platform": "android" },
  "user": "user1",
  "timestamp": 1699999999999
}
```

---

## Error Responses

All endpoints may return error responses:

**400 Bad Request:**
```json
{
  "message": "מספר טלפון לא תקין"
}
```

**401 Unauthorized:**
```json
{
  "message": "קוד האימות שגוי או פג תוקף"
}
```

**403 Forbidden:**
```json
{
  "message": "המשתמש אינו מורשה"
}
```

**429 Too Many Requests:**
```json
{
  "message": "יותר מדי ניסיונות",
  "retryAfterSeconds": 60
}
```

**500 Internal Server Error:**
```json
{
  "message": "שגיאת שרת"
}
```
