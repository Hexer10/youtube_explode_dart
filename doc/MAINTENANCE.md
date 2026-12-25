# Maintenance, Client Health & Protocol Discovery

`youtube_explode_dart` relies on undocumented YouTube pages, InnerTube `/player` clients, EJS `n`/`sig` challenge solvers, BotGuard PO token attestation, and SABR/UMP streaming. Because YouTube rotates client versions, obfuscation scripts, and anti-bot checks frequently, this runbook defines the repeatable workflow to **check health**, **detect drift**, **diagnose breakages**, and **port fixes or new clients** safely.

---

## 1. Quick Commands

Run all commands from the repository root:

```bash
# Static analysis
dart analyze

# Fast offline unit tests (no network)
dart test test/stream_client_unit_test.dart test/botguard/ test/sabr/ \
  test/video_id_test.dart test/playlist_id_test.dart test/channel_id_test.dart \
  test/username_test.dart test/tool_health_helpers_test.dart

# Companion Flutter WebView package
(cd packages/youtube_explode_webview && flutter analyze && flutter test)

# Check whether pinned EJS solver modules are behind yt-dlp/ejs (read-only)
dart run tool/check_health.dart ejs
# Update ejs_modules.g.dart when a newer yt-dlp/ejs release exists
dart run bin/ejs_updater.dart

# Compare pinned WEB / WEB_REMIX versions against live ytcfg
dart run tool/check_health.dart drift

# Probe stream clients live (add --probe-stream to read first chunk; --chromium for JS/BotGuard)
dart run tool/check_health.dart clients --probe-stream
dart run tool/check_health.dart clients --only visionos,visionosSabr,androidVr --probe-stream
dart run tool/check_health.dart clients --only webRemix,web --probe-stream --chromium

# Check BotGuard watch-page attestation (presence/lengths only; never prints tokens)
dart run tool/check_health.dart botguard
dart run tool/check_health.dart botguard --chromium

# Capture raw or sanitized /player response for inspection/fixtures
dart run tool/check_health.dart dump-player dQw4w9WgXcQ --client visionos --sanitize

# Local-only live maintainer smoke tests (skipped in default `dart test`)
YT_LIVE_TESTS=1 dart test -t live
YT_LIVE_TESTS=1 YT_LIVE_CHROMIUM=1 dart test -t live

# Regenerate @freezed / json_serializable code after public model changes
dart run build_runner build --delete-conflicting-outputs

# Validate package layout before publishing
dart pub publish --dry-run
```

---

## 2. Periodic Health Check & Drift Detection

Run this checklist before cutting a release, before bumping `youtube_explode_dart` in a host app (e.g. Sonora), or when playback/download fails:

1. **Check EJS solver version**
   ```bash
   dart run tool/check_health.dart ejs
   ```
   If behind, run `dart run bin/ejs_updater.dart`, review the diff in `lib/src/reverse_engineering/challenges/ejs/ejs_modules.g.dart`, and re-test.
2. **Check InnerTube client version drift**
   ```bash
   dart run tool/check_health.dart drift
   ```
   Compare live `WEB` and `WEB_REMIX` versions against `lib/src/videos/youtube_api_client.dart` and verify `defaultBrowserUserAgent` is reasonably current.
3. **Probe the client matrix**
   ```bash
   dart run tool/check_health.dart clients --only visionos,visionosSabr,androidVr --probe-stream
   ```
   Confirm `httpAudio` / `httpVideo` (or `sabr`) are returned and `probe` is `OK` (not `FAIL` / HTTP 403).
4. **Check BotGuard attestation**
   ```bash
   dart run tool/check_health.dart botguard
   ```
   Confirm `challenge`, `eventId`, `eacrToken`, `visitorData`, `clientVersion`, and `sts` are extracted.
5. **Run local live maintainer smoke tests**
   ```bash
   YT_LIVE_TESTS=1 dart test -t live
   ```
   Add `YT_LIVE_CHROMIUM=1` when Chromium/Chrome is installed to verify the shared `ChromiumCdpJsRunner` + `BotGuardPoTokenProvider` + `RunnerEJSSolver` path.
6. **Verify companion package**
   ```bash
   (cd packages/youtube_explode_webview && flutter analyze && flutter test)
   ```

---

## 3. Churn & Fragility Map

