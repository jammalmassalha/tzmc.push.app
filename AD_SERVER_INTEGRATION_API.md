# AD Server Integration API Documentation

## Overview

This document describes two new APIs that enable integration with an Active Directory (AD) connected server for Windows password updates. The AD server can fetch pending password reset requests and update their status after attempting Windows AD password changes.

## Architecture

```
User App                Main Server              AD Connected Server
    |                        |                            |
    +---Reset Password------->|                            |
    |                         |                            |
    |<------Status Check-------|                            |
    |                         |                            |
    |                         |<---Get New Requests (API 1)|
    |                         |                            |
    |                         |--->Return Pending Tasks----|
    |                         |                            |
    |                         |<---Update Status (API 2)---|
    |                         |                            |
    |<------Final Status-------|                            |
```

---

## API 1: Get New Password Reset Requests

Fetches all pending password reset requests that are verified and ready for Windows AD update.

### Endpoint

```
GET /notify/reset-password/ad/get-new-requests
GET /reset-password/ad/get-new-requests
```

### Authentication

- **Type**: Query Parameter Token
- **Parameter Name**: `token`
- **Value**: Must equal `APP_SERVER_TOKEN` environment variable
- **Example**: `?token=your-ad-server-token`

### Query Parameters

| Parameter | Type   | Default | Max    | Description                       |
|-----------|--------|---------|--------|-----------------------------------|
| `token`   | string | -       | -      | **Required** - AD server auth token|
| `limit`   | number | 50      | 500    | Max requests per page             |
| `offset`  | number | 0       | -      | Pagination offset                 |

### Success Response (200 OK)

```json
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
    },
    {
      "id": 124,
      "user_id": "0502101980",
      "username": "mital.kakon",
      "full_name": "Mital Kakon",
      "request_type": "SUBMIT_PASSWORD",
      "status": "VERIFIED",
      "windows_update_status": "FAILED",
      "password": "SecurePass123!",
      "created_at": "2026-11-19T10:05:00Z",
      "attempt_count": 2
    }
  ],
  "pagination": {
    "limit": 50,
    "offset": 0,
    "total": 125,
    "hasMore": true
  }
}
```

### Response Fields Explanation

| Field | Type | Description |
|-------|------|-------------|
| `id` | number | Unique request ID |
| `user_id` | string | Phone number identifier (e.g., '0546799693') |
| `username` | string | **NEW** - Windows username from Subscribe table (e.g., 'gamal.massalha') |
| `full_name` | string | **NEW** - Full name from Subscribe table |
| `request_type` | string | Type of reset: VERIFY_YEAR, SUBMIT_PASSWORD, BY_USERNAME |
| `status` | string | Current status: PENDING, VERIFIED, COMPLETED, FAILED, EXPIRED |
| `windows_update_status` | string | Windows AD update status: null, PENDING, IN_PROGRESS, SUCCESS, FAILED |
| `password` | string | **NEW** - Plaintext password for Windows AD update |
| `created_at` | string | ISO 8601 timestamp when request was created |
| `attempt_count` | number | Number of update attempts made |

### Error Responses

**401 Unauthorized** - Invalid or missing token
```json
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}
```

**400 Bad Request** - Invalid pagination parameters
```json
{
  "error": "Invalid pagination parameters",
  "message": "limit must be 1-500, offset must be >= 0"
}
```

**500 Server Error**
```json
{
  "error": "Failed to fetch new requests",
  "message": "Database connection error"
}
```

### Request States Included

Returns requests in the following states:
- Status = `VERIFIED` (user passed birth year verification)
- AND Windows update status is NULL, `FAILED`, or `PENDING`
- AND request hasn't expired (24-hour TTL)

### Usage Example (cURL)

```bash
# Get first 50 new requests
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN&limit=50&offset=0"

# Get next 50 requests (pagination)
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN&limit=50&offset=50"

# Get 100 requests in one batch
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN&limit=100&offset=0"
```

### Usage Example (Node.js)

