# Server-Side CastV2 Sender for Audiobooks and Read-Along Books

* Status: accepted
* Deciders: @core, @reader, @security, @homelab
* Date: 2026-11-23

## Context and problem statement

Shelfd serves audiobooks and synchronized EPUB 3 read-along books over homelab LANs, often over plain HTTP or behind reverse proxies with self-signed TLS certificates. Listeners want to cast playback to Chromecast TVs and Google Nest speakers from Safari, Firefox, Chrome, and mobile clients while keeping read-along text highlights and playback progress in sync.

Google's browser Web Sender SDK (`chrome.cast`) works only in Chromium browsers and refuses to initialize on plain `http://192.168.x.x` origins. Out-of-process Shelfd plugins (`internal/plugins`) run as scale-to-zero Node.js stdio workers that are absent from `shelfd:minimal`, reap after 120 seconds of idle time, strip `SHELFD_JWT_SECRET`, and cannot write audiobook progress.

## Decision drivers

* Support every Shelfd client (Safari, Firefox, Chrome, iOS, Android, and plain HTTP LAN deployments) with one backend protocol implementation.
* Require zero Google Cast Developer Console registration or public HTTPS hosting in Phase 1.
* Keep audiobook progress synced in SQLite/PostgreSQL even when all browser tabs close.
* Avoid exposing full user session JWTs in Chromecast `MEDIA_STATUS` LAN broadcasts.
* Keep `apps/server/go.mod` free of unnecessary third-party dependencies.

## Considered options

* Option 1: Browser Web Sender SDK (`chrome.cast`) in Flutter Web.
* Option 2: Out-of-process TypeScript plugin under `plugins/chromecast`.
* Option 3: Custom Web Receiver (CAF v3) hosted over public HTTPS.
* Option 4: Pure-Go CastV2 sender in `apps/server/internal/cast` targeting Google's Default Media Receiver (`CC1AD845`) with scoped media JWTs, SSE status broadcasts, WebVTT TV captions, and a Flutter `CastAudioPlayerEngine`.

## Decision outcome

Chosen option: **Option 4 (Pure-Go CastV2 sender in `apps/server/internal/cast` targeting `CC1AD845`)**, because it works across every browser and mobile client on plain HTTP LANs, persists progress headlessly in the Go daemon, requires zero Google registration, and drives all existing Flutter read-along views (`ReaderView`, `FixedLayoutReader`, `ReadalongPipNotifier`) without modifying reader highlight code.

### Positive consequences

* Works from Safari, Firefox, Chrome, and mobile apps over plain LAN HTTP.
* Server-side `cast.Manager` owns SQLite/PostgreSQL progress writes during Cast sessions, preventing multi-tab write races.
* Book-scoped `cast:media:<bookID>` JWTs restrict LAN Chromecast URLs to read-only media, cover, and WebVTT routes for one book.
* Zero external Go dependencies added for CastV2 Protobuf framing or `_googlecast._tcp.local` mDNS discovery.

### Negative consequences

* Docker bridge deployments cannot receive LAN mDNS multicast packets on the server without `network_mode: host` or explicit `SHELFD_CAST_STATIC_DEVICES` and `SHELFD_CAST_LAN_BASE_URL` configuration.
* On-TV visual read-along in Phase 1 uses WebVTT captions on `CC1AD845` rather than full EPUB page rendering on the TV (which can be added later via an optional Custom Web Receiver).

## Addendum (2026-12-29): Hybrid client-local discovery and CastV2 sender

When Shelfd runs inside a Docker bridge container behind a reverse proxy on a public DNS hostname, server-side mDNS cannot cross Docker NAT to discover LAN Chromecasts and server-side CastV2 cannot always reach the listener's TV directly.

To support this deployment out of the box without giving up browser or LAN server-side casting:

