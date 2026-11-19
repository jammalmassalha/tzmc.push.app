# Password Reset AD Server Integration - Summary

## Overview

You now have two new APIs that allow an Active Directory-connected server to manage password reset requests from your main application server.

## 🔄 What's New (Updated)

### New Fields in API Response

The Get New Requests API now returns **three additional fields** for better Windows AD integration:

1. **`username`** - Windows username from Subscribe table (e.g., 'gamal.massalha')
2. **`full_name`** - Full name from Subscribe table 
3. **`password`** - Plaintext password for Windows AD password update

These fields allow the AD server to:
- Use the actual Windows username for AD lookups
- Display user information in logs
- Directly apply the user's password to their Windows AD account

### Two APIs

#### 1️⃣ **Get New Requests** (API 1)
- **Endpoint**: `GET /notify/reset-password/ad/get-new-requests`
- **Purpose**: Fetch pending password reset requests ready for Windows AD update
- **Authentication**: Query parameter `token=APP_SERVER_TOKEN`
- **Response**: List of requests with **username**, **full_name**, and **password** fields
- **Used by**: AD-connected server to fetch work items

#### 2️⃣ **Update Request Status** (API 2)
- **Endpoint**: `POST /notify/reset-password/ad/update-status`
- **Purpose**: Report the result of Windows AD password update attempt
- **Authentication**: JSON body parameter `token=APP_SERVER_TOKEN`
- **Request Body**: `{ token, requestId, status, response, adServer }`
- **Used by**: AD-connected server to report results

---

## How It Works

```
┌─────────────────┐          ┌──────────────────────┐          ┌────────────────────┐
│   User App      │          │   Main Server        │          │  AD-Connected      │
│                 │          │  (tzmc.app)          │          │  Server (AD)       │
└────────┬────────┘          └──────────┬───────────┘          └────────┬───────────┘
         │                              │                               │
    1. User submits                    │                               │
       password reset                  │                               │
         │─────────────────────────────>│                               │
         │                         Stores in DB                         │
         │                         Status: VERIFIED                     │
         │                              │                               │
    2. User checks                      │   Polls for                   │
       status                           │   new requests                │
         │<──────────────────────────────│<──────────────────────────────│
         │                              │   API 1: GET new requests
         │                              │   Returns: [req1, req2, ...]
         │                              │
         │                         (Off screen)                         │
         │                         AD server attempts                    │
         │                         Windows AD update                     │
         │                              │                               │
         │                              │   API 2: Update status
         │                              │<──────────────────────────────│
         │                              │   Body: {
         │                              │     requestId: 123,
         │                              │     status: "SUCCESS",
         │                              │     response: "..."
         │                              │   }
         │                         Updates status                        │
         │                         Logs audit entry                      │
         │                              │
    3. Final status                     │
       ready                            │
         │<──────────────────────────────│
         │                              │
```

---

## Setup Checklist

### ✅ Main Server (tzmc.app) - Already Done

```json
{
  "✓": "Service methods added to PasswordResetService",
  "✓": "Two new authenticated endpoints created",
  "✓": "Database audit logging configured",
  "✓": "Code committed to main branch",
  "✓": "Full documentation provided"
}
```

### 📋 AD Server - Your Action Items

```bash
Step 1: Get authentication token
├─ From main server .env file: APP_SERVER_TOKEN=...

Step 2: Configure AD server
├─ Create .env with:
│  - MAIN_SERVER_URL=https://tzmc.app
│  - AD_SERVER_TOKEN=<token from main server>
│  - AD_SERVER_ID=AD-SERVER-01
│  - POLL_INTERVAL=300000

Step 3: Implement worker
├─ PowerShell script (provided in Quick Start)
├─ Or custom implementation in your language
├─ Calls API 1 to fetch requests
├─ Updates Windows AD passwords
├─ Calls API 2 to report status

Step 4: Test
├─ curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=..."
├─ curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" ...

Step 5: Deploy
├─ Windows Scheduled Task
├─ Or continuous service (NSSM, systemd, etc.)
└─ Monitor for errors
```

---

## API Quick Reference

### API 1: Get New Requests

