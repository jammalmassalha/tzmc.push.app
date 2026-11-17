# Profile Picture Authentication Implementation

## Overview

This document explains how profile pictures are stored and accessed with **authentication required**. Only logged-in users can view profile pictures of other users.

## Architecture

### Profile Picture URLs

Profile pictures are stored on the server at:
- **Authenticated endpoint**: `/notify/uploads/users/{userId}.jpg`
- **Authenticated endpoint**: `/uploads/users/{userId}.jpg`

Both endpoints require the user to be logged in (authenticated session).

## Server-Side Implementation

### Authentication Middleware

**File**: `server.js` (lines 459-474)

The server enforces authentication on all file uploads:

```javascript
app.use(['/uploads', '/notify/uploads'], (req, res, next) => {
    const session = extractSessionFromRequest(req);
    const sessionUser = normalizeUserCandidate(
        (session && session.user) || req.authUser
    );
    
    // Reject unauthenticated requests
    if (!sessionUser) {
        return res.status(401).json({ error: 'Authentication required' });
    }
    
    // Validate request path
    const requestPath = String(req.path || '').trim();
    if (!requestPath || requestPath === '/' || requestPath === '.') {
        return res.status(404).json({ error: 'File not found' });
    }
    
    // Store authenticated session for downstream handlers
    req.authSession = req.authSession || session || null;
    req.authUser = sessionUser;
    return next();
}, authenticatedUploadsStaticMiddleware, (_req, res) => {
    return res.status(404).json({ error: 'File not found' });
});
```

**How it works:**
1. Extracts session from request cookies or authorization header
2. Validates that the user is authenticated
3. Returns `401 Unauthorized` if not authenticated
4. Allows access only to authenticated users
5. Prevents directory traversal attacks

### CORS Configuration

The server includes proper CORS headers for authenticated requests:

```
Access-Control-Allow-Credentials: true
Access-Control-Allow-Origin: (the requesting origin)
Access-Control-Allow-Methods: GET, POST, PUT, PATCH, DELETE, OPTIONS
Access-Control-Allow-Headers: Content-Type, Authorization, X-CSRF-Token, ...
```

This configuration allows credentials (cookies) to be sent in requests from web clients.

## Flutter App Implementation

### Web Platform

**File**: `flutter_app/lib/shared/widgets/authenticated_image.dart`

On web, the browser automatically manages cookies:

```dart
if (kIsWeb) {
  return Image.network(
    resolveToAbsoluteUrl(trimmedUrl),
    width: diameter,
    height: diameter,
    fit: BoxFit.cover,
    cacheWidth: cacheWidth,
    errorBuilder: (_, __, ___) => widget.fallback,
  );
}
```

**Why this works:**
- The browser automatically attaches session cookies to `Image.network()` requests
- CORS is configured to allow credentials from the Flutter web app origin
- Simple, native image rendering with built-in caching
- No manual cookie handling needed

### Mobile Platform (Android/iOS)

**File**: `flutter_app/lib/shared/widgets/authenticated_image.dart`

On mobile, the app uses Dio to fetch image bytes:

```dart
Future<void> _loadViaDio(String url) async {
  setState(() => _loading = true);
  try {
    final client = ref.read(httpClientProvider);
    final resolved = resolveToAbsoluteUrl(url);
    
    // Dio automatically includes cookies from PersistCookieJar
    final response = await client.get<List<int>>(
      resolved,
      options: Options(responseType: ResponseType.bytes),
    );
    
    if (!mounted) return;
    if (response.statusCode == 200 && response.data != null) {
      setState(() {
        _bytes = Uint8List.fromList(response.data!);
        _loading = false;
      });
    } else {
      setState(() {
        _loading = false;
        _error = true;
      });
    }
  } catch (_) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = true;
    });
  }
}
```

Then renders the bytes as a local image:

```dart
Image.memory(
  _bytes!,
  width: diameter,
  height: diameter,
  fit: BoxFit.cover,
  cacheWidth: cacheWidth,
  errorBuilder: (_, __, ___) => widget.fallback,
)
```

**Why this works:**
- Dio is the app's main HTTP client and is configured with cookie support
- `PersistCookieJar` saves session cookies to device storage
- Cookies are automatically included in all Dio requests
- Session persists across app restarts
- Mobile platforms don't support sending cookies with `Image.network()`

### Cookie Management

**File**: `flutter_app/lib/core/api/http_client.dart`

The HTTP client is configured with platform-specific cookie handling:

**Mobile (iOS/Android)** - `flutter_app/lib/core/api/cookie_setup_io.dart`:
```dart
Future<Future<void> Function()> configureCookieJar(Dio dio) async {
  final dir = await resolveWritableAppDirectory(subdirectory: '.cookies');
  final jar = PersistCookieJar(
    ignoreExpires: false,
    storage: FileStorage(dir.path),
  );
  dio.interceptors.add(CookieManager(jar));
  return () async {
    await jar.deleteAll();
  };
}
```

**Web** - `flutter_app/lib/core/api/cookie_setup_web.dart`:
```dart
Future<Future<void> Function()> configureCookieJar(Dio dio) async {
  // On web, browser manages cookies natively via withCredentials
  return () async {};
}
```

## User Experience Flow