```javascript
async function getNewPasswordResetRequests(token, limit = 50, offset = 0) {
  const url = new URL('https://tzmc.app/notify/reset-password/ad/get-new-requests');
  url.searchParams.append('token', token);
  url.searchParams.append('limit', limit);
  url.searchParams.append('offset', offset);

  const response = await fetch(url);
  
  if (!response.ok) {
    throw new Error(`API error: ${response.status}`);
  }

  const data = await response.json();
  
  if (data.result !== 'success') {
    throw new Error('Request failed: ' + JSON.stringify(data));
  }

  return data;
}

// Usage
const result = await getNewPasswordResetRequests(process.env.AD_SERVER_TOKEN);
console.log(`Found ${result.pagination.total} new requests`);
console.log(`Fetched ${result.data.length} requests in this batch`);

// Process each request
for (const request of result.data) {
  console.log(`Request ID: ${request.id}, User: ${request.user_id}`);
  // Attempt Windows AD password update here
}
```

---

## API 2: Update Request Status

Updates the status of a password reset request after the AD server processes it.

### Endpoint

```
POST /notify/reset-password/ad/update-status
POST /reset-password/ad/update-status
```

### Authentication

- **Type**: JSON Body Parameter
- **Parameter Name**: `token`
- **Value**: Must equal `APP_SERVER_TOKEN` environment variable

### Request Body

```json
{
  "token": "your-ad-server-token",
  "requestId": 123,
  "status": "SUCCESS",
  "response": "Password updated successfully in Windows AD",
  "adServer": "AD-SERVER-01"
}
```

### Body Parameters

| Parameter   | Type   | Required | Description                                           |
|-------------|--------|----------|-------------------------------------------------------|
| `token`     | string | Yes      | AD server authentication token                        |
| `requestId` | number | Yes      | ID of the request to update                           |
| `status`    | string | Yes      | One of: `IN_PROGRESS`, `SUCCESS`, `FAILED`           |
| `response`  | string | No       | Message from Windows AD (error or success details)   |
| `adServer`  | string | No       | Identifier of which AD server processed this request |

### Status Values

| Status        | Description                                |
|---------------|--------------------------------------------|
| `IN_PROGRESS` | Windows AD update is being processed       |
| `SUCCESS`     | Password was successfully updated in AD    |
| `FAILED`      | Password update failed in Windows AD       |

### Request Status Mapping

The request's main `status` field is updated as follows:

| Input Status  | Result Status | Description                      |
|---------------|---------------|----------------------------------|
| `IN_PROGRESS` | `IN_PROGRESS` | Update in progress                |
| `SUCCESS`     | `COMPLETED`   | Update successful, request done  |
| `FAILED`      | `FAILED`      | Update failed, can retry later   |

### Success Response (200 OK)

```json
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
```

### Error Responses

**401 Unauthorized** - Invalid or missing token
```json
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}
```

**400 Bad Request** - Missing required fields
```json
{
  "error": "Missing required fields",
  "message": "requestId and status are required"
}
```

**400 Bad Request** - Invalid status value
```json
{
  "error": "Invalid status",
  "message": "Status must be one of: IN_PROGRESS, SUCCESS, FAILED"
}
```

**404 Not Found** - Request not found or not in VERIFIED state
```json
{
  "error": "Request not found",
  "message": "Request ID not found or not in VERIFIED status"
}
```

**500 Server Error**
```json
{
  "error": "Failed to update request status",
  "message": "Database connection error"
}
```

### Usage Example (cURL)

```bash
# Mark as successful
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 123,
    "status": "SUCCESS",
    "response": "Password changed in Windows AD",
    "adServer": "AD-SERVER-01"
  }'

# Mark as failed
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 123,
    "status": "FAILED",
    "response": "User account locked in AD",
    "adServer": "AD-SERVER-01"
  }'

# Mark as in progress
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 123,
    "status": "IN_PROGRESS",
    "adServer": "AD-SERVER-01"
  }'
```

### Usage Example (Node.js)