```bash
# Request
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN&limit=50&offset=0"

# Response (200 OK)
{
  "result": "success",
  "data": [
    {
      "id": 123,
      "user_id": "0546799693",
      "username": "gamal.massalha",
      "full_name": "Gamal Massalha",
      "request_type": "VERIFY_YEAR",
      "status": "VERIFIED",
      "windows_update_status": null,
      "password": "NewP@ssw0rd!",
      "created_at": "2026-11-19T10:00:00Z",
      "attempt_count": 1
    }
  ],
  "pagination": {
    "limit": 50,
    "offset": 0,
    "total": 125,
    "hasMore": true
  }
}

# Error (401 Unauthorized)
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}
```

### API 2: Update Request Status

```bash
# Request
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 123,
    "status": "SUCCESS",
    "response": "Password updated in Windows AD",
    "adServer": "AD-SERVER-01"
  }'

# Response (200 OK)
{
  "result": "success",
  "data": {
    "id": 123,
    "user_id": "0546799693",
    "status": "COMPLETED",
    "windows_update_status": "SUCCESS",
    "updated_at": "2026-11-19T10:15:30Z"
  },
  "message": "Request status updated to SUCCESS"
}

# Error (401 Unauthorized)
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}

# Error (404 Not Found)
{
  "error": "Request not found",
  "message": "Request ID not found or not in VERIFIED status"
}
```

---

## Status Flow

```
User Browser                    Main Server              AD Server
     │                               │                        │
     ├─ Submit Password Reset ──────>│                        │
     │                          Request created              │
     │                          Status: PENDING              │
     │                               │                        │
     ├─ Verify Birth Year ──────────>│                        │
     │                          Status: VERIFIED             │
     │                               │                        │
     └─ Check Status ───────────────>│                        │
                                     │<─ Fetch Requests ──────┤
                                     │  (API 1 GET)           │
                                     │                   Process in AD
                                     │                   Update password
                                     │  Update Status ───────>│
                                     │  (API 2 POST)          │
                                 Status: COMPLETED
     │<────── Status: COMPLETED ─────┤
     │

Possible Status Values:
├─ PENDING - Request created, waiting for verification
├─ VERIFIED - Birth year verified, waiting for AD update
├─ IN_PROGRESS - AD server is processing
├─ COMPLETED - Successfully updated in Windows AD
├─ FAILED - Update failed, can be retried
└─ EXPIRED - Request older than 24 hours (auto-cleanup)
```

---

## Example: PowerShell Implementation

A complete PowerShell script is provided in `AD_SERVER_QUICK_START.md`. Here's the core logic:

```powershell
# 1. Fetch new requests
$requests = Get-NewRequests -Token $token -Limit 50

# 2. For each request:
foreach ($req in $requests.data) {
    try {
        # 3. Get AD user
        $adUser = Get-ADUser -Identity $req.user_id
        
        # 4. Generate new password
        $newPassword = GeneratePassword
        
        # 5. Update in Windows AD
        Set-ADAccountPassword -Identity $adUser -NewPassword $newPassword -Reset
        
        # 6. Report success
        Update-RequestStatus -RequestId $req.id -Status "SUCCESS"
    }
    catch {
        # Report failure
        Update-RequestStatus -RequestId $req.id -Status "FAILED" -Response $_
    }
}
```

---

## Security Details

### Token-Based Authentication
- **Shared secret**: `APP_SERVER_TOKEN` (32+ bytes, random)
- **Generation**: `openssl rand -hex 32`
- **Storage**: 
  - Main server: `.env` file (never commit)
  - AD server: `.env` file (never commit)
- **Validation**: Token must match exactly, case-sensitive
- **Transport**: HTTPS only (never HTTP)

### Request Validation
Every request is validated:
- ✓ Valid token signature
- ✓ Request exists in database
- ✓ Request in correct state (VERIFIED)
- ✓ Request hasn't expired (24-hour TTL)

### Audit Logging
Every operation logged:
- ✓ What action (create, update, delete)
- ✓ When it happened (timestamp)
- ✓ Who did it (AD server ID)
- ✓ What changed (before/after status)
- ✓ Details (error messages, response)

### Data Protection
- ✓ Passwords encrypted AES-256-GCM
- ✓ Encryption key 32-byte random
- ✓ Unique IV per password
- ✓ Authentication tag validates integrity
- ✓ No plaintext passwords in logs

---

## Documentation Files

