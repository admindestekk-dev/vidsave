# Backend authentication

## Cloud Run and Firebase Hosting

The root `Dockerfile` installs `backend/requirements.txt` and ffmpeg, verifies
`/usr/bin/ffmpeg`, and starts Gunicorn on the Cloud Run `PORT` (8080 by default).
The backend passes this ffmpeg path to yt-dlp when it is available; otherwise
it searches `PATH` for local installations. The `backend/Dockerfile` provides
the same runtime when deploying `backend` as the source directory. Both
`.dockerignore` files allow only the backend files needed by the image; update
their allowlists if the backend gains additional runtime files.

`firebase.json` serves the existing `public` directory and forwards `/api/**`
and `/download` to the Cloud Run service `vidsave-backend` in `us-central1`.
Deploy the service with that name and region, or change both rewrites to match
the actual service. Configure Cloud Run to allow unauthenticated invocation so
Firebase Hosting can reach it; the backend still requires its API key. Supply
`VIDSAVE_API_KEY` and any other required credentials as Cloud Run secrets or
environment variables, not in the container image. Deploy the service before
deploying Firebase Hosting. After deployment, an authenticated request to
`/api/health` should report `canTranscode: true` and
`ffmpeg: "/usr/bin/ffmpeg"`.

This configuration alone does not make the backend state durable or
multi-instance safe: job state and temporary files are local to an instance,
and the SQLite database is ephemeral. Background jobs also need CPU after the request
ends. Instance restarts or routing requests to different instances can lose
data or jobs; production use requires durable shared storage and a suitable
background-job architecture. Firebase Hosting also imposes a request timeout,
which can interrupt long downloads.

## Firebase Storage downloads

The default bucket is `vidsave-800ba.firebasestorage.app` from the Firebase
project configuration. Set `FIREBASE_STORAGE_BUCKET` to another bucket name
without `gs://` to override it.
Video and MP3 jobs download and process temporary files locally, upload the
result to the `vidsave-downloads/` prefix, remove local artifacts, and return a
V4 signed URL valid for one hour. The code does not grant public access;
configure bucket IAM and ACLs to prevent public access. Anyone holding a signed
URL can use it until it expires. Photo downloads retain their existing proxy behavior.
`firebase-admin` is already listed in both requirements files.

Before starting downloads, add the following lifecycle rule to the bucket,
preserving any existing rules. The backend verifies the rule on first use and
caches the result until the process restarts:

```json
{
  "action": {"type": "Delete"},
  "condition": {"age": 1, "matchesPrefix": ["vidsave-downloads/"]}
}
```

Cloud Storage performs lifecycle deletion asynchronously: objects become
eligible after one day, but deletion is not guaranteed at exactly 24 hours.
Bucket versioning, soft delete, retention policies, or other lifecycle rules
can affect actual retention. Configure those settings and monitor storage
costs as appropriate.

The Cloud Run service account needs permission to read bucket metadata,
create objects and read them through signed URLs. With Cloud Run's default
credentials it also needs IAM `iam.serviceAccounts.signBlob` permission on
the signing service account (for example via Service Account Token Creator).
Alternatively, the existing `GOOGLE_APPLICATION_CREDENTIALS_JSON` secret can
supply service-account credentials; never bake credentials into the image.
Downloads fail explicitly if the bucket, lifecycle rule, upload, or signing is
unavailable. The local temporary file is removed after upload and on errors.

Install `backend/requirements.txt` (the root requirements file is used by Render).
TikTok extraction uses yt-dlp's Chrome impersonation with `curl-cffi` and its
`app_info` extractor option, which tries the mobile API before the webpage.
Both dependencies must be installed in the same Python environment as yt-dlp.
The requirements files leave yt-dlp unpinned; a fresh installation uses the
latest available release. Render's build also upgrades an existing installation.
Impersonation does not guarantee access: private content, regional restrictions,
rate limits, or a platform HTTP 403 can still prevent a download.

For Instagram, set `INSTAGRAM_COOKIES_TXT` to the **contents** of a
Netscape-format cookie file for an account authorized to view the content,
not its path. Actual line breaks and literal `\n` sequences are supported.
Keep this value secret and outside version control. At startup the server
writes it to `/tmp/instagram_cookies.txt` (with owner-only permissions on
POSIX systems) and passes the file to all yt-dlp invocations. yt-dlp may update that temporary
file. Restart the server after changing the environment variable. If the file
cannot be created, startup fails. Alternatively, place a Netscape-format cookie
file at `/secrets/cookies.txt`; Instagram uses it when neither the environment
variable nor a database cookie is available, and TikTok uses it when the
environment cookie is not configured. The server copies it to
`/tmp/cookies.txt` before use, so the mounted secret can remain read-only;
the temporary directory must be writable. Instagram links are resolved through
their redirects using the selected cookies and a browser User-Agent. If a
share link cannot be resolved, yt-dlp receives the original link and attempts
to resolve it. When no Instagram cookies are available or
Instagram rejects access, the API reports `INSTAGRAM_LOGIN_REQUIRED`.
Cookies can expire and access remains subject to Instagram's policies.
By default Instagram video jobs prefer separate MP4 video and M4A audio streams.
For an explicitly selected quality, `POST /api/resolve` accepts `maxHeight`
for video (pixels) or `audioBitrate` for MP3 (`128K`, `192K`, `256K`, or
`320K`); the legacy `height` field remains supported for either kind. Video
selection uses the best available quality at or below the requested maximum.
If no suitable format exists, the request fails rather than exceeding the cap.
Install ffmpeg on the server for video merging and selected-bitrate MP3
conversion. The backend does not reject videos based on minimum file size or
duration.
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
rejected.

`POST /api/auth/google` accepts `idToken`, a **Firebase Authentication ID
token**, not a Google OAuth ID token. Only verified Google-provider identities
with verified email are accepted. Existing password accounts are not
automatically linked; Firebase UID/email conflicts require account recovery.
Old profile-only Google sessions are revoked at backend initialization and
again when the account first signs in with a verified Firebase token.

