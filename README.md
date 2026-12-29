# vid_downloader_app

A new Flutter project.

## Hybrid downloads

Instagram links in the download and preview flows are sent to the configured
backend. Configure `INSTAGRAM_COOKIES_TXT` on the server as described in
[backend setup](backend/README.md); the account must have permission to view
the post. Backend connection and access errors are reported to the user.

To download from an external browser, copy the media page link and open or
return to VidSave. The app presents video and audio download options for the
copied link.

The Browser tab opens web addresses or Google searches, and offers the existing
download flow when an HTML5 video starts playing. YouTube pages are excluded.
The **Uzun Video İndir** card opens this browser with a playback hint. Direct
MP4 streams are written to the device in chunks; HLS (`.m3u8`) playlists are
downloaded and muxed locally with FFmpeg instead of being sent to the backend.
On Android, this flow runs in the existing foreground download service with a
progress notification and partial wake lock, then exports the completed video
to the public gallery.
The private vault remains accessible from the Downloads screen. Android allows
HTTP pages for the browser; HTTP traffic is unencrypted, so prefer HTTPS.

On Android, completed MP4 files are published to `Movies/VidSave`, and MP3,
M4A, AAC, and OGG files to `Music/VidSave`. MKV, WEBM, MOV, and other formats
remain under `Download/VidSave`, while the app retains its own download history
and file.
Android 10+ uses MediaStore without requiring storage write permission. On
Android 9 and earlier, public export requires storage permission; a background
share cannot prompt for it, so grant it in the foreground first. If export
fails, the app's original download remains available and the failure is logged.
Gallery access to other apps' videos and audio is requested separately.

## Backend and app setup

1. Install and start the Flask backend from the repository root:

   ```powershell
   python -m pip install -r backend/requirements.txt
   $env:VIDSAVE_API_KEY = "your-private-key"
   python backend/server.py
   ```

   The backend listens on port `8787` and must be reachable by the device.
   Set `VIDSAVE_API_KEY` in Render's environment as well. If it is missing,
   API and download requests are rejected. Set the same value in the app's
   **Daha Fazlası → Backend bağlantısı** settings.

2. In the app, enter the backend address and API key, then choose
   **Bağlantıyı Sına ve Kaydet**. The URL and key are stored using platform
   encrypted storage. Alternatively, set `API_KEY` with
   `--dart-define` at build time to provide a default for the default backend.
   The older `VIDSAVE_API_KEY` build define is also supported. A saved key
   takes precedence. The build-time key is not sent to a different backend URL.
   The Remote Config `backup_api_url` must match the configured backend origin;
   its requests and same-origin downloads use the configured `X-Api-Key`.
   The default backend origin is `https://vidsave-800ba.web.app`. Previously
   saved backend addresses are preserved; update them in settings if needed.
   Update the published Firebase Remote Config `backup_api_url` separately.

3. Use an address reachable from the device:
   - Android emulator: `http://10.0.2.2:8787`
   - Physical phone: `http://<computer-LAN-IP>:8787` while both are on the same
     network
   - Production: use an HTTPS hostname/reverse proxy to protect traffic.

Set `VIDSAVE_MAX_DOWNLOAD_BYTES` on the backend to change the default maximum
stream size (4 GiB). A key stored on a user's device is not secret from that
device's owner; use per-user or short-lived credentials for distributed apps.
Rotate any key that has been shared publicly.

The backend limits API and download requests, including failed authentication,
to 10 per IP per minute; CORS preflights and the public `/` health check are
exempt. Clients behind the same NAT share the limit. The Render configuration
uses one worker and in-memory counters, which reset on restart and are not
shared across workers or instances. For multiple workers or instances, set
`VIDSAVE_RATE_LIMIT_STORAGE_URI` to a shared Flask-Limiter-compatible storage
backend and install its corresponding driver. On Render, three forwarded proxy
hops are trusted for the standard public route; verify the actual proxy chain
and client IPs before deployment, especially with custom domains, private
network access or additional proxies. Only trusted proxies must reach the app
when forwarded headers are enabled.

