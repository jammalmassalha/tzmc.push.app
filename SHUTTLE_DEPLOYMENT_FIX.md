# Shuttle Endpoint 404 Fix - Deployment Instructions

## Summary of the Issue

The `/notify/shuttle/employees` endpoint was returning `404 Not Found` even though the route was registered in the code. The root cause was that the **Flutter SPA fallback middleware was intercepting API requests before they reached the shuttle controller**.

## What Was Fixed

**In `server.js` (commit abb1cc1)**:

1. **Added API route pattern detection** (lines 9407-9418):
   - Defined `API_ROUTE_PATTERNS` array to identify API request paths
   - Patterns include: `/notify/shuttle/`, `/notify/api/`, `/notify/auth/`, etc.

2. **Modified the Flutter SPA fallback middleware** (lines 9420-9431):
   - Now checks if the request path matches any API pattern
   - If it's an API path → skips SPA fallback and passes to route handlers
   - If it's NOT an API path → serves Flutter `index.html` as before

## Code Changes Made

### Before (Broken - Served SPA for all /notify/* routes)
```javascript
app.get('/notify/*splat', (req, res) => {
    const indexPath = path.join(flutterWebDir, 'index.html');
    res.sendFile(indexPath);  // ❌ Serves SPA even for API requests
});
```

### After (Fixed - Checks if it's an API route first)
```javascript
// API route prefixes that should NOT be served as Flutter SPA
const API_ROUTE_PATTERNS = [
    /^\/notify\/shuttle\//,
    /^\/notify\/shuttle-reminders\//,
    /^\/notify\/api\//,
    /^\/notify\/auth\//,
    /^\/notify\/uploads\//,
    /^\/notify\/chat\//,
    /^\/notify\/session\//,
    /^\/notify\/subscribe\//,
    /^\/notify\/profile\//,
];

// Flutter SPA fallback: serve index.html for unmatched routes, BUT skip API paths
app.get('/notify/*splat', (req, res, next) => {
    // Skip if this looks like an API request
    const path = req.path;
    if (API_ROUTE_PATTERNS.some(pattern => pattern.test(path))) {
        return next();  // ✅ Let the API route handler process it
    }
    
    // Apply rate limiting and serve SPA
    return flutterSpaLimiter(req, res, () => {
        const indexPath = path.join(flutterWebDir, 'index.html');
        res.sendFile(indexPath);
    });
});
```

## Deployment Steps

### Step 1: SSH to Production Server
```bash
ssh your-server-user@your-server-ip
# or if using an SSH key
ssh -i /path/to/key.pem your-server-user@your-server-ip
```

### Step 2: Navigate to Project Directory
```bash
cd /path/to/tzmc.push.app
# Example: cd ~/projects/tzmc.push.app
```

### Step 3: Verify Current Status (Before Deployment)
```bash
# Check which commit you're currently on
git log --oneline -1
# Should show something like: a4cf075 docs: Add shuttle endpoints verification...
# This is the OLD code (before the fix)

# Check if there are uncommitted changes
git status
# Should show "working tree clean" or no changes to server.js
```

### Step 4: Pull Latest Code from GitHub
```bash
# Fetch latest changes from remote
git fetch origin

# Pull latest changes from main branch
git pull origin main

# Verify you now have commit abb1cc1
git log --oneline -1
# Should show: abb1cc1 fix: Prevent Flutter SPA fallback from catching API routes
```

### Step 5: Restart the Server

**If running with npm directly:**
```bash
# Stop the current server (Ctrl+C if running in foreground)
# or if running in background:
pkill -f "node.*server.js"

# Start the server
npm start
```

**If running with PM2:**
```bash
# Restart the specific app
pm2 restart app-name
# or restart all apps
pm2 restart all

# View logs to verify it started correctly
pm2 logs
```

**If running with Docker:**
```bash
# Rebuild the Docker image to include latest code
docker build -t tzmc-push-app .

# Stop and remove old container
docker-compose down

# Start new container with latest code
docker-compose up -d

# Check logs
docker-compose logs -f app
```

### Step 6: Verify Server Started Successfully

Check for these log messages that indicate the fix is working:

```bash
# Option 1: Use tail to watch logs in real-time
tail -f /path/to/logs/server.log
# Look for: [SHUTTLE] ✓ Shuttle endpoints configured: https://...

# Option 2: Check if server is listening
netstat -tulpn | grep node
# Should show server listening on port 3000 (or your configured port)

# Option 3: Make a simple health check request
curl http://localhost:3000/health
# Should get a response (not a connection refused error)
```

## Testing the Fix

### Test 1: Verify the Endpoint Works (Recommended)

```bash
# Test the shuttle/employees endpoint with authentication
# Replace YOUR_SESSION_COOKIE with your actual session cookie

curl -X POST https://tzmc.app/notify/shuttle/employees \
  -H "Content-Type: application/json" \
  -H "Cookie: tzmc_session=YOUR_SESSION_COOKIE" \
  -d '{"user":"your_username"}' \
  -v
```

**Expected response (200 OK, NOT 404):**
```json
{
  "result": "success",
  "data": ["employee1", "employee2", "employee3", ...]
}
```

**Before fix (404 Not Found):**
```json
{
  "result": "error",
  "data": []
}
```

