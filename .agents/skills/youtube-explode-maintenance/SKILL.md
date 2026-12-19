---
name: youtube-explode-maintenance
description: >-
  Runs the youtube_explode_dart maintenance, EJS solver update, client version
  drift, live stream/SABR/BotGuard probing, and InnerTube protocol discovery
  workflow. Use when performing a periodic health check, checking yt-dlp/ejs or
  client version drift, diagnosing HTTP 403, SABR StreamProtectionStatus = 3,
  BotGuard attestation, or page parser regressions, verifying
  packages/youtube_explode_webview, or porting new InnerTube clients/changes
  into youtube_explode_dart.
---

# YouTubeExplode Maintenance (`youtube_explode_dart`)

Execute repeatable health checks, drift detection, regression fixes, and protocol discovery against `youtube_explode_dart`.

- Full runbook & fragility map: [doc/MAINTENANCE.md](../../../doc/MAINTENANCE.md)
- Repo invariants & architecture rules: [AGENTS.md](../../../AGENTS.md)

## Prerequisites

- Always run commands from the `youtube_explode_dart` repository root (especially in multi-workspace sessions).
- Respect **pure-Dart boundaries**: keep `dart:io` strictly inside `lib/solvers.dart` and Flutter strictly inside `packages/youtube_explode_webview/`. Never import `dart:io` into `lib/youtube_explode_dart.dart`, `lib/js_challenge.dart`, `sabr/`, or `botguard/`.

## Choose a Workflow Mode

### Mode A — Routine Health Check & Drift Audit

1. Run offline baseline checks:
   ```bash
   dart analyze
   dart test test/stream_client_unit_test.dart test/botguard/ test/sabr/ \
     test/video_id_test.dart test/playlist_id_test.dart test/channel_id_test.dart \
     test/username_test.dart test/tool_health_helpers_test.dart
   (cd packages/youtube_explode_webview && flutter analyze && flutter test)
   ```
2. Check EJS solver bundle version (read-only):
   ```bash
   dart run tool/check_health.dart ejs
   ```
3. Check InnerTube client version drift:
   ```bash
   dart run tool/check_health.dart drift
   ```
4. Probe the default cookieless client matrix and BotGuard attestation:
   ```bash
   dart run tool/check_health.dart clients --only visionos,visionosSabr,androidVr --probe-stream
   dart run tool/check_health.dart botguard
   ```
5. Run local-only live maintainer smoke tests:
   ```bash
   YT_LIVE_TESTS=1 dart test -t live
   ```
   (Add `YT_LIVE_CHROMIUM=1` when verifying the shared `ChromiumCdpJsRunner` + `BotGuardPoTokenProvider` + `RunnerEJSSolver` path.)
6. Present a concise **Maintenance Report**:
   - **Offline & WebView status**: `dart analyze`, offline unit tests, and `packages/youtube_explode_webview`.
   - **EJS status**: local pinned version vs latest `yt-dlp/ejs`.
   - **Client version drift**: live vs pinned `WEB` / `WEB_REMIX` and `defaultBrowserUserAgent`.
   - **Live client matrix & BotGuard**: stream counts, probe status (`OK` / `FAIL`), attestation fields extracted.
   - **Live smoke tests**: pass/fail/skip summary.
   - **Recommended follow-ups**: ask before editing `lib/` or updating `ejs_modules.g.dart` unless the user already asked to fix issues found.

### Mode B — Fix a Broken Client, Solver, BotGuard, SABR, or Page Parser

1. Look up the symptom in the **Churn & Fragility Map** in [doc/MAINTENANCE.md](../../../doc/MAINTENANCE.md).
2. For outdated EJS solver bundles:
   ```bash
   dart run bin/ejs_updater.dart
   ```
3. For `/player` format or client failures, capture a sanitized payload:
   ```bash
   dart run tool/check_health.dart dump-player <videoId> --client <name> --sanitize
   ```
4. Implement the fix following dependency direction:
   `lib/src/reverse_engineering/` → domain client → barrel export (only if callers need it).
   - Deprecate retired `YoutubeApiClient` entries with `@Deprecated` rather than deleting them in patch releases.
   - If any `@freezed` model changes, run `dart run build_runner build --delete-conflicting-outputs` and commit generated files.
5. Add offline unit tests in `test/stream_client_unit_test.dart`, `test/botguard/`, or `test/sabr/` (never make CI rely on live YouTube).

### Mode C — Discover & Port a New InnerTube Client or Protocol Change

1. Inspect raw player payloads and probe candidate clients with:
   ```bash
   dart run tool/check_health.dart dump-player <videoId> --client <name> --sanitize
   dart run tool/check_health.dart clients --only <a,b> --probe-stream
   ```
2. Cross-check upstream reverse-engineering trackers:
   `yt-dlp/yt-dlp` (`_base.py` `INNERTUBE_CLIENTS`, `_video.py`), `yt-dlp/ejs`, `LuanRT/BgUtils`, `LuanRT/googlevideo`, `Tyrrrz/YoutubeExplode`, and `InnerTubeX`.
3. Update `YoutubeApiClient`, `YoutubeClientPoPolicy`, and `namedApiClients` in `tool/health_helpers.dart`.
4. Keep `xml: ^7.0.0` in `pubspec.yaml` to stay compatible with `flutter_svg` / `vector_graphics_compiler` (`xml <=7.0.1`).
5. Add offline unit tests and update `CHANGELOG.md` and `AGENTS.md` as needed.

## Safety & Secret Hygiene

- Never log, print, or commit cookies, `Authorization` headers, PO tokens, signed `googlevideo.com` URLs, `visitorData`, `tool/output/`, or `tool/.cookies`.
- Always pass `--sanitize` to `tool/check_health.dart dump-player` before trimming a payload into an offline fixture, and review `git diff` before committing.

## Verification Gate

Before finishing any code or tooling change:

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
