# AD Server Integration - Quick Reference

## 🚀 What You Have

Two new APIs for Windows AD password management:

| API | Endpoint | Purpose |
|-----|----------|---------|
| **1️⃣ Get Requests** | `GET /notify/reset-password/ad/get-new-requests` | Fetch pending password reset requests |
| **2️⃣ Update Status** | `POST /notify/reset-password/ad/update-status` | Report Windows AD update result |

## 📚 Documentation Files

Read in this order:

1. **[AD_SERVER_API_SUMMARY.md](AD_SERVER_API_SUMMARY.md)** ⭐ START HERE
   - 2-page overview
   - How it works
   - Quick API reference
   - Common questions

2. **[AD_SERVER_QUICK_START.md](AD_SERVER_QUICK_START.md)** 🔧 IMPLEMENT THIS
   - 5-step setup guide
   - Complete PowerShell worker script
   - Windows Scheduled Task setup

3. **[AD_SERVER_INTEGRATION_API.md](AD_SERVER_INTEGRATION_API.md)** 📖 REFERENCE
   - Complete API documentation
   - All parameters and responses
   - Examples in cURL, Node.js, PowerShell
   - Security and monitoring

4. **[AD_SERVER_TESTING.md](AD_SERVER_TESTING.md)** ✅ TEST THIS
   - 18 test cases
   - Automated test script
   - Troubleshooting

## 🔑 Authentication

**Token**: `APP_SERVER_TOKEN` from main server `.env`

```bash
# Get token from main server
grep APP_SERVER_TOKEN /path/to/.env

# Generate new one if needed
openssl rand -hex 32
```

## 🌊 Data Flow

```
User App → Main Server ↔ AD Server
                ↓
         Database (MySQL)
         
1. User initiates password reset
2. AD server fetches pending requests (API 1)
3. AD server updates Windows AD
4. AD server reports status (API 2)
5. Main server updates database
6. User can check status
```

## 📋 Setup Checklist

```bash
AD Server Setup:
[ ] Get APP_SERVER_TOKEN from main server
[ ] Create .env file on AD server
[ ] Copy PowerShell script from Quick Start guide
[ ] Test APIs with curl
[ ] Deploy to production
[ ] Configure Windows Scheduled Task
[ ] Set up monitoring
```

## 🧪 Quick Test

```bash
# Test API 1 - Get new requests
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN"

# Test API 2 - Update status
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 123,
    "status": "SUCCESS"
  }'
```

## 📊 API Response Example

**Get Requests (API 1):**
```json
{
  "result": "success",
  "data": [
    {
      "id": 123,
      "user_id": "0546799693",
      "status": "VERIFIED",
      "windows_update_status": null
    }
  ],
  "pagination": {
    "total": 10,
    "hasMore": true
  }
}
```

**Update Status (API 2):**
```json
{
  "result": "success",
  "data": {
    "id": 123,
    "status": "COMPLETED",
    "windows_update_status": "SUCCESS"
  }
}
```

## ⚙️ Configuration Example

**On AD Server (.env):**
```bash
MAIN_SERVER_URL=https://tzmc.app
AD_SERVER_TOKEN=a1b2c3d4e5f6...
AD_SERVER_ID=AD-SERVER-01
POLL_INTERVAL=300000
```

## 🔐 Security

- ✅ Token-based authentication (APP_SERVER_TOKEN)
- ✅ HTTPS only (no HTTP)
- ✅ Audit logging of all operations
- ✅ Passwords encrypted AES-256-GCM
- ✅ 24-hour request TTL with auto-cleanup

## 🛠️ Implementation Example (PowerShell)

```powershell
# 1. Fetch new requests
$requests = Get-NewRequests -Token $token

# 2. For each request
foreach ($req in $requests.data) {
    # Update password in Windows AD
    Set-ADAccountPassword -Identity $req.user_id -NewPassword $newPassword
    
    # Report success
    Update-RequestStatus -RequestId $req.id -Status "SUCCESS"
}
```

See full script in **AD_SERVER_QUICK_START.md**

## ❓ Troubleshooting

| Issue | Fix |
|-------|-----|
| "Unauthorized" | Check token matches main server `.env` |
| "Request not found" | Verify request ID and check if VERIFIED |
| No requests | Check if users are initiating resets |
| PowerShell errors | Run as administrator, check AD credentials |

For detailed troubleshooting, see **AD_SERVER_INTEGRATION_API.md**

## 🚀 Next Steps

1. Read **AD_SERVER_API_SUMMARY.md** (5 min)
2. Follow **AD_SERVER_QUICK_START.md** (10 min)
3. Test with **AD_SERVER_TESTING.md** (10 min)
4. Deploy to production

## 📞 Support

- 🔍 API Details: See **AD_SERVER_INTEGRATION_API.md**
- 🧪 Testing: See **AD_SERVER_TESTING.md**
- 🛠️ Setup: See **AD_SERVER_QUICK_START.md**
- ❓ Questions: See **AD_SERVER_API_SUMMARY.md**

---

**Status**: ✅ Ready to implement
**Version**: 1.0
**Last Updated**: 2026-11-19