| File | Purpose |
|------|---------|
| `AD_SERVER_INTEGRATION_API.md` | 📖 Complete API documentation with all details |
| `AD_SERVER_QUICK_START.md` | 🚀 Quick start guide with PowerShell example |
| This file | 📋 Summary and overview |

---

## Common Questions

### Q: Where do I get the authentication token?

A: From the main server's `.env` file:
```bash
grep APP_SERVER_TOKEN /path/to/.env
```

If not set, generate one:
```bash
openssl rand -hex 32
```

Then add to main server `.env` and restart.

### Q: How often should my AD server poll?

A: Every 5 minutes is good:
- Frequent enough to process quickly
- Infrequent enough to not overload
- Adjust based on your request volume

### Q: What if the AD update fails?

A: 
1. Report `status: "FAILED"` with error message
2. Request stays in VERIFIED state
3. Next poll will re-fetch it
4. AD server can retry with backoff

### Q: How long are requests kept?

A: 
- 24 hours from creation
- Auto-cleanup runs hourly
- Audit logs kept indefinitely

### Q: Can multiple AD servers poll simultaneously?

A: Yes, but:
- Each reports back its own result
- Use different `adServer` ID for each
- Avoid duplicate processing with locking

### Q: What if I want to implement in a different language?

A: 
1. Read the full API documentation
2. Implement HTTP client for GET and POST
3. Handle JSON request/response
4. Validate token in body/params
5. Loop until `pagination.hasMore = false`

---

## Monitoring & Alerting

### Metrics to Track
```
- Requests processed per hour
- Success vs failure rate
- Average processing time
- Age of oldest pending request
- API response times
```

### Alerts to Set
```
⚠️ No requests processed in 24 hours
⚠️ Failure rate > 10%
⚠️ Oldest pending request > 2 hours
⚠️ API response time > 5 seconds
⚠️ Authorization failures (bad token)
```

### Log Messages to Watch
```
[RESET-PASSWORD/AD/GET-NEW] - Successful fetch
[RESET-PASSWORD/AD/UPDATE-STATUS] - Successful update
401 Unauthorized - Bad token
404 Request not found - Invalid request ID
500 Server error - Database issue
```

---

## Deployment Checklist

```bash
AD Server Setup:
[ ] Get APP_SERVER_TOKEN from main server
[ ] Create .env file with token and config
[ ] Implement worker script (PowerShell, Node.js, etc.)
[ ] Test API connectivity
[ ] Test password update flow end-to-end
[ ] Deploy to production
[ ] Configure automatic startup (Scheduled Task, systemd, etc.)
[ ] Set up monitoring/alerting
[ ] Document runbook for ops team

Main Server:
[ ] Database migration run on hosting provider
[ ] APP_SERVER_TOKEN set in .env
[ ] Server restarted after changes
[ ] New APIs accessible via HTTPS
[ ] Audit logging enabled
```

---

## Support & Troubleshooting

### "Unauthorized" Error
```
Cause: Token doesn't match
Fix: Verify token matches main server .env
```

### "Request not found" Error
```
Cause: Request ID wrong or not in VERIFIED state
Fix: Check request ID, verify birth year step completed
```

### No Requests Returned
```
Cause: No pending requests waiting for update
Check: Are users initiating resets? Completing verification?
```

### Database Connection Error
```
Cause: Database temporarily unavailable
Fix: Retry with exponential backoff, check DB logs
```

---

## Version Information

**Created**: 2026-11-19
**APIs Version**: 1.0
**Service Version**: 1.0 (with AD integration)

---

## Next Steps

1. **Review Documentation**
   - Read `AD_SERVER_INTEGRATION_API.md` for complete details
   - Read `AD_SERVER_QUICK_START.md` for implementation guide

2. **Test the APIs**
   - Use provided cURL examples
   - Verify token authentication
   - Test pagination with multiple requests

3. **Implement AD Worker**
   - Use provided PowerShell script as template
   - Adapt to your Windows AD environment
   - Test password update flow

4. **Deploy to Production**
   - Set up automated scheduling
   - Configure monitoring
   - Create runbook for ops

5. **Monitor & Iterate**
   - Track success/failure rates
   - Adjust poll interval as needed
   - Refine error handling

---

**Questions?** Contact ops@tzmc.app or see troubleshooting section in `AD_SERVER_INTEGRATION_API.md`
