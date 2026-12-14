# App Store and Play Store Review Account

The Flutter app uses the same phone-number and six-digit verification flow on
iOS and Android. The backend supports fixed OTPs for dedicated app-review
accounts, so reviewers do not need access to an SMS inbox.

## Configure a review account

1. Create a dedicated test account through the normal account provisioning
   process. Do not use an employee's personal account. Make sure the account is
   approved/active in the Subscribe system and has only the data and access
   needed for app review.
2. Set `AUTH_CODE_STATIC_USERS` in the server's deployment environment or secret
   manager. Use the format `phone:code`, with a six-digit code:

   ```text
   AUTH_CODE_STATIC_USERS=<review-phone>:<your-unique-six-digit-code>
   ```

   Replace both placeholders with credentials created specifically for your
   review account. Multiple accounts can be separated by commas.
3. Restart/redeploy the backend so it reads the new environment variable. The
   backend skips SMS for configured phones and accepts only their configured
   fixed code.
4. Enter the test phone number and code in the login flow, then add those same
   credentials to App Store Connect's App Review Information and Google Play
   Console's app access instructions.

The OTP is a reusable credential while configured. Treat it as a password:
store it only in deployment secrets and the private store-review forms, never
in the Flutter app, repository, screenshots, or public documentation. Rotate
the code or remove `AUTH_CODE_STATIC_USERS` after review if the account is no
longer needed. Do not grant the review account admin or super-admin access.