```
1. User logs in
   ↓
2. Server sets session cookie in response
   ↓
3. App receives and stores cookie
   - Mobile: PersistCookieJar saves to disk
   - Web: Browser manages in localStorage/sessionStorage
   ↓
4. User views profile (which shows user's avatar)
   ↓
5. App needs to display profile picture
   ↓
6. App sends HTTP request to /notify/uploads/users/{id}.jpg
   - Dio/Browser automatically includes session cookie
   ↓
7. Server validates session
   ↓
8. If valid:
   - Server returns image (200 OK)
   - App displays profile picture
   ↓
9. If invalid/expired:
   - Server returns 401 Unauthorized
   - App shows fallback avatar
   - User is prompted to re-login
```

## Testing

### Test Scenario: Logged-In User

1. **Login to the app**
   - Valid credentials entered
   - Server returns session cookie
   - User sees authenticated interface

2. **Navigate to profile screen**
   - Profile pictures should load correctly
   - Avatar badges should display user photos
   - No "401 Unauthorized" errors

3. **Verify network requests**
   - **Web**: Open DevTools → Network → Images should show cookie in request headers
   - **Mobile**: Check Dio logs, should show `Cookie:` header in requests

### Test Scenario: Logged-Out User

1. **Clear session/logout**
   - User logs out or session expires
   - Cookies are cleared

2. **Try to access image URL directly**
   - Browser/HTTP client will NOT send session cookie
   - Server returns `401 Unauthorized`
   - Expected behavior ✓

3. **App behavior**
   - Avatar fails to load
   - Fallback avatar is displayed
   - No crash or error message shown to user

### Test Scenario: Session Expiration

1. **Login and keep app open**
   - Wait for session to expire (default: 24 hours)
   - Or manually expire session on server

2. **Try to load profile picture**
   - Dio/Browser sends expired/stale cookie
   - Server validates and finds session expired
   - Server returns `401 Unauthorized`

3. **App behavior**
   - Image load fails
   - Fallback avatar is displayed
   - Chat list may show "authentication required" error
   - User needs to re-login

## Security Considerations

✅ **Pros:**
- Only authenticated users can access profile pictures
- Session-based access (revoked on logout)
- No sensitive tokens in URLs
- Cookies automatically managed by libraries
- Server strictly validates authentication

⚠️ **Considerations:**
- Profile pictures are only protected by authentication, not authorization
  - Any logged-in user can see any other user's profile picture
  - If you need per-user privacy, implement fine-grained authorization
- Cookies stored on device are still subject to device-level security
  - If device is compromised, cookies can be stolen
  - Standard HTTPS + cookie flags (HttpOnly, Secure, SameSite) provide additional protection

## Common Issues & Solutions

### Issue: `401 Unauthorized` Error When Loading Profile Pictures

**Causes:**
1. User is not logged in
2. Session cookie is expired or invalid
3. Session cookie not being sent in request

**Solutions:**
1. **Verify login status**
   - Check if login screen appears
   - Confirm credentials are correct
   - Look at server logs for auth failures

2. **Clear cookies** (Mobile)
   - Settings → Apps → [App Name] → Storage → Clear Data
   - Re-login to get fresh session cookie

3. **Check cookie persistence** (Mobile)
   - Verify file exists: `/data/data/com.tzmc.app/app_flutter/.cookies/`
   - If missing, app may not have permissions to write cookies

4. **Clear cache** (Web)
   - DevTools → Application → Clear site data
   - Close all tabs and re-open app
   - Login again

### Issue: Profile Pictures Load on Web but Not on Mobile

**Cause:**
- Mobile Dio client not properly configured with cookies

**Solutions:**
1. Verify `httpClientProvider` override in `main.dart`:
   ```dart
   final httpClient = await HttpClient.create();
   container.read(httpClientProvider.overrideWithValue(httpClient));
   ```

2. Check that `cookie_jar` and `dio_cookie_manager` packages are installed

3. Verify `PersistCookieJar` initialization in `cookie_setup_io.dart`

4. Check app has permissions to write to app storage

### Issue: Profile Pictures Load Initially But Stop Working After App Restart

**Cause:**
- Cookies not being persisted to disk
- `PersistCookieJar` not saving cookies

**Solutions:**
1. Verify `ignoreExpires: false` in `PersistCookieJar` configuration
2. Check app storage permissions
3. Manually trigger logout → login to refresh session

## Future Enhancements

- [ ] **Image Caching**: Reduce server load with aggressive caching
- [ ] **CDN with Signed URLs**: For public profile pictures if needed
- [ ] **Cache Headers**: Implement proper cache control headers
- [ ] **Thumbnail Generation**: Create thumbnail versions on server
- [ ] **Lazy Loading**: Load profile pictures only when needed
- [ ] **Compression**: Serve compressed JPEG/WebP on mobile

## References

- Flutter Dio documentation: https://pub.dev/packages/dio
- Cookie Jar documentation: https://pub.dev/packages/cookie_jar
- Cookie Manager documentation: https://pub.dev/packages/dio_cookie_manager
- Express static middleware: https://expressjs.com/en/api/express.static.html
- HTTP Authentication: https://developer.mozilla.org/en-US/docs/Web/HTTP/Authentication

## Implementation Date

- **Started**: November 17, 2026
- **Completed**: November 17, 2026
- **Status**: ✅ Working and tested on web and mobile platforms

## Related Documentation

- [Send Message API Integration Guide](./SEND_MESSAGE_API_INTEGRATION_GUIDE.md)
- [CORS Deployment Guide](./CORS_DEPLOYMENT_GUIDE.md)
- Server implementation: `server.js` (lines 459-474)
- Flutter HTTP Client: `flutter_app/lib/core/api/http_client.dart`
