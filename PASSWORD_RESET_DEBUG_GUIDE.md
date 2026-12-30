# Password Reset Feature - Debugging Guide

## Overview

The password reset feature is a **TWO-STEP workflow**:

1. **Step 1: Verify Birth Year** → User enters birth year → Status transitions to `VERIFIED`, password is `NULL`
2. **Step 2: Submit Password** → User enters new password → Status transitions to `COMPLETED`, password is encrypted and stored
3. **Step 3: AD Server Processes** → AD server fetches request → Sets `windows_update_status = SUCCESS` after password is set in Active Directory

The authenticated status endpoint reports a final message only when the Windows
update succeeds or fails. A submitted password with `windows_update_status`
`PENDING` or `IN_PROGRESS` is still being processed, even when the request's
main status is `COMPLETED`. The latest unexpired submitted request is scoped to
the authenticated user; an optional `requestId` selects that user's request.
Failure details remain in the database for operators rather than being shown to
the user.

Reset by username is temporarily disabled at the application server for all
username-reset endpoints. Existing requests are not removed from Google Sheets.
The separate self-service reset remains available.

## Common Issues and Solutions

### Issue: Password is `NULL` in database

**Cause**: The `/reset-password/submit` endpoint was not called successfully.

**Solution**: Ensure you're completing BOTH steps:
1. Enter birth year and verify (Step 1)
2. Enter new password meeting requirements (Step 2)
3. Submit password (Step 2)

If you skip step 2 or the submit fails, the password won't be stored.

### Issue: `data:[]` returned from `/reset-password/ad/get-new-requests`

**Cause**: The query filters for:
- `status = 'COMPLETED'` (not `'VERIFIED'`)
- `new_password_encrypted IS NOT NULL`

If the password submit didn't succeed, these conditions aren't met.

**Solution**: Check the database:
```sql
SELECT * FROM password_reset_requests WHERE user_id = '0546799693';
SELECT * FROM password_reset_audit_log WHERE request_id = 1;
```

The audit log should show:
- `store_birth_year` → status changes to `PENDING`
- `verify_birth_year` → status changes to `VERIFIED`
- `store_encrypted_password` → status changes to `COMPLETED` ← **This is what's missing**

If this entry is missing, the submit endpoint wasn't called or failed silently.

## Local Testing Setup

### ⚠️ Important: Localhost Only Works on Web/Emulator

The `developmentLocal` config uses `http://127.0.0.1:3000` which **only works on**:
- Web browser (same machine)
- Android emulator
- iOS simulator

**Physical iOS/Android devices CANNOT reach localhost (127.0.0.1).**

### For Physical Device Testing

Use the production backend URL:

```dart
Env.initialize(EnvironmentConfig.production);
```

This points to `https://tzmc.app/notify` which physical devices can reach.

### For Web/Emulator Testing (Localhost)

#### Step 1: Use Local Development Configuration

In `flutter_app/lib/main.dart`, initialize with local backend:

```dart
Env.initialize(EnvironmentConfig.developmentLocal);  // ← Use local config
```

The local config is defined in `flutter_app/lib/core/config/environment.dart`:
```dart
static const EnvironmentConfig developmentLocal = EnvironmentConfig(
  environment: Environment.development,
  baseUrl: 'http://127.0.0.1:3000',  // ← Points to localhost (web/emulator only)
  enableLogging: true,
  enableAnalytics: false,
);
```

#### Step 2: Run Local Backend Server

Ensure your Node.js backend is running on `http://127.0.0.1:3000`:

```bash
npm install
npm start  # or npm run dev
```

#### Step 3: Run Flutter Web/Emulator

Build and run the Flutter app pointing to your local backend:

```bash
flutter run  # (web or emulator)
```

#### Step 4: Test the Full Workflow

1. Open password reset screen in Flutter app
2. Enter user ID (e.g., `0546799693`)
3. Enter birth year (e.g., `1985`)
4. Verify birth year (Step 1 complete - should see "VERIFIED" in audit log)
5. Enter new password meeting requirements
6. Submit password (Step 2 - should see "store_encrypted_password" in audit log)

#### Step 5: Verify in Database

