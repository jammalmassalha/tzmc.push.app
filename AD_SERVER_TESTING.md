# AD Server Integration APIs - Testing Guide

## Overview

This guide provides comprehensive testing procedures for the two new AD server integration APIs.

## Prerequisites

- curl or Postman installed
- Access to main server (https://tzmc.app)
- Valid `APP_SERVER_TOKEN` from main server `.env`
- Database migration completed
- Server.js running with new endpoints

## Test Environment Setup

### 1. Get Your Token

```bash
# Option A: From main server .env
ssh user@tzmc.app
cat /app/.env | grep APP_SERVER_TOKEN

# Option B: Generate new token (requires restart)
openssl rand -hex 32
# Save this output

# Option C: Use test token (for development only)
TEST_TOKEN="a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6"
```

### 2. Create Test Data

Before testing, ensure you have password reset requests in VERIFIED state:

```bash
# Create a test request by signing up and verifying birth year via UI
# Or insert directly into database:

mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes
# Retrieve the password from the approved server-side secret store.

INSERT INTO password_reset_requests 
(user_id, request_type, status, birth_year, birth_year_verified, expires_at, created_at)
VALUES 
('0546799693', 'VERIFY_YEAR', 'VERIFIED', '1985', 1, NOW() + INTERVAL 24 HOUR, NOW());

# Verify it was created
SELECT id, user_id, status FROM password_reset_requests WHERE user_id = '0546799693';
```

---

## Test Suite

### Test 1: API Connectivity

**Objective**: Verify API endpoints are accessible

```bash
# Test endpoint accessibility (should not error on SSL/404)
curl -v https://tzmc.app/notify/reset-password/ad/get-new-requests

# Expected: 400 error (missing token) instead of 404 (endpoint not found)
# This confirms endpoint exists
```

### Test 2: API 1 - Missing Token

**Objective**: Verify token validation

```bash
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests"

# Expected Response (400/401)
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}
```

### Test 3: API 1 - Invalid Token

**Objective**: Verify token authentication

```bash
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=invalid_token"

# Expected Response (401)
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}
```

### Test 4: API 1 - Valid Token, No Requests

**Objective**: Verify API returns empty list when no requests

```bash
# First, delete all test requests (if any)
mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes <<EOF
DELETE FROM password_reset_requests;
EOF

# Now test with valid token
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN"

# Expected Response (200)
{
  "result": "success",
  "data": [],
  "pagination": {
    "limit": 50,
    "offset": 0,
    "total": 0,
    "hasMore": false
  }
}
```

### Test 5: API 1 - With Test Requests

**Objective**: Verify API returns requests

```bash
# Insert test requests
mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes <<EOF
INSERT INTO password_reset_requests 
(user_id, request_type, status, birth_year, birth_year_verified, expires_at, created_at)
VALUES 
('0546799693', 'VERIFY_YEAR', 'VERIFIED', '1985', 1, DATE_ADD(NOW(), INTERVAL 24 HOUR), NOW()),
('0502101980', 'SUBMIT_PASSWORD', 'VERIFIED', '1980', 1, DATE_ADD(NOW(), INTERVAL 24 HOUR), NOW()),
('0502152101', 'VERIFY_YEAR', 'VERIFIED', '1990', 1, DATE_ADD(NOW(), INTERVAL 24 HOUR), NOW());
EOF

# Test with valid token
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN"

# Expected Response (200)
{
  "result": "success",
  "data": [
    {
      "id": 1,
      "user_id": "0546799693",
      "request_type": "VERIFY_YEAR",
      "status": "VERIFIED",
      "windows_update_status": null,
      "created_at": "2026-11-19T10:00:00.000Z",
      "attempt_count": 1
    },
    {
      "id": 2,
      "user_id": "0502101980",
      "request_type": "SUBMIT_PASSWORD",
      "status": "VERIFIED",
      "windows_update_status": null,
      "created_at": "2026-11-19T10:01:00.000Z",
      "attempt_count": 1
    },
    {
      "id": 3,
      "user_id": "0502152101",
      "request_type": "VERIFY_YEAR",
      "status": "VERIFIED",
      "windows_update_status": null,
      "created_at": "2026-11-19T10:02:00.000Z",
      "attempt_count": 1
    }
  ],
  "pagination": {
    "limit": 50,
    "offset": 0,
    "total": 3,
    "hasMore": false
  }
}
```

### Test 6: API 1 - Pagination

**Objective**: Verify pagination works

```bash
# Test with limit=2
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN&limit=2&offset=0"

# Expected: 2 results, hasMore=true
# Then test offset=2
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN&limit=2&offset=2"

# Expected: 1 result, hasMore=false
```

### Test 7: API 2 - Missing Token

**Objective**: Verify token validation on POST

```bash
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "requestId": 1,
    "status": "SUCCESS"
  }'

# Expected Response (401)
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}
```

### Test 8: API 2 - Invalid Token

**Objective**: Verify token authentication on POST

```bash
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "invalid_token",
    "requestId": 1,
    "status": "SUCCESS"
  }'

# Expected Response (401)
{
  "error": "Unauthorized",
  "message": "Invalid or missing AD server token"
}
```

### Test 9: API 2 - Missing Required Fields

**Objective**: Verify field validation

```bash
# Missing requestId
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "status": "SUCCESS"
  }'

# Expected Response (400)
{
  "error": "Missing required fields",
  "message": "requestId and status are required"
}

# Missing status
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 1
  }'

# Expected Response (400)
{
  "error": "Missing required fields",
  "message": "requestId and status are required"
}
```

### Test 10: API 2 - Invalid Status Value

**Objective**: Verify status validation

```bash
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 1,
    "status": "INVALID_STATUS"
  }'

# Expected Response (400)
{
  "error": "Invalid status",
  "message": "Status must be one of: IN_PROGRESS, SUCCESS, FAILED"
}
```

### Test 11: API 2 - Successful Update (SUCCESS)

**Objective**: Verify successful status update

```bash
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 1,
    "status": "SUCCESS",
    "response": "Password successfully updated in Windows AD",
    "adServer": "AD-TEST-SERVER"
  }'

# Expected Response (200)
{
  "result": "success",
  "data": {
    "id": 1,
    "user_id": "0546799693",
    "status": "COMPLETED",
    "windows_update_status": "SUCCESS",
    "updated_at": "2026-11-19T10:15:30.000Z"
  },
  "message": "Request status updated to SUCCESS"
}

# Verify status changed in database
mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes <<EOF
SELECT id, user_id, status, windows_update_status FROM password_reset_requests WHERE id = 1;
EOF

# Expected: status=COMPLETED, windows_update_status=SUCCESS
```

### Test 12: API 2 - Update Status (FAILED)

**Objective**: Verify failed status update

```bash
# First, create new request for this test
mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes <<EOF
INSERT INTO password_reset_requests 
(user_id, request_type, status, birth_year, birth_year_verified, expires_at, created_at)
VALUES 
('0502101980', 'SUBMIT_PASSWORD', 'VERIFIED', '1980', 1, DATE_ADD(NOW(), INTERVAL 24 HOUR), NOW());
EOF

# Update with FAILED status
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 2,
    "status": "FAILED",
    "response": "User account locked in Windows AD",
    "adServer": "AD-TEST-SERVER"
  }'

# Expected Response (200)
{
  "result": "success",
  "data": {
    "id": 2,
    "user_id": "0502101980",
    "status": "FAILED",
    "windows_update_status": "FAILED",
    "updated_at": "2026-11-19T10:16:00.000Z"
  },
  "message": "Request status updated to FAILED"
}

# Verify - request should still be in DB (not completed)
mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes <<EOF
SELECT id, user_id, status, windows_update_status FROM password_reset_requests WHERE id = 2;
EOF

# Expected: status=FAILED, windows_update_status=FAILED
```

### Test 13: API 2 - Update Status (IN_PROGRESS)

**Objective**: Verify in-progress status update

```bash
# Create another test request
mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes <<EOF
INSERT INTO password_reset_requests 
(user_id, request_type, status, birth_year, birth_year_verified, expires_at, created_at)
VALUES 
('0502152101', 'VERIFY_YEAR', 'VERIFIED', '1990', 1, DATE_ADD(NOW(), INTERVAL 24 HOUR), NOW());
EOF

# Update with IN_PROGRESS status
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 3,
    "status": "IN_PROGRESS",
    "adServer": "AD-TEST-SERVER"
  }'

# Expected Response (200)
{
  "result": "success",
  "data": {
    "id": 3,
    "user_id": "0502152101",
    "status": "IN_PROGRESS",
    "windows_update_status": "IN_PROGRESS",
    "updated_at": "2026-11-19T10:17:00.000Z"
  },
  "message": "Request status updated to IN_PROGRESS"
}
```

### Test 14: API 2 - Invalid Request ID

**Objective**: Verify error handling for missing requests

```bash
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 999999,
    "status": "SUCCESS"
  }'

# Expected Response (404)
{
  "error": "Request not found",
  "message": "Request ID not found or not in VERIFIED status"
}
```

### Test 15: API 2 - Already Processed Request

**Objective**: Verify cannot update already-processed requests

```bash
# Try to update request 1 again (already set to COMPLETED)
curl -X POST "https://tzmc.app/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "YOUR_TOKEN",
    "requestId": 1,
    "status": "SUCCESS"
  }'

# Expected Response (404)
{
  "error": "Request not found",
  "message": "Request ID not found or not in VERIFIED status"
}

# This prevents double-updating a request
```

### Test 16: Audit Logging

**Objective**: Verify all operations are logged

```bash
# Check audit log entries
mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes <<EOF
SELECT id, request_id, action, status_before, status_after, created_at 
FROM password_reset_audit_log 
WHERE request_id IN (1, 2, 3)
ORDER BY created_at DESC;
EOF

# Expected audit entries:
# - create_request (PENDING)
# - update_status_from_ad (VERIFIED -> COMPLETED) for request 1
# - update_status_from_ad (VERIFIED -> FAILED) for request 2
# - update_status_from_ad (VERIFIED -> IN_PROGRESS) for request 3
```

### Test 17: Pagination Limits

**Objective**: Verify limit constraints

```bash
# Test limit > 500 (should be capped)
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN&limit=1000"

# Expected: limit capped to 500

# Test negative offset
curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN&offset=-1"

# Expected: 400 error
```

### Test 18: Performance - Large Batch

**Objective**: Verify API performance with large result sets

```bash
# Insert 100 test requests
mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes <<EOF
INSERT INTO password_reset_requests 
(user_id, request_type, status, birth_year, birth_year_verified, expires_at, created_at)
SELECT 
  CONCAT('user_', LPAD(id, 5, '0')),
  'VERIFY_YEAR',
  'VERIFIED',
  '1985',
  1,
  DATE_ADD(NOW(), INTERVAL 24 HOUR),
  NOW()
FROM (
  SELECT @row := @row + 1 as id 
  FROM (SELECT @row:=0) r, 
       information_schema.tables t1, 
       information_schema.tables t2 
  LIMIT 100
) numbers;
EOF

# Test fetching with limit=100
time curl "https://tzmc.app/notify/reset-password/ad/get-new-requests?token=YOUR_TOKEN&limit=100"

# Expected: Response time < 500ms
```

---

## Automated Test Script

Create `test-ad-apis.sh`:

```bash
#!/bin/bash

# Configuration
TOKEN=${1:-"YOUR_TOKEN"}
BASE_URL="https://tzmc.app"
TESTS_PASSED=0
TESTS_FAILED=0

# Color codes
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m' # No Color

echo "===== AD Server Integration API Tests ====="
echo "Token: ${TOKEN:0:16}..."
echo ""

# Test 1: Missing token
echo "Test 1: Missing token..."
response=$(curl -s "$BASE_URL/notify/reset-password/ad/get-new-requests")
if echo "$response" | grep -q "Unauthorized"; then
  echo -e "${GREEN}✓ PASSED${NC}"
  ((TESTS_PASSED++))
else
  echo -e "${RED}✗ FAILED${NC}: $response"
  ((TESTS_FAILED++))
fi

# Test 2: Valid token
echo "Test 2: Valid token..."
response=$(curl -s "$BASE_URL/notify/reset-password/ad/get-new-requests?token=$TOKEN")
if echo "$response" | grep -q "result"; then
  echo -e "${GREEN}✓ PASSED${NC}"
  ((TESTS_PASSED++))
else
  echo -e "${RED}✗ FAILED${NC}: $response"
  ((TESTS_FAILED++))
fi

# Test 3: POST without token
echo "Test 3: POST without token..."
response=$(curl -s -X POST "$BASE_URL/notify/reset-password/ad/update-status" \
  -H "Content-Type: application/json" \
  -d '{"requestId": 1, "status": "SUCCESS"}')
if echo "$response" | grep -q "Unauthorized"; then
  echo -e "${GREEN}✓ PASSED${NC}"
  ((TESTS_PASSED++))
else
  echo -e "${RED}✗ FAILED${NC}: $response"
  ((TESTS_FAILED++))
fi

echo ""
echo "===== Test Summary ====="
echo -e "${GREEN}Passed: $TESTS_PASSED${NC}"
echo -e "${RED}Failed: $TESTS_FAILED${NC}"
echo "Total: $((TESTS_PASSED + TESTS_FAILED))"
```

Usage:
```bash
chmod +x test-ad-apis.sh
./test-ad-apis.sh "YOUR_TOKEN"
```

---

## Checklist for Complete Testing

```bash
✓ API Connectivity
  ├─ [ ] Endpoints accessible
  ├─ [ ] No SSL errors
  └─ [ ] No 404 errors

✓ Authentication
  ├─ [ ] Missing token rejected (GET)
  ├─ [ ] Invalid token rejected (GET)
  ├─ [ ] Missing token rejected (POST)
  ├─ [ ] Invalid token rejected (POST)
  └─ [ ] Valid token accepted (both)

✓ API 1: Get New Requests
  ├─ [ ] Returns empty array when no requests
  ├─ [ ] Returns requests with VERIFIED status
  ├─ [ ] Pagination works (limit/offset)
  ├─ [ ] Limit capped at 500
  ├─ [ ] hasMore flag works correctly
  └─ [ ] Response time < 500ms

✓ API 2: Update Status
  ├─ [ ] Missing requestId rejected
  ├─ [ ] Missing status rejected
  ├─ [ ] Invalid status rejected
  ├─ [ ] Status SUCCESS updates request to COMPLETED
  ├─ [ ] Status FAILED updates request to FAILED
  ├─ [ ] Status IN_PROGRESS updates request to IN_PROGRESS
  ├─ [ ] Cannot update non-existent request (404)
  ├─ [ ] Cannot update already-completed request (404)
  └─ [ ] Response time < 500ms

✓ Audit Logging
  ├─ [ ] All GET requests logged
  ├─ [ ] All POST requests logged
  ├─ [ ] Audit entries include action, before/after status
  └─ [ ] Timestamps are accurate

✓ Error Handling
  ├─ [ ] 400 errors for bad input
  ├─ [ ] 401 errors for auth failure
  ├─ [ ] 404 errors for not found
  ├─ [ ] 500 errors handled gracefully
  └─ [ ] Error messages are descriptive
```

---

## Cleanup

After testing, delete test data:

```bash
mysql -h localhost -u jmassalh_subscribes -p jmassalh_subscribes <<EOF
DELETE FROM password_reset_requests WHERE user_id LIKE 'user_%' OR user_id LIKE 'test_%';
DELETE FROM password_reset_audit_log;
EOF
```

---

## Support

If tests fail:
1. Check server logs: `tail -f /var/log/app.log`
2. Verify token is correct: `grep APP_SERVER_TOKEN .env`
3. Verify database migration ran: Check for tables in MySQL
4. Verify server is running: `curl https://tzmc.app/health` (or any endpoint)
5. Check SSL certificates: `curl -v https://tzmc.app`

---

**Last Updated**: 2026-11-19