Android release builds use the upload keystore configured by
`%USERPROFILE%\.vidsave\key.properties` (or `VIDSAVE_SIGNING_PROPERTIES`).
Keep the keystore and its passwords backed up securely outside the repository;
they are needed for future updates. Build an Android App Bundle with
`flutter build appbundle --release --obfuscate --split-debug-info=<private-symbol-directory>`
and retain the symbols privately for crash analysis. Release builds enable
R8/resource shrinking. Neither obfuscation nor a
shared app key prevents reverse engineering, and application rate limiting is
not DDoS protection; use edge-level protection and monitoring as well.

R8 uses Flutter's and the Android dependencies' consumer rules; avoid broad
package-wide keep rules unless a dependency requires them. Notification models
have an explicit keep rule, and dynamically referenced notification icons are
retained in `android/app/src/main/res/raw/keep.xml`. Archive
`build/app/outputs/mapping/release/mapping.txt` for each published bundle and
upload it to Play Console if it is not included automatically. Check the
optimization result in Play Console for the uploaded bundle; its percentage
cannot be inferred from the presence of a mapping file.

The Android UI uses edge-to-edge layout and sets system-bar icon brightness
instead of bar colors. Android may apply a contrast scrim to navigation bars.

### AdMob

Android release builds use the configured production ad units. Configure the
AdMob privacy messages and verify consent and placements on a registered test
device before publishing. Debug and profile builds do not request ads unless
`--dart-define=VIDSAVE_UMP_TEST_DEVICE_ID=<test-device-id>` is supplied; never
click production ads while testing.
The anchored adaptive banner uses Google's test banner unit in non-release
builds, and sits above the navigation bar with spacing around it. Verify the
actual placement and accidental-click risk on devices before publishing.

On each app launch, UMP updates consent information before ad initialization.
It shows an available form only when required and checks `canRequestAds()`
before requesting ads. Configure the relevant messages in AdMob Privacy &
messaging, including any applicable US state messages; do not assume that a
country is exempt. The update itself may require a network request.

Full-screen ad loads are deduplicated per format, with at least 15 seconds
between requests. Failed loads retry after 30, 60, then at most 120 seconds.

In the quality selector, only the lowest listed video and MP3 quality is
ad-free. Higher qualities use a preloaded rewarded ad; completing it starts the
download, while an unavailable ad is bypassed. The separate optional reward
grants quality-priority credits for three downloads. iOS and native ads remain
disabled because their production ad unit IDs have not been supplied. Before
building for iOS, configure `ADMOB_IOS_APP_ID` as an Xcode build setting with
the iOS AdMob app ID; the Android ID must not be used there.

The app targets API 36 and enables edge-to-edge on older Android versions too.
Before release, check screens, dialogs, keyboard, video playback and system-bar
contrast on Android 15/16 and an older Android version, with gesture and
three-button navigation. Flutter handles system insets using its layout widgets.

### Google sign-in in Play releases

The Android OAuth client must use the `dev.admindestekk.vidsave` package and
the **app signing certificate** SHA-1 shown in Play Console under app integrity,
not just the upload certificate. Register that SHA-1 in the Firebase project
and download an updated `android/app/google-services.json`. The Google Services
Gradle plugin supplies the Web OAuth client ID to the Android sign-in plugin.
Enable Google as a Firebase Authentication sign-in provider. Register the debug
or upload certificate separately if testing builds signed with those keys.
Google sign-in failures display their plugin details and any available native
error code.
## Anti-bot resilience (backend)

Platforms change their bot defences continuously, so no configuration can
guarantee that every link resolves. The backend instead fails over quickly:

| Variable | Purpose |
| --- | --- |
| `VIDSAVE_PROXY_URL` | Single egress proxy (`http://user:pass@host:port`). |
| `VIDSAVE_PROXY_LIST` | Comma/space separated proxy pool, rotated on 403/429. |
| `VIDSAVE_MAX_ATTEMPTS` | Total extraction attempts (default `6`). |
| `VIDSAVE_BACKOFF_BASE` | First retry delay in seconds (default `0.8`). |
| `VIDSAVE_BACKOFF_MAX` | Delay ceiling in seconds (default `8`). |
| `VIDSAVE_YT_CLIENT_LADDER` | YouTube player clients tried in order (default `android,tv,mweb,web,android_vr,ios`). |
| `VIDSAVE_COOKIES_BROWSER` | Browser to read session cookies from (server runtimes usually cannot). |
| `VIDSAVE_IMPERSONATE` | TLS impersonation target; applied only when `curl-cffi` is installed. |

