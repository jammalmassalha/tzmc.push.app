# Shuttle Endpoints - Verification & Testing Guide

This guide helps you verify that shuttle endpoints are configured and working correctly.

## Quick Status Check

### 1. Check Server Logs on Startup

When the server starts, look for these log lines:

```
[SHUTTLE] ✓ Shuttle endpoints configured: https://script.google.com/macros/s/.../exec
[SHUTTLE] Routes registered:
[SHUTTLE]  - GET/POST /shuttle/employees
[SHUTTLE]  - GET/POST /notify/shuttle/employees
[SHUTTLE]  - GET/POST /shuttle/stations
[SHUTTLE]  - GET/POST /notify/shuttle/stations
[SHUTTLE]  - GET/POST /shuttle/user-orders
[SHUTTLE]  - GET/POST /notify/shuttle/user-orders
[SHUTTLE]  - POST /shuttle/orders
[SHUTTLE]  - POST /notify/shuttle/orders
```

**If you see this**: ✅ Shuttle endpoints are configured and registered.

**If you see warning instead**:
```
[SHUTTLE] WARNING: SHUTTLE_USER_ORDERS_URL not configured. Shuttle endpoints will return 503.
```

This means the environment variable is explicitly set to empty. The backend will fall back to the built-in default Google Apps Script URL.

### 2. Check Environment Variable

```bash
# Check if SHUTTLE_USER_ORDERS_URL is set
echo $SHUTTLE_USER_ORDERS_URL

# If it shows a URL, shuttle will use that
# If it's empty, shuttle will use the built-in default
# Either way, it should work
```

### 3. Test the Endpoint (Logged In User)

From your browser developer tools or curl:

```bash
# Get your session cookie first
# Then test the endpoint

curl -X POST https://tzmc.app/notify/shuttle/employees \
  -H "Content-Type: application/json" \
  -H "Cookie: session=YOUR_SESSION_COOKIE_HERE" \
  -d '{"user":"your_username"}'
```

Expected responses:

**Success (200 OK)**:
```json
{
  "result": "success",
  "data": ["employee1", "employee2", "employee3"]
}
```

**Not Configured (503 Service Unavailable)**:
```json
{
  "result": "error",
  "data": [],
  "message": "Shuttle endpoint is not configured"
}
```

**Not Authenticated (401 Unauthorized)**:
```json
{
  "result": "error",
  "message": "Authentication required"
}
```

**Google Apps Script Unreachable (503 Service Unavailable)**:
```json
{
  "result": "error",
  "data": [],
  "message": "Failed to fetch shuttle data"
}
```

## Verification Checklist

- [ ] Server logs show `[SHUTTLE] ✓ Shuttle endpoints configured`
- [ ] Can see `[SHUTTLE] Routes registered` with 8 routes listed
- [ ] `echo $SHUTTLE_USER_ORDERS_URL` shows either a URL or empty (both OK)
- [ ] Test endpoint returns 200 (not 404, not 503, not 401)
- [ ] Response contains `"result": "success"`
- [ ] Response contains `"data"` array with employee names

## Troubleshooting

### Still Seeing 404?

**Step 1**: Verify the actual status code
- Open browser DevTools (F12)
- Go to Network tab
- Try to access shuttle feature
- Look at the actual status code

If it's actually **503**, not 404:
- Backend is responding but Google Apps Script endpoint is unreachable
- Check if Google Drive deployment is active
- Verify the script URL is correct

If it's actually **404**:
- Routes are not registered
- Check if server restarted after code changes
- Check if backend was built: `npm run build:backend`

### Still Seeing 503 "Shuttle endpoint is not configured"?

This means the Google Apps Script URL is not being set. Check:

1. **Did you set the environment variable?**
   ```bash
   export SHUTTLE_USER_ORDERS_URL=https://script.google.com/macros/s/YOUR_ID/exec
   ```

2. **Did you restart the server after setting it?**
   ```bash
   npm start
   ```

3. **Or is it using the built-in default?**
   - If you didn't set the env var, it should use the default
   - Check the server logs to confirm

### Still Seeing 503 with no message?

The Google Apps Script endpoint is configured but unreachable:

1. **Check if Google Drive deployment is active**
   - Go to your Google Drive
   - Find the Google Apps Script project
   - Check "Deployments" section

2. **Verify the script URL is correct**
   - The URL should be: `https://script.google.com/macros/s/SCRIPT_ID/exec`
   - The SCRIPT_ID should be from your deployment

3. **Check Google Drive quotas**
   - You might have hit quota limits
   - Wait a bit and try again

### Still Getting 401?

You're not authenticated. Try:

1. **Make sure you're logged in**
   - Log in to the app first

2. **Send the session cookie**
   - If testing with curl, include `-H "Cookie: session=..."`

3. **Check if the endpoint is working for another user**
   - Try with a different username in the request

## HTTP Status Codes

| Status | Meaning | Solution |
|--------|---------|----------|
| 200 | Success | ✅ Working as expected |
| 401 | Unauthorized | Log in first, then try again |
| 404 | Not Found | Check if backend was built, restart server |
| 503 | Service Unavailable | Check Google Apps Script deployment |

## For Developers

### Code Files to Check

If troubleshooting, review these files:

**Backend Configuration**:
- `backend/dist/services/sheet-integration.service.js` (compiled, runs in production)
- `backend/src/services/sheet-integration.service.ts` (source, build to dist)

**Shuttle Controller**:
- `backend/controllers/shuttle.controller.js` (registers routes and handlers)

**Flutter App**:
- `flutter_app/lib/core/api/chat_api_service.dart` (makes API calls)
- `flutter_app/lib/core/config/environment.dart` (base URL configuration)

### Rebuild Backend (if changes made)

```bash
npm run build:backend
npm start
```

### View Build Configuration

```bash
cat backend/tsconfig.json
```

### Check if Backend Needs Rebuild

Compare timestamps:
```bash
ls -la backend/src/services/sheet-integration.service.ts
ls -la backend/dist/services/sheet-integration.service.js
```

If `.ts` file is newer than `.js` file, rebuild is needed:
```bash
npm run build:backend
```

## Success Indicators

You'll know shuttle is working when:

✅ Server logs show `[SHUTTLE] ✓ Shuttle endpoints configured`
✅ Flutter web app can access shuttle features without 404
✅ Shuttle feature loads employee and station lists
✅ Can submit shuttle orders
✅ Works on web, iOS, and Android platforms

## Support

If still having issues after verification:

1. Check `docs/SHUTTLE_SETUP.md` for detailed setup
2. Review the troubleshooting section in this document
3. Check server logs for error messages
4. Verify all prerequisites are met (Google Drive access, etc.)
