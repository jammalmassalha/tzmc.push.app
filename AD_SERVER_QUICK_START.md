# AD Server Integration - Quick Start Guide

## What You're Getting

Two new APIs that allow an Active Directory-connected server to:
1. **Fetch pending password reset requests** - GET API to retrieve users waiting for password updates
2. **Report status updates** - POST API to tell the main server if the AD update succeeded or failed

## Setup in 5 Steps

### Step 1: Get Your Authentication Token

The main server uses `APP_SERVER_TOKEN` from its `.env` file. This token must be shared with your AD server.

**On Main Server:**
```bash
# View current token (from .env file)
grep APP_SERVER_TOKEN .env

# If not set, generate a new one (requires restart):
openssl rand -hex 32
```

**Result:** You'll have a string like `a1b2c3d4e5f6...` (64 hex characters)

### Step 2: Configure Your AD Server

Create `.env` file on the AD server:

```bash
MAIN_SERVER_URL=https://tzmc.app
AD_SERVER_TOKEN=<paste-the-token-from-step-1>
AD_SERVER_ID=AD-SERVER-01
POLL_INTERVAL=300000
```

### Step 3: Implement Your Worker

The simplest way: Create a PowerShell script that:
1. Calls the GET API to fetch new requests
2. Updates password in Windows AD for each user
3. Calls the POST API to report status

**Example PowerShell Script:**

```powershell
# password-reset-worker.ps1

$MainServerUrl = $env:MAIN_SERVER_URL
$ApiToken = $env:AD_SERVER_TOKEN
$AdServerId = $env:AD_SERVER_ID

function Get-NewRequests {
    param([int]$Limit = 50, [int]$Offset = 0)
    
    $url = "$MainServerUrl/notify/reset-password/ad/get-new-requests"
    $params = "?token=$ApiToken&limit=$Limit&offset=$Offset"
    
    Write-Host "Fetching new requests from: $url$params"
    
    $response = Invoke-WebRequest -Uri "$url$params" -Method GET
    return $response.Content | ConvertFrom-Json
}

function Update-RequestStatus {
    param(
        [int]$RequestId,
        [string]$Status,
        [string]$Response = "",
        [string]$AdServer = $AdServerId
    )
    
    $url = "$MainServerUrl/notify/reset-password/ad/update-status"
    
    $body = @{
        token = $ApiToken
        requestId = $RequestId
        status = $Status
        response = $Response
        adServer = $AdServer
    } | ConvertTo-Json
    
    Write-Host "Updating request $RequestId to status: $Status"
    
    $response = Invoke-WebRequest -Uri $url `
        -Method POST `
        -Headers @{"Content-Type"="application/json"} `
        -Body $body
    
    return $response.Content | ConvertFrom-Json
}

# Main loop
function Start-PasswordResetWorker {
    Write-Host "Starting Password Reset Worker on $(Get-Date)"
    
    # Fetch new requests
    $batch = Get-NewRequests -Limit 50 -Offset 0
    
    if ($batch.result -ne "success") {
        Write-Error "Failed to fetch requests: $($batch.error)"
        return
    }
    
    Write-Host "Found $($batch.pagination.total) total pending requests"
    Write-Host "Processing $($batch.data.Count) requests in this batch"
    
    # Process each request
    foreach ($request in $batch.data) {
        $userId = $request.user_id
        $username = $request.username        # NEW: Use username from API
        $password = $request.password        # NEW: Use password from API
        $requestId = $request.id
        
        Write-Host "--- Processing request $requestId for user $username ($userId) ---"
        
        try {
            # Mark as in progress
            Update-RequestStatus -RequestId $requestId -Status "IN_PROGRESS"
            
            # Get the AD user
            $adUser = Get-ADUser -Identity $username -ErrorAction Stop
            Write-Host "Found AD user: $($adUser.SamAccountName)"
            
            # Use the password from the API (already set by user)
            Write-Host "Using password from password reset request"
            
            # Update password in AD with the user-provided password
            Set-ADAccountPassword `
                -Identity $adUser `
                -NewPassword (ConvertTo-SecureString -AsPlainText -Force -String $password) `
                -Reset `
                -ErrorAction Stop
            
            Write-Host "Password updated successfully in AD"
            
            # Unlock account if locked
            if ($adUser.LockedOut) {
                Unlock-ADAccount -Identity $adUser
                Write-Host "Unlocked account: $($adUser.SamAccountName)"
            }
            
            # Report success
            Update-RequestStatus `
                -RequestId $requestId `
                -Status "SUCCESS" `
                -Response "Password successfully updated in Windows AD for $username" `
                -AdServer $AdServerId
            
            Write-Host "✓ Request $requestId completed successfully for $username"
        }
        catch {
            Write-Error "Failed to update user $userId : $_"
            
            # Report failure
            Update-RequestStatus `
                -RequestId $requestId `
                -Status "FAILED" `
                -Response $_.Exception.Message `
                -AdServer $AdServerId
            
            Write-Host "✗ Request $requestId marked as failed"
        }
        
        Write-Host ""
    }
    
    Write-Host "Batch processing complete at $(Get-Date)"
}

# Run immediately and then schedule
Start-PasswordResetWorker

# Optional: Schedule to run every 5 minutes
# Set up a Windows Scheduled Task:
# Task Scheduler > Create Basic Task
#   Name: Password Reset Worker
#   Trigger: Repeating every 5 minutes
#   Action: Run PowerShell script with arguments: -NoProfile -ExecutionPolicy Bypass -File C:\scripts\password-reset-worker.ps1
```

### Step 4: Test the APIs

**Test API 1 - Get New Requests:**
```powershell
$url = "https://tzmc.app/notify/reset-password/ad/get-new-requests"
$params = "?token=YOUR_TOKEN&limit=5"