```sql
-- Check password is stored
SELECT id, user_id, status, new_password_encrypted, created_at, updated_at 
FROM password_reset_requests 
WHERE user_id = '0546799693';

-- Should show status='COMPLETED' and new_password_encrypted IS NOT NULL

-- Check audit log
SELECT action, status_before, status_after, details, created_at
FROM password_reset_audit_log 
WHERE request_id = 1 
ORDER BY created_at;

-- Should show progression:
-- create_request: NULL → PENDING
-- store_birth_year: PENDING → PENDING
-- verify_birth_year: PENDING → VERIFIED
-- store_encrypted_password: VERIFIED → COMPLETED  ← Key step
```

## API Endpoints

### Password Reset Endpoints

#### 1. Verify Birth Year
```
POST /reset-password/verify-year
{
  "user": "0546799693",
  "birthYear": "1985"
}
```

**Response on success:**
```json
{
  "verified": true,
  "message": "Birth year matched"
}
```

**Database change**: `status` → `VERIFIED`, `password` → `NULL`

#### 2. Submit Password (THE KEY STEP)
```
POST /reset-password/submit
{
  "user": "0546799693",
  "password": "NewPassword123!@#"
}
```

**Response on success:**
```json
{
  "requestId": 1,
  "message": "Password submitted and encrypted successfully",
  "status": "stored_in_database"
}
```

**Database change**: `status` → `COMPLETED`, `new_password_encrypted` → `<encrypted_password>`

#### 3. Get New Requests (AD Server)
```
GET /reset-password/ad/get-new-requests?token=<token>&limit=5
```

**Response (only returns COMPLETED + non-NULL password):**
```json
{
  "result": "success",
  "data": [
    {
      "id": 1,
      "user_id": "0546799693",
      "username": "JMASSALHA",
      "status": "COMPLETED",
      "new_password_encrypted": "...",
      "windows_update_status": "PENDING"
    }
  ]
}
```

## Debugging Checklist

- [ ] Backend server running on `http://127.0.0.1:3000`
- [ ] Flutter app initialized with `EnvironmentConfig.developmentLocal`
- [ ] Flutter app can reach backend (check network logs)
- [ ] Birth year verification completes (audit log shows `verify_birth_year`)
- [ ] Password submit completes (audit log shows `store_encrypted_password`)
- [ ] Database shows `status='COMPLETED'` and `new_password_encrypted IS NOT NULL`
- [ ] AD server endpoint returns data in `data` array

## Recent Fixes (Commits)

### b0c0533: MySQL LIMIT/OFFSET Fix
Fixed prepared statement errors: MySQL doesn't support parameterized `LIMIT`/`OFFSET`.
Changed from `LIMIT ?` to `LIMIT ${limit}` using template literals.

**Files affected:**
- `backend/src/services/password-reset.service.js`
- `backend/src/services/shuttle-orders.service.js`
- `backend/src/services/shuttle-operations-orders.service.js`

### 2d3152b: Query Filter Update
Updated `getNewRequests()` to filter for `status='COMPLETED'` AND `new_password_encrypted IS NOT NULL`.

**File affected:** `backend/src/services/password-reset.service.js`

### 6af1972: Windows Update Status Fix
Changed from setting `windows_update_status='SUCCESS'` to `windows_update_status='PENDING'` when password is submitted.

**Reason:** AD server endpoint only fetches records with `windows_update_status IN ('PENDING', 'FAILED')`.

**File affected:** `server.js` (line ~8850)

### 6a0ebd9: Request Type Filter Fix
Fixed submit endpoint to find both `'SUBMIT_PASSWORD'` and `'VERIFY_YEAR'` request types.

**File affected:** `backend/src/services/password-reset.service.js`

### 4952af9: Added Detailed Logging
Added comprehensive logging to `/reset-password/submit` endpoint for debugging:
- Log incoming parameters
- Log request lookup/creation
- Log password storage and status updates

**File affected:** `server.js`

### f0c3792: Local Development Config
Added `EnvironmentConfig.developmentLocal` for testing with local backend.

**File affected:** `flutter_app/lib/core/config/environment.dart`

## Next Steps

1. Use the local development configuration to test with your local backend
2. Monitor the browser/app network logs to see actual request/response payloads
3. Check the server console logs (should show detailed logging from commit 4952af9)
4. Verify each step completes in the audit log
5. Once verified locally, test against production backend (`EnvironmentConfig.production`)
