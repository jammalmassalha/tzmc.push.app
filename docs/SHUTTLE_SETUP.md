# Shuttle Endpoint Configuration Guide

## Problem: 404 Not Found on `/notify/shuttle/employees`

When trying to access the shuttle endpoints from the Flutter web app, you get:
```
Failed to load resource: the server responded with a status of 404 (Not Found)
```

## Root Cause

The shuttle endpoints require the `SHUTTLE_USER_ORDERS_URL` environment variable to be configured.  
If this variable is not set, the endpoint returns **503 Service Unavailable** (which may appear as 404 in some contexts).

## Solution: Configure SHUTTLE_USER_ORDERS_URL

### Step 1: Identify Your Shuttle Google Apps Script URL

The shuttle feature requires a Google Apps Script endpoint that handles:
- Getting employee list
- Getting station list
- Submitting shuttle orders
- Checking conflicts

The URL typically looks like:
```
https://script.google.com/macros/s/YOUR_SCRIPT_ID/exec
```

Where `YOUR_SCRIPT_ID` is your Google Apps Script deployment ID.

### Step 2: Set the Environment Variable

Add to your `.env` file or deployment environment:

```bash
SHUTTLE_USER_ORDERS_URL=https://script.google.com/macros/s/YOUR_SCRIPT_ID/exec
```

Replace `YOUR_SCRIPT_ID` with your actual Google Apps Script ID.

### Step 3: Verify Configuration

After setting the environment variable and restarting the server, you should see:

```
[SHUTTLE] ✓ Shuttle endpoints configured: https://script.google.com/macros/s/YOUR_SCRIPT_ID/exec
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

If you don't see these logs, the shuttle controller registration failed.

## Shuttle API Endpoints

Once configured, the following endpoints become available:

### Get Employees List
```
GET /shuttle/employees?user={username}
POST /notify/shuttle/employees
Content-Type: application/json
{
  "user": "{username}",
  "_ts": "{timestamp}"
}
```

**Response:**
```json
{
  "result": "success",
  "data": ["employee1", "employee2", ...]
}
```

### Get Stations List
```
GET /shuttle/stations?user={username}
POST /notify/shuttle/stations
Content-Type: application/json
{
  "user": "{username}",
  "_ts": "{timestamp}"
}
```

**Response:**
```json
{
  "result": "success",
  "data": ["station1", "station2", ...]
}
```

### Get User Orders
```
GET /shuttle/user-orders?user={username}
POST /notify/shuttle/user-orders
Content-Type: application/json
{
  "user": "{username}",
  "_ts": "{timestamp}"
}
```

**Response:**
```json
{
  "result": "success",
  "orders": [...]
}
```

### Submit Order
```
POST /shuttle/orders
Content-Type: application/json
{
  "user": "{username}",
  "employee": "{employee_name}",
  "date": "{YYYY-MM-DD}",
  "time": "{HH:mm}",
  "station": "{station_name}"
}
```

**Response:**
```json
{
  "result": "success",
  "orderId": "...",
  "orderData": {...}
}
```

## Troubleshooting

### Still Getting 404?

1. **Check if SHUTTLE_USER_ORDERS_URL is set:**
   ```bash
   echo $SHUTTLE_USER_ORDERS_URL
   ```

2. **Check server logs on startup:**
   ```
   [SHUTTLE] ✓ Shuttle endpoints configured: ...
   ```
   Or:
   ```
   [SHUTTLE] WARNING: SHUTTLE_USER_ORDERS_URL not configured.
   ```

3. **Restart the server after setting the environment variable:**
   - The configuration is read at startup
   - Changes require a server restart

4. **Try making a direct request:**
   ```bash
   curl -X POST https://tzmc.app/notify/shuttle/employees \
     -H "Content-Type: application/json" \
     -d '{"user":"test123"}' \
     -b "session=your_session_cookie"
   ```

   Expected response (if configured):
   - **200 OK** with `{"result":"success","data":[...]}`
   - **503 Service Unavailable** if Google Apps Script is unreachable
   - **401 Unauthorized** if user is not authenticated

### Getting 503?

This means:
- The endpoint is properly configured
- But the Google Apps Script is not responding
- Check if the Google Apps Script deployment is active
- Verify the script URL is correct
- Check Google Drive quotas and permission settings

### Getting 401?

This means:
- The endpoint is properly configured
- But you're not authenticated
- Login first, then try again
- Verify session cookie is being sent

## Google Apps Script Integration

The shuttle feature integrates with a Google Apps Script that provides:

1. **Employee List**: Returns available employees for shuttle orders
2. **Station List**: Returns available pickup/dropoff stations
3. **Order Submission**: Accepts and processes shuttle order requests
4. **Conflict Detection**: Prevents duplicate orders for the same employee/time/station

The Google Apps Script file (`shuttel.gs` in the repository) contains the implementation.

## For Developers

### Where to Find Configuration

- **Backend**: `backend/controllers/shuttle.controller.js`
- **Routes**: `/shuttle/employees`, `/shuttle/stations`, `/shuttle/user-orders`, `/shuttle/orders`
- **API Service**: `flutter_app/lib/core/api/chat_api_service.dart`
- **UI**: `flutter_app/lib/features/shuttle/`

### Environment Variable Resolution

The `SHUTTLE_USER_ORDERS_URL` is resolved by:
1. `SheetIntegrationService` from `backend/dist/services`
2. Passed to `ShuttleController` as dependency
3. Used in route handlers to fetch employee/station lists

### Conditional Behavior

If `SHUTTLE_USER_ORDERS_URL` is not configured:
- Routes are still registered (GET and POST)
- But handlers return `503 Service Unavailable` with message
- Prevents 404 errors that might confuse clients

## Related Files

- Configuration: `.env` (copy from `.env.example`)
- Google Apps Script: `shuttel.gs`
- Backend Controller: `backend/controllers/shuttle.controller.js`
- Flutter Service: `flutter_app/lib/core/api/chat_api_service.dart`
- Flutter UI: `flutter_app/lib/features/shuttle/presentation/shuttle_screen.dart`

## Managing Shuttle Departure Times

Departure times are stored in the MySQL `shuttle_shift_options` table. On first
startup, the server creates the table and seeds it with `05:00`, `06:00`,
`12:00`, `14:00`, and `22:00`. Both Flutter and the web app load the options
from `GET /shuttle/shifts` instead of maintaining separate lists.

Administrators in `SUPER_ADMIN_USERS` can replace the ordered list through the
shuttle-time management control in the app. Enter one `HH:mm` time per line;
the server rejects invalid or duplicate times and requires at least one entry.
Updates are saved transactionally. The Google Sheets submit value is generated
with a leading apostrophe so the time remains text.

## Next Steps

1. **Get your Google Apps Script ID** from your Google Drive
2. **Set SHUTTLE_USER_ORDERS_URL** in your `.env` file
3. **Restart the server**: `npm start`
4. **Verify routes are registered** in server logs
5. **Test the endpoint**: Use the flutter app to access shuttle features

## Questions?

Refer to:
- Backend implementation: `backend/controllers/shuttle.controller.js`
- API service: `flutter_app/lib/core/api/chat_api_service.dart`
- Configuration service: `backend/dist/services/sheet-integration.service.js`
