# Backend authentication and purchases

Install `backend/requirements.txt` (the root requirements file is used by Render).
TikTok extraction uses yt-dlp's Chrome impersonation with `curl-cffi` and its
`app_info` extractor option, which tries the mobile API before the webpage.
Both dependencies must be installed in the same Python environment as yt-dlp.
Impersonation does not guarantee access: private content, regional restrictions,
rate limits, or a platform HTTP 403 can still prevent a download.

For Instagram, set `INSTAGRAM_COOKIES_TXT` to the **contents** of a
Netscape-format cookie file for an account authorized to view the content,
not its path. Actual line breaks and literal `\n` sequences are supported.
Keep this value secret and outside version control. At startup the server
writes it to `/tmp/instagram_cookies.txt` (with owner-only permissions on
POSIX systems) and passes the file to all yt-dlp invocations. yt-dlp may update that temporary
file. Restart the server after changing the environment variable. If the file
cannot be created, startup fails. When no Instagram cookies are available or
Instagram rejects access, the API reports `INSTAGRAM_LOGIN_REQUIRED`.
Cookies can expire and access remains subject to Instagram's policies.
Instagram video jobs prefer separate MP4 video and M4A audio streams and merge
them into MP4 using ffmpeg, falling back to a single available format. Install
ffmpeg on the server for downloads that require merging. The backend does not
reject videos based on minimum file size or duration.
Set `VIDSAVE_API_KEY` in the process environment or in the project-root `.env`
file; `.env` values are loaded without overriding values already supplied by
the hosting environment. Keep `.env` out of version control. Requests return
`api_key.not_configured` (503) when the server key is missing and
`api_key.invalid` (401) when `X-Api-Key` is absent or incorrect.

The shared per-IP request limit defaults to `600 per minute`. Override it with
`VIDSAVE_RATE_LIMIT` (for example `1200 per minute`) for the deployment's
expected batch size. `VIDSAVE_RATE_LIMIT_STORAGE_URI` can point to shared
storage such as Redis when running multiple workers.

Supply `GOOGLE_APPLICATION_CREDENTIALS_JSON` as a
secret environment variable containing the complete service-account JSON, not
a file path. Never commit or log it. The Firebase project defaults to the
service account's `project_id`; set `FIREBASE_PROJECT_ID` if the intended
Firebase project is different. Enable Google sign-in in Firebase Authentication.
Do not set `FIREBASE_AUTH_EMULATOR_HOST` in this backend: emulator tokens are
rejected. Give the service account access to the app in Google Play Console
and enable the Android Publisher API in its Google Cloud project.

`POST /api/auth/google` accepts `idToken`, a **Firebase Authentication ID
token**, not a Google OAuth ID token. Only verified Google-provider identities
with verified email are accepted. Existing password accounts are not
automatically linked; Firebase UID/email conflicts require account recovery.
Old profile-only Google sessions are revoked at backend initialization and
again when the account first signs in with a verified Firebase token.

`POST /api/auth/verify-purchase` requires an app bearer session and a Play
purchase token (`token`, `purchaseToken`, or `serverVerificationData`). The
backend verifies package `dev.admindestekk.vidsave` and product
`vidsave_premium_monthly` via Android Publisher. Only paid, unexpired purchases
qualify; trial and pending purchases are not granted premium. Repeated
verification uses Google's expiry, not a 30-day extension. Token hashes are
permanently bound to the first app account, including across account deletion;
linked replacement tokens inherit that ownership. A stolen token can still be
claimed by whoever submits it first: use Play obfuscated account IDs and a
recovery process if stronger purchase-to-account binding is required.

Existing legacy entitlements cannot be proven and are ignored until verified
again. Premium entitlements are granted only after Google Play purchase
verification.

Configuration failures return `google.config_unavailable` (503), Play or
Firebase upstream failures `google.upstream_unavailable` (502), and malformed
Play responses `google.upstream_invalid` (502). Invalid or inactive purchases
are rejected; a previously claimed purchase found inactive is removed from the
account's entitlement. The database must be persistent and shared between
workers for replay protection. A stored entitlement remains valid until its
last verified expiry: refunds, cancellation, renewal and revocation are not
pushed automatically. Reverify purchases periodically or implement Google
Play real-time developer notifications for timely updates. A client must
acknowledge purchases as required by Play.