```javascript
async function updatePasswordResetStatus(token, requestId, status, options = {}) {
  const response = await fetch('https://tzmc.app/notify/reset-password/ad/update-status', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json'
    },
    body: JSON.stringify({
      token,
      requestId,
      status,
      response: options.response || null,
      adServer: options.adServer || null
    })
  });

  if (!response.ok) {
    const error = await response.json();
    throw new Error(`API error: ${error.message}`);
  }

  return await response.json();
}

// Usage
try {
  const result = await updatePasswordResetStatus(
    process.env.AD_SERVER_TOKEN,
    123,
    'SUCCESS',
    {
      response: 'Password successfully changed in Windows AD',
      adServer: 'AD-SERVER-01'
    }
  );
  
  console.log('Status updated:', result.data);
} catch (error) {
  console.error('Failed to update status:', error.message);
}
```

### Usage Example (PowerShell for Windows AD Server)

```powershell
# PowerShell script to integrate with Windows AD password updates

$ApiToken = $env:AD_SERVER_TOKEN
$MainServerUrl = "https://tzmc.app"
$RequestId = 123
$UserId = "0546799693"
$NewPassword = "NewSecurePassword123!"

try {
    # 1. Attempt to update password in AD
    $adUser = Get-ADUser -Identity $UserId
    Set-ADAccountPassword -Identity $adUser -NewPassword (ConvertTo-SecureString $NewPassword -AsPlainText -Force) -Reset
    
    # 2. Report success to main server
    $updateUri = "$MainServerUrl/notify/reset-password/ad/update-status"
    $body = @{
        token = $ApiToken
        requestId = $RequestId
        status = "SUCCESS"
        response = "Password successfully updated in Windows AD"
        adServer = $env:COMPUTERNAME
    } | ConvertTo-Json

    $response = Invoke-WebRequest -Uri $updateUri `
        -Method POST `
        -Headers @{"Content-Type"="application/json"} `
        -Body $body

    Write-Host "Updated request status: $(($response.Content | ConvertFrom-Json).result)"
}
catch {
    # Report failure to main server
    $updateUri = "$MainServerUrl/notify/reset-password/ad/update-status"
    $body = @{
        token = $ApiToken
        requestId = $RequestId
        status = "FAILED"
        response = $_.Exception.Message
        adServer = $env:COMPUTERNAME
    } | ConvertTo-Json

    $response = Invoke-WebRequest -Uri $updateUri `
        -Method POST `
        -Headers @{"Content-Type"="application/json"} `
        -Body $body

    Write-Error "Password update failed: $_"
}
```

---

## Implementation Flow

### Complete AD Server Integration Flow

```
1. AD Server starts polling
   └─> GET /notify/reset-password/ad/get-new-requests?token=TOKEN&limit=50
       └─> Receives list of 50 pending requests
   
2. For each request:
   ├─> Extract user_id and request_id
   ├─> Attempt Windows AD password update
   │   ├─ Success: status = "SUCCESS"
   │   └─ Failure: status = "FAILED", capture error message
   │
   └─> POST /notify/reset-password/ad/update-status
       └─> {
             "token": "TOKEN",
             "requestId": 123,
             "status": "SUCCESS|FAILED",
             "response": "Details from AD",
             "adServer": "AD-SERVER-01"
           }
       └─> Receives confirmation that status was updated

3. AD Server checks pagination.hasMore
   ├─ If true: request next batch with offset += limit
   └─ If false: polling round complete

4. AD Server repeats every X minutes
   └─ Fetches only NEW/FAILED requests
   └─ Skips already processed requests
```

---

## Security Considerations

### Token Management

1. **Token Generation**
   ```bash
   # Generate a strong random token
   openssl rand -hex 32
   # Output: a1b2c3d4e5f6... (64 hex characters)
   ```

2. **Token Storage**
   - Store `APP_SERVER_TOKEN` in `.env` file on main server
   - Share same token with AD server (securely)
   - Rotate quarterly

3. **Token Usage**
   - Always use HTTPS (never HTTP)
   - Token appears in URL for GET request (less ideal but acceptable for server-to-server)
   - Token in body for POST requests (more secure)

### Request Validation

- Each request is validated against:
  - Valid server token
  - Request exists in database
  - Request is in VERIFIED state
  - Request hasn't expired (24-hour TTL)

### Audit Logging

All operations are logged in `password_reset_audit_log`:
- Who made the request (AD server)
- What action was taken (update status)
- When it happened (timestamp)
- Result (success/failed)
- Details (response from Windows AD)

### Database Security

- Passwords are stored encrypted (AES-256-GCM)
- Sensitive fields are logged but sanitized
- Audit log cannot be modified
- All connections use connection pooling with timeouts

---

## Rate Limiting

No rate limiting is applied to these APIs since they are:
- Authenticated with server token
- Expected to be called by trusted AD servers
- Used for internal system operations

However, consider implementing rate limiting if:
- Multiple AD servers need to be supported
- API is exposed to untrusted networks

---

## Monitoring & Alerting

### Metrics to Monitor

1. **Request Processing Rate**
   - New requests per minute
   - Average processing time

2. **Success/Failure Ratio**
   - Percentage of successful updates
   - Failed updates requiring manual intervention

3. **Request Age**
   - Age of oldest pending request
   - Alert if any request > 2 hours old

### Log Messages

Watch server logs for:
- `[RESET-PASSWORD/AD/GET-NEW]` - Fetched requests
- `[RESET-PASSWORD/AD/UPDATE-STATUS]` - Updated status
- `[RESET-PASSWORD]` - General operations

---

## Troubleshooting

### "Invalid or missing AD server token"
- **Cause**: Token doesn't match `APP_SERVER_TOKEN`
- **Fix**: Verify token in AD server configuration matches main server `.env`

### "Request not found or not in VERIFIED status"
- **Cause**: 
  - Request ID doesn't exist
  - Request is not in VERIFIED state (already processed or failed)
- **Fix**: 
  - Verify request ID from GET-NEW response
  - Check request status in database

### No new requests being returned
- **Cause**: No requests in VERIFIED state waiting for Windows update
- **Fix**: 
  - Verify users are completing birth year verification step
  - Check pagination.hasMore in response
  - Confirm requests haven't expired (24-hour TTL)

### "Database connection error"
- **Cause**: Main server database temporarily unavailable
- **Fix**: 
  - Retry request with exponential backoff
  - Implement circuit breaker pattern
  - Alert ops team if persistent

---

## Example: Complete AD Server Worker Script

```javascript
// ad-server-worker.js - Runs on AD-connected server

const crypto = require('crypto');
const { execSync } = require('child_process');

class PasswordResetWorker {
  constructor(config) {
    this.mainServerUrl = config.mainServerUrl || 'https://tzmc.app';
    this.adServerToken = config.adServerToken || process.env.AD_SERVER_TOKEN;
    this.adServerId = config.adServerId || require('os').hostname();
    this.pollInterval = config.pollInterval || 5 * 60 * 1000; // 5 minutes
    this.requestLimit = config.requestLimit || 50;
  }

  async start() {
    console.log(`[AD-WORKER] Starting password reset worker on ${this.adServerId}`);
    
    // Poll every X minutes
    setInterval(() => this.pollAndProcess(), this.pollInterval);
    
    // Run immediately on startup
    await this.pollAndProcess();
  }

  async pollAndProcess() {
    try {
      console.log('[AD-WORKER] Polling for new requests...');
      
      let offset = 0;
      let hasMore = true;

      while (hasMore) {
        const batch = await this.getNewRequests(offset);
        
        console.log(`[AD-WORKER] Processing ${batch.data.length} requests (offset: ${offset})`);
        
        for (const request of batch.data) {
          await this.processRequest(request);
        }

        hasMore = batch.pagination.hasMore;
        offset += this.requestLimit;
      }

      console.log('[AD-WORKER] Poll cycle complete');
    } catch (error) {
      console.error('[AD-WORKER] Error during poll:', error.message);
    }
  }

  async getNewRequests(offset = 0) {
    const url = new URL(`${this.mainServerUrl}/notify/reset-password/ad/get-new-requests`);
    url.searchParams.append('token', this.adServerToken);
    url.searchParams.append('limit', this.requestLimit);
    url.searchParams.append('offset', offset);

    const response = await fetch(url);
    
    if (!response.ok) {
      throw new Error(`Failed to fetch: ${response.status}`);
    }

    return await response.json();
  }

  async processRequest(request) {
    const { id, user_id } = request;
    
    console.log(`[AD-WORKER] Processing request ${id} for user ${user_id}`);

    try {
      // Update status to IN_PROGRESS
      await this.updateStatus(id, 'IN_PROGRESS');

      // Generate new password
      const newPassword = this.generatePassword();

      // Attempt to update in Windows AD
      this.updateWindowsADPassword(user_id, newPassword);

      // Report success
      await this.updateStatus(id, 'SUCCESS', {
        response: 'Password successfully updated in Windows AD',
        newPasswordHash: crypto.createHash('sha256').update(newPassword).digest('hex')
      });

      console.log(`[AD-WORKER] Successfully processed request ${id}`);
    } catch (error) {
      console.error(`[AD-WORKER] Failed to process request ${id}:`, error.message);

      // Report failure
      await this.updateStatus(id, 'FAILED', {
        response: error.message
      });
    }
  }

  generatePassword() {
    // Generate a strong 16-character password
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!@#$%^&*';
    let password = '';
    for (let i = 0; i < 16; i++) {
      password += chars.charAt(Math.floor(Math.random() * chars.length));
    }
    return password;
  }

  updateWindowsADPassword(userId, newPassword) {
    // PowerShell command to update Windows AD
    const psCommand = `
      $user = Get-ADUser -Identity '${userId}'
      Set-ADAccountPassword -Identity $user -NewPassword (ConvertTo-SecureString '${newPassword}' -AsPlainText -Force) -Reset
      Unlock-ADAccount -Identity $user
    `;

    execSync(`powershell -NoProfile -Command "${psCommand}"`, {
      encoding: 'utf8'
    });
  }

  async updateStatus(requestId, status, options = {}) {
    const url = `${this.mainServerUrl}/notify/reset-password/ad/update-status`;
    
    const response = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        token: this.adServerToken,
        requestId,
        status,
        response: options.response || null,
        adServer: this.adServerId
      })
    });

    if (!response.ok) {
      throw new Error(`Failed to update status: ${response.status}`);
    }

    return await response.json();
  }
}

// Start the worker
const worker = new PasswordResetWorker({
  mainServerUrl: process.env.MAIN_SERVER_URL || 'https://tzmc.app',
  adServerToken: process.env.AD_SERVER_TOKEN,
  adServerId: process.env.AD_SERVER_ID || 'AD-01',
  pollInterval: 5 * 60 * 1000 // 5 minutes
});

worker.start();
```

---

## Environment Configuration

### On Main Server (.env)

```bash
# AD Server Integration Token (must be strong and kept secret)
APP_SERVER_TOKEN=your-strong-random-token-here

# Optional: Encryption key for password storage
PASSWORD_RESET_ENCRYPTION_KEY=your-32-byte-hex-key
```

### On AD Server (.env)

```bash
# Main server configuration
MAIN_SERVER_URL=https://tzmc.app
AD_SERVER_TOKEN=your-strong-random-token-here (same as main server)
AD_SERVER_ID=AD-SERVER-01

# Polling interval (milliseconds)
POLL_INTERVAL=300000  # 5 minutes

# Windows AD credentials
AD_USERNAME=admin@domain.com
AD_PASSWORD=AdminPassword123!
AD_SERVER=dc1.domain.com
```

---

## Version History

| Version | Date       | Changes                           |
|---------|------------|-----------------------------------|
| 1.0     | 2026-11-19 | Initial AD Server APIs release   |

---

## Support

For issues or questions:
1. Check the [Troubleshooting](#troubleshooting) section
2. Review log messages for error codes
3. Verify token and authentication
4. Contact: ops@tzmc.app