Behaviour:

1. A bot/format failure advances to the next YouTube player client.
2. A `403`/`429`/rate-limit failure rotates to the next proxy in the pool and
   backs off exponentially with ±30% jitter.
3. Backend-managed downloads can relay CDN streams using the server's egress,
   including downloads started from links copied in an external browser.
4. `GET /api/anti-bot/status` (with the API key) reports the active strategy and
   proxy count without exposing proxy URLs or credentials.

Private content requires an authorized session; the proxy layer does not bypass
authentication. Respect each platform's terms of service.

## AdMob international consent testing

Android ads are enabled with production ad-unit IDs. UMP updates consent before
initializing Mobile Ads, displays a form when required, and checks
`canRequestAds()` before initializing or requesting ads. If the update or form
fails, UMP's previously stored consent status determines whether ads can be
requested; otherwise ads remain disabled. A privacy-options entry point is shown
in settings when Google's UMP configuration requires one.

To simulate a regulated region on a test device, obtain its hashed ID from the
Google Mobile Ads/UMP debug logs and run a debug build:

```powershell
flutter run --dart-define=VIDSAVE_UMP_TEST_DEVICE_ID=<hashed-device-id> --dart-define=VIDSAVE_UMP_DEBUG_GEOGRAPHY=eea
```

`VIDSAVE_UMP_DEBUG_GEOGRAPHY` accepts `eea`, `regulated-us`, or `other`. UMP
geography simulation applies only to the listed test device and debug builds.
For production, publish the GDPR and applicable US state consent messages in
AdMob Privacy & messaging. The app does not force a geography in production;
UMP determines which message is applicable.
Ad delivery and fill rates in each country depend on the AdMob account, app
configuration, and available inventory; they cannot be guaranteed by client
code alone.

## Android external-app download shortcut

The optional shortcut in **Daha Fazlası → Diğer uygulamalarda İNDİR** uses
Android's special "Display over other apps" and "Usage access" settings. Once
enabled, it appears over other apps (but not VidSave, YouTube, or core Android
system screens). The foreground service checks only which package is currently
in the foreground; it does not read page contents or extract media from another app.
Tapping **İNDİR** opens VidSave's download dialog. A copied link is filled in
when available; otherwise, paste the post or media link into the dialog. After
you choose video or audio download, VidSave moves behind the source app and the
floating overlay shows download progress and completion. The download still runs
through VidSave; Android does not allow VidSave to add download controls inside
another app. A persistent notification is shown while this feature is enabled.
This overlay is Android-only; iOS does not allow apps to draw over other apps.
Review the current Google Play policies and declare the special-use foreground
service and usage-access purpose accurately before publishing.

### Share a link for a background download

The Android **VidSave İndir** share target uses a transparent, no-history
receiver and a `dataSync` foreground service. The receiver extracts the shared
HTTP(S) link, starts a headless Flutter engine, and immediately finishes without
opening the VidSave home screen. The headless Dart entrypoint runs the same
`UnifiedDownloadEngine` as the app and reports progress through the foreground
notification. Successful downloads are added to VidSave history and exported
to Android media storage when supported.

No ad is shown during the background download. A successful download counts as
an operation but does not queue an interstitial for reopening. Android may
hide foreground-service notifications from the notification drawer when
notification access is denied.

Interstitials are considered only after every third successful operation, at
least 60 seconds after launch and 180 seconds after the last interstitial.
A batch with at least one successful item counts once; failures do not count.
If an opportunity is ineligible or an ad is unavailable, it is skipped rather
than shown later. The operation count and interstitial cooldown survive app
restarts. Background completions are counted but cannot show ads. App Open
impressions are at least four hours apart, including across restarts. Active
All users follow the same ad-frequency and AdShield rules.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.