| Churn | Symptom | Likely Cause | Files to Check | Upstream Reference |
|---|---|---|---|---|
| **High** | HTTP `403` / severe throttling on `WEB` / `WEB_REMIX`, or `n`/`sig` solver errors | `yt-dlp-ejs` obfuscation update or `RunnerEJSSolver` sanitization regression | `lib/src/reverse_engineering/challenges/ejs/ejs_modules.g.dart`, `runner_ejs_solver.dart` | `yt-dlp/ejs`, `yt-dlp/yt-dlp` |
| **High** | Logged-out playback failures on `visionos`, `visionosSabr`, or `androidVr` | Client version, UA, headers, or PO token policy tightened/retired | `lib/src/videos/youtube_api_client.dart`, `lib/src/reverse_engineering/challenges/po_token_policy.dart` | `yt-dlp/yt-dlp` (`_base.py` `INNERTUBE_CLIENTS`) |
| **Medium** | `Watch page has no paired BotGuard challenge` or empty VM snapshot | Watch-page `ytAtN` / `ytAtR` / `ytcfg.set` / `EVENT_ID` / `eacrToken` / `_googleThPathExp` changed | `lib/src/reverse_engineering/challenges/botguard/web_page_attestation.dart`, `botguard_po_token_provider.dart` | `LuanRT/BgUtils`, `yt-dlp/yt-dlp` |
| **Medium** | Persistent `StreamProtectionStatus = 3` even with a PO token | PO token identity binding (`dataSyncId` vs `visitorData`), `StreamerContext`, or policy mismatch | `po_token_policy.dart`, `botguard_po_token_provider.dart`, `lib/src/reverse_engineering/sabr/` | `LuanRT/googlevideo`, `LuanRT/BgUtils` |
| **Medium** | Missing metadata, playlists, channels, search results, or captions | HTML / `ytInitialData` shape changed | `lib/src/reverse_engineering/pages/`, `clients/closed_caption_client.dart` | `Tyrrrz/YoutubeExplode` |
| **Low** | SABR decode errors or truncated chunks | UMP framing or new required protobuf field | `lib/src/reverse_engineering/sabr/ump_reader.dart`, `sabr_proto_codec.dart`, `sabr_ump_processor.dart` | `LuanRT/googlevideo` |
| **Dependency** | `pub` conflict with `flutter_svg` / `vector_graphics_compiler` | `xml` bumped past `<=7.0.1` | `pubspec.yaml` (keep `xml: ^7.0.0`) | Host app dependency graph |

---

## 4. Discovering New Clients, Player Fields, and Protocol Changes

1. **Inspect raw `/player` payloads**
   ```bash
   dart run tool/check_health.dart dump-player dQw4w9WgXcQ --client visionos --sanitize
   dart run tool/check_health.dart dump-player dQw4w9WgXcQ --client webRemix --sanitize
   ```
   Review the printed summary (`playabilityStatus`, format counts, `directUrl` vs `cipher`, `sabr`/`hls`/`dash`) and inspect `tool/output/player_*_sanitized.json`.
2. **Capture live requests in Browser DevTools**
   On `https://www.youtube.com` or `https://music.youtube.com` → **Network** (with **Preserve log**):
   - Filter `/youtubei/v1/player` for new client payloads, headers, or `streamingData` fields.
   - Filter `/api/jnn/v1/GenerateIT` for BotGuard attestation payload changes.
   - Filter `videoplayback` for SABR UMP POST parameters or error status codes.
3. **Track upstream reverse-engineering repositories**
   - `yt-dlp/yt-dlp` (`yt_dlp/extractor/youtube/_base.py`, `_video.py`)
   - `yt-dlp/ejs`
   - `LuanRT/BgUtils`
   - `LuanRT/googlevideo`
   - `Tyrrrz/YoutubeExplode`
   - `InnerTubeX`

---

## 5. Checklist to Port a Fix or New Client/Feature

1. Respect **pure-Dart boundaries**: keep `dart:io` strictly inside `lib/solvers.dart` and Flutter strictly inside `packages/youtube_explode_webview/`. Never import `dart:io` into `lib/youtube_explode_dart.dart`, `lib/js_challenge.dart`, `sabr/`, or `botguard/`.
2. Follow dependency direction: `lib/src/reverse_engineering/` (parser/protocol) → domain client (`StreamClient`, `VideoClient`, etc.) → barrel export (`streams.dart`, `youtube_explode_dart.dart`) only when callers need it.
3. Keep public API stable: deprecate retired `YoutubeApiClient` entries with `@Deprecated` instead of deleting them in patch releases.
4. For `@freezed` model changes, run `dart run build_runner build --delete-conflicting-outputs` and commit generated `*.freezed.dart` / `*.g.dart` files.
5. Add offline unit tests in `test/stream_client_unit_test.dart`, `test/botguard/`, or `test/sabr/` (never make CI rely on live YouTube).
6. Update `CHANGELOG.md` for observable behavior changes (and `AGENTS.md` if an invariant changes).
7. Run the full verification gate:
   ```bash
   dart format lib/ test/ tool/
   dart analyze
   dart test test/stream_client_unit_test.dart test/botguard/ test/sabr/ \
     test/video_id_test.dart test/playlist_id_test.dart test/channel_id_test.dart \
     test/username_test.dart test/tool_health_helpers_test.dart
   (cd packages/youtube_explode_webview && flutter analyze && flutter test)
   YT_LIVE_TESTS=1 dart test -t live
   dart pub publish --dry-run
   ```

---

## 6. Security & Secret Hygiene

- **Never log or commit**: cookies, `Authorization` headers, PO tokens, signed `googlevideo.com` URLs, `visitorData`, `tool/output/`, or `tool/.cookies`.
- Always pass `--sanitize` to `tool/check_health.dart dump-player` before trimming a payload into an offline fixture, and review `git diff` before committing.
- `tool/check_health.dart botguard` and `drift` intentionally print only presence/lengths and versions, never raw token values.