* **Native clients (`!kIsWeb`)** discover `_googlecast._tcp` receivers directly on the user's Wi-Fi LAN via Android `NsdManager` (serialized FIFO `resolveService` queue with `WifiManager.MulticastLock`) plus a pure-Dart DNS-SD UDP fallback across active IPv4 interfaces.
* **Direct CastV2 TLS sessions (`LocalCastTransport`)** connect from the native app to `<tv-ip>:<port>` using a 12-hour book-scoped `cast:media:<bookID>` JWT (`POST /api/v1/books/{id}/media-token`) and `apiService.baseUrl` media/cover/WebVTT URLs. `CastAudioPlayerEngine` swaps cleanly via `CastControlBackend`, preserving 100 ms read-along highlights and page turns while persisting playback progress to `/api/v1/audiobooks/{id}/progress`.
* **Web clients (`dart.library.js_interop`)** compile cleanly without `dart:io` and continue using server-side `/api/v1/cast/*` endpoints.
* Server-side mDNS discovery (`apps/server/internal/cast/discovery.go`) also gained multi-packet DNS-SD accumulation, `QU`/`QM` multi-interface queries, follow-up `SRV`/`TXT`/`A` lookups, and sender-IP fallback, while `MintBookMediaToken` raised its max `ttl_seconds` clamp from `7200` to `43200` (12 hours).

## Addendum (2026-12-29, Phase 2): Custom CAF v3 Web Receiver for TV read-along pages

To render synchronized read-along book pages directly on Chromecast TVs without server-side video encoding:

* **Hosted CAF v3 receiver (`/cast/receiver/`)**: `apps/server/internal/castreceiver` embeds static HTML/CSS/JS assets served with `no-cache` and permissive CORS headers at `/cast/receiver/`, `/cast/receiver/receiver.css`, and `/cast/receiver/receiver.js` (with `/cast/receiver` redirecting `302` to `/cast/receiver/` preserving query params). `index.html` uses relative `./receiver.css` and `./receiver.js` paths so the exact same static bundle can also be published to GitHub Pages (e.g., `https://thebenforce.github.io/shelfd/` via `.github/workflows/cast-receiver-pages.yml`).
* **Custom Receiver App ID configuration**: Added `cast.receiver_app_id` / `SHELFD_CAST_RECEIVER_APP_ID` plus authenticated `GET`/`PUT /api/v1/cast/config`, persisted atomically to `<data_dir>/cast_settings.json` via `cast.ConfigStore` (`^[A-Za-z0-9_-]{4,32}$`). Both the server-side CastV2 sender and native Flutter `IoLocalCastTransport` launch the custom app ID on video-capable Cast devices (`HasVideo == true`) and retain `CC1AD845` for audio-only speakers or when unconfigured.
* **Custom payload & cookie-free TV auth**: `LOAD` and `QUEUE_LOAD` attach `customData.shelfd` (`bookId`, `apiBase`, `token`, `layout`, `bookType`, `title`, `artist`, `trackGlobalBegin`, `trackGlobalEnd`, optional `audioSrc`). When `SHELFD_CAST_LAN_BASE_URL` is unset, `cast.Service.StartSession` prefers a non-loopback `https://` request origin (`X-Forwarded-Proto`/`Host`) so static HTTPS receivers avoid mixed-content blocks. `receiver.js` resolves `apiBase` from `customData.shelfd.apiBase`, `media.contentId` origin, or `?api_base=` fallback. `CastScopeAllowsRequest` allows read-only `GET`/`HEAD` access on `/api/v1/books/{id}`, `/readalong`, `/chapters/{ident}`, and `/chapters/{ident}/html` for the scoped `cast:media:<bookID>` JWT, while `epub.RewritePageHTMLWithToken` and `epub.RewriteCSSAssetURLs` propagate `?token=` to sub-resources and preserve `?query`/`#fragment`.
* **TV reader layouts**: Fixed-layout picture books display single covers/gatefolds and borderless two-page spreads matching `FixedLayoutReader._getSpreads(allowTwoPage: true)`, with SMIL highlights inside iframes. Reflowable read-alongs render large-type 10-foot TV prose with paragraph and word-level highlights (aligning word-level Whisper SMIL segments onto chapter paragraphs).