### Test 2: Browser Console Test

In your Flutter web app or browser, open DevTools (F12) → Console and run:

```javascript
// Test without credentials (will fail auth but should not be 404)
fetch('https://tzmc.app/notify/shuttle/employees', {
  method: 'POST',
  credentials: 'include',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ user: 'test' })
})
.then(r => {
  console.log('Status:', r.status);  // Should be 401 (auth error) or 200 (success), NOT 404
  return r.json();
})
.then(d => console.log('Response:', d))
.catch(e => console.error('Error:', e));
```

**Expected:**
- If authenticated: `Status: 200` (or similar success status)
- If not authenticated: `Status: 401` (Unauthorized)
- **NOT** `Status: 404` (Not Found)

### Test 3: Check Server Logs

After deployment, check the server logs for the shuttle initialization message:

```bash
grep -i "SHUTTLE\|shuttle" /path/to/logs/server.log | tail -20
```

Should show:
```
[SHUTTLE] ✓ Shuttle endpoints configured: https://script.google.com/macros/s/.../exec
[SHUTTLE] Routes registered:
[SHUTTLE]  - GET/POST /shuttle/employees
[SHUTTLE]  - GET/POST /notify/shuttle/employees
[SHUTTLE]  - GET/POST /shuttle/stations
...
```

## Troubleshooting

### Problem: Still Getting 404 After Restart

**Step 1: Verify the code was updated**
```bash
# Check the latest commit
git log --oneline -1
# Should show: abb1cc1 fix: Prevent Flutter SPA fallback from catching API routes

# If not, the pull failed. Try again:
git pull origin main --verbose
```

**Step 2: Check if server actually restarted**
```bash
# Check process ID and start time
ps aux | grep "node.*server.js"
# Note the PID and start time

# If the start time is old, server didn't restart properly
# Kill it manually and restart:
kill -9 <PID>
npm start
```

**Step 3: Check if environment variables are correct**
```bash
# The shuttle endpoints need SHUTTLE_USER_ORDERS_URL to be configured
env | grep SHUTTLE
# Should show: SHUTTLE_USER_ORDERS_URL=https://script.google.com/macros/s/.../exec

# If not set, add it to .env file:
echo "SHUTTLE_USER_ORDERS_URL=https://script.google.com/macros/s/.../exec" >> .env
# Then restart the server
```

**Step 4: Check error logs for details**
```bash
# Look at the last 50 lines of logs for any errors
tail -50 /path/to/logs/server.log | grep -i "error\|failed\|SHUTTLE"

# If there are TypeScript compilation errors, rebuild:
npm run build
npm start
```

### Problem: Seeing SPA Instead of API Response

This means the fix might not be working. Check:

```bash
# 1. Verify server.js has the API_ROUTE_PATTERNS
grep -n "API_ROUTE_PATTERNS" server.js
# Should show lines ~9407-9418

# 2. Verify the pattern matches your endpoint
node -e "
const patterns = [/^\/notify\/shuttle\//];
const path = '/notify/shuttle/employees';
console.log('Path:', path);
console.log('Matches:', patterns.some(p => p.test(path)) ? 'YES' : 'NO');
"
# Should output: Matches: YES

# 3. Check if middleware order is correct
grep -n "app.get.*notify.*splat\|registerFlutterPushRoutes\|registerAuthController" server.js
# Shuttle routes should be registered BEFORE the app.get('/notify/*') SPA fallback
```

### Problem: Error "Cannot find module" or Build Errors

```bash
# Rebuild everything
npm run build
npm install

# Try restarting after rebuild
npm start
```

## Rollback (If Needed)

If something goes wrong after deployment, you can rollback to the previous version:

```bash
# Revert to the commit before the fix
git revert HEAD
# or go back to a specific commit
git reset --hard a4cf075

# Restart the server
npm start
```

## Verification Checklist

After deployment, verify:

- [ ] Server started without errors
- [ ] Logs show `[SHUTTLE] ✓ Shuttle endpoints configured`
- [ ] API requests return 200/401 (not 404)
- [ ] Browser DevTools shows proper status codes
- [ ] Session cookies are being sent correctly
- [ ] Flutter web app can fetch shuttle data

## Git Commit Details

**Commit:** `abb1cc1`
**Date:** 2026-11-18
**Files Changed:**
- `server.js` (Added API route pattern detection)

**Diff Summary:**
- Added `API_ROUTE_PATTERNS` array (11 lines)
- Modified `app.get('/notify/*splat')` middleware (8 lines)
- Total: ~20 lines changed

## References

- **Issue:** `/notify/shuttle/employees` returns 404
- **Root Cause:** Flutter SPA fallback middleware was serving `index.html` instead of routing to API handlers
- **Solution:** Add pattern matching to skip SPA fallback for API routes
- **Affected Endpoints:**
  - `/notify/shuttle/employees`
  - `/notify/shuttle/stations`
  - `/notify/shuttle/orders/user`
  - `/notify/shuttle-reminders/*`
  - And other `/notify/api/` and `/notify/auth/` paths

## Support

If you encounter issues:
1. Check the troubleshooting section above
2. Verify all deployment steps were followed
3. Check the server logs for specific error messages
4. Ensure the commit `abb1cc1` is in your deployed code
5. Contact support with the error message and logs