$response = Invoke-WebRequest -Uri "$url$params" -Method GET
$response.Content | ConvertFrom-Json | ConvertTo-Json -Depth 5
```

Expected response:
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
    }
  ],
  "pagination": {
    "limit": 5,
    "offset": 0,
    "total": 2,
    "hasMore": false
  }
}
```

**Test API 2 - Update Status:**
```powershell
$url = "https://tzmc.app/notify/reset-password/ad/update-status"

$body = @{
    token = "YOUR_TOKEN"
    requestId = 123
    status = "SUCCESS"
    response = "Test update from AD server"
    adServer = "AD-TEST"
} | ConvertTo-Json

$response = Invoke-WebRequest -Uri $url `
    -Method POST `
    -Headers @{"Content-Type"="application/json"} `
    -Body $body

$response.Content | ConvertFrom-Json | ConvertTo-Json -Depth 5
```

Expected response:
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

### Step 5: Deploy and Monitor

**Option A: Windows Scheduled Task**
```
Task Scheduler → Create Basic Task
├─ Name: Password Reset Worker
├─ Trigger: Daily at startup + repeat every 5 minutes
├─ Action: Run PowerShell script
│   Program: powershell.exe
│   Arguments: -NoProfile -ExecutionPolicy Bypass -File C:\scripts\password-reset-worker.ps1
└─ Advanced: Run with highest privileges
```

**Option B: Continuous Service**
```
Install-Module PSScheduledJob -Force
$trigger = New-JobTrigger -RepetitionInterval (New-TimeSpan -Minutes 5) -RepeatIndefinitely
Register-ScheduledJob -Name "PasswordResetWorker" `
    -ScriptBlock { & 'C:\scripts\password-reset-worker.ps1' } `
    -Trigger $trigger
```

**Option C: Running on Windows Server (using NSSM)**
```
# Install NSSM (Non-Sucking Service Manager)
nssm install PasswordResetWorker powershell.exe `
    "-NoProfile -ExecutionPolicy Bypass -File C:\scripts\password-reset-worker.ps1"

nssm start PasswordResetWorker
```

## Monitor Your Worker

**Check if it's running:**
```powershell
# PowerShell approach
Get-ScheduledTask -TaskName "Password Reset Worker" | Get-ScheduledTaskInfo

# Or if using NSSM
nssm status PasswordResetWorker
```

**View logs:**
```powershell
# Event Viewer
eventvwr.msc

# Or check task history
Get-ScheduledTaskInfo -TaskName "Password Reset Worker"
```

**Manual test:**
```powershell
# Run the script directly to see output
& C:\scripts\password-reset-worker.ps1
```

## Troubleshooting

### "Invalid or missing AD server token"
- **Fix**: Verify token matches main server's `APP_SERVER_TOKEN` in .env

### "Request not found or not in VERIFIED status"
- **Fix**: 
  - Requests must be in VERIFIED state (user passed birth year check)
  - Requests expire after 24 hours
  - Already processed requests won't be returned

### "No requests being returned"
- **Check**:
  - Are users actually initiating password resets?
  - Are they completing birth year verification?
  - Run test manually to verify API access

### PowerShell: "Access denied" on Get-ADUser
- **Fix**: Run script as administrator with AD credentials
  ```powershell
  $cred = Get-Credential
  Get-ADUser -Identity "username" -Credential $cred
  ```

### HTTPS/SSL errors
- **Fix**: 
  ```powershell
  [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
  ```

## API Response Reference

### Get New Requests - Success
```json
{
  "result": "success",
  "data": [...],
  "pagination": {
    "limit": 50,
    "offset": 0,
    "total": 125,
    "hasMore": true
  }
}
```

### Get New Requests - Error (401)
```json
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}
```

### Update Status - Success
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

### Update Status - Error (401)
```json
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}
```

## Advanced: Custom Integration

If you're using a different platform, the flow is:

1. **Authenticate**
   ```
   Include token in request (URL param for GET, body for POST)
   ```

2. **Fetch Requests**
   ```
   GET /notify/reset-password/ad/get-new-requests?token=TOKEN&limit=50&offset=0
   Loop through results while pagination.hasMore = true
   ```

3. **Update Password**
   ```
   Your AD system updates the password for user_id
   ```

4. **Report Status**
   ```
   POST /notify/reset-password/ad/update-status
   Body: { token, requestId, status, response, adServer }
   ```

5. **Repeat**
   ```
   Every 5 minutes, start from step 2
   ```

## Security Best Practices

1. **Token Security**
   - Store token in environment variable only
   - Never commit to source control
   - Rotate quarterly
   - Use HTTPS only (never HTTP)

2. **Password Generation**
   - Generate random, strong passwords (16+ chars)
   - Use mix of uppercase, lowercase, numbers, symbols
   - Never store/log plaintext passwords

3. **Error Handling**
   - Log all errors for auditing
   - Don't expose sensitive details to users
   - Use retry logic with exponential backoff

4. **Monitoring**
   - Alert if no requests processed in 24 hours
   - Alert if error rate > 10%
   - Alert if requests are > 2 hours old

## Full Documentation

For complete API documentation including all error codes and advanced scenarios, see:
📄 [AD_SERVER_INTEGRATION_API.md](./AD_SERVER_INTEGRATION_API.md)

---

**Last Updated**: 2026-11-19
**Version**: 1.0
