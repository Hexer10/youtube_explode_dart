# AGENTS.md

Guidelines for changes to `youtube_explode_dart`. This is a Dart port of YoutubeExplode: it reads YouTube metadata, streams, captions, playlists, channels, and search by parsing pages and Innertube responses. It does not use the official YouTube Data API.

Keep the public API stable. YouTube's HTML and JSON change often; isolate that fragility inside reverse engineering.

## Layout

```
lib/youtube_explode_dart.dart   public library
lib/solvers.dart                 optional JS solvers / CDP runner (`dart:io`, not in main library)
lib/js_challenge.dart            challenge, PO token & BaseWebJsRunner interfaces
lib/src/youtube_explode_base.dart
lib/src/videos|playlists|channels|search|common|exceptions   public domain
lib/src/reverse_engineering      internal parsing, cipher, HTTP, challenges, botguard, sabr
lib/src/extensions               parsing helpers
packages/youtube_explode_webview Flutter WebView companion package (`WebViewJsRunner`, `WebViewBotGuardBundle`)
test/                            dart test
```

`YoutubeExplode` owns one `YoutubeHttpClient` and the domain clients (`videos`, `playlists`, `channels`, `search`). Callers must be able to `close()` it; `close()` closes the HTTP client and disposes the JS solver and PO token provider (shared `BaseWebJsRunner`s are disposed by the caller unless `ownsRunner: true`).

## Dependency direction

Public code may call reverse engineering. Reverse engineering must not grow new public behavior.

1. **Domain client** (`VideoClient`, `StreamClient`, `PlaylistClient`, `ChannelClient`, `SearchClient`): validate ids, call a page or Innertube client, map the result to a public model. No HTML or JSON parsing here.
2. **Page / response parser** (`WatchPage`, `PlaylistPage`, `YoutubePage`, player response): extract fields from HTML, `ytInitialData`, or player JSON. Multiple fallbacks are expected (initial data, then regex, then DOM).
3. **`YoutubeHttpClient`**: headers, status checks, body download. All YouTube HTTP goes through it.
4. **`retry()`** in `lib/src/retry.dart`: wrap network calls that should survive a transient failure. Do not invent a second retry loop.

A new feature follows that order: parser first, then client method, then export only if callers need it.

## Public API

- Export a type only from the matching barrel (`channels.dart`, `videos.dart`, `streams.dart`, …) and from `lib/youtube_explode_dart.dart`. Page parsers, cipher, and player JSON stay unexported.
- JS runtimes stay out of the main library. A solver or PO token provider implements `BaseJSChallengeSolver`, `BasePoTokenProvider`, or `BaseWebJsRunner` (interfaces in `lib/js_challenge.dart`), while `dart:io` implementations (`DenoEJSSolver`, `ChromiumCdpJsRunner`) are exported from `lib/solvers.dart` and Flutter WebView adapters live in `packages/youtube_explode_webview/`.
- Public methods that take an id accept the same inputs as today: a raw id, a URL, or the value object. Normalize with `VideoId.fromString`, `PlaylistId.fromString`, or `ChannelId.fromString` at the boundary.
- Ids and URLs are validated in the value object. Invalid input throws `ArgumentError`. `toString()` returns the raw id.
- Public models that leave the library are `@freezed` and immutable. Generated `*.freezed.dart` and `*.g.dart` are committed. Regenerate with `dart run build_runner build --delete-conflicting-outputs`. Do not edit generated files.
- Mark types that must not be used by callers with `@internal`.
- Document every new public member with a `///` comment that states what it returns and when it fails.
- A behavior change that callers can observe is a changelog entry under a new version heading in `CHANGELOG.md`.
- Removing or renaming a public member needs a major version. Until then, keep the old member and mark it `@Deprecated` with the replacement, as with `CommentsClient` and `YoutubeApiClient.androidSdkless`.

## Streams and Innertube clients

`YoutubeApiClient` is the catalog of client payloads (`context`, `apiUrl`, `headers`). Add a client there as a `static const` or `static final`. Document which streams it returns and whether the CDN accepts the URLs.

`StreamClient.getManifest` chooses clients when `ytClients` is null. Defaults today: `visionos` and `androidVr`, plus `safari` when a JS solver is present. Android adaptive URLs are often rejected with HTTP 403; do not switch the default to `android` or `androidSdkless`.

When a client stops working, deprecate it and name the replacement. Do not delete the payload in a patch release.

Signature deciphering and JS challenges go through `BaseJSChallengeSolver`. If a client needs a decipher and no solver was passed, fetch the watch page and use the built-in cipher path already in `StreamClient`.

## PO Tokens, EJS, and SABR maintenance

For the full maintenance runbook, drift checks, live client-matrix probing, and upstream tracking procedure, see `doc/MAINTENANCE.md`. Use `dart run tool/check_health.dart <ejs|drift|clients|botguard|dump-player>` to inspect live health and `dart run bin/ejs_updater.dart` to refresh `ejs_modules.g.dart`.

- **Pure-Dart boundary**: Keep `dart:io` strictly inside `lib/solvers.dart` (`deno_ejs_solver.dart`, `chromium_cdp_js_runner.dart`) and Flutter strictly inside `packages/youtube_explode_webview/`. Never import `dart:io` into `lib/youtube_explode_dart.dart`, `lib/js_challenge.dart`, `sabr/`, or `botguard/`.
- **Shared `BaseWebJsRunner` invariants** (`web_js_runner.dart`, `runner_ejs_solver.dart`, `botguard_po_token_provider.dart`, `chromium_cdp_js_runner.dart`, `webview_js_runner.dart`):
  - Keep both callers serialized on the same anchored `https://www.youtube.com/robots.txt` page; `RunnerEJSSolver` must use idempotent `ensureContext` (never `resetContext` when initialized) so BotGuard's minter (`globalThis.__ytBgSignalOutput` / `__ytBgMintToken`) is not wiped mid-bootstrap.
  - Evaluate EJS bundles in global scope (`(0, eval)(...)`) and keep `_sanitizeForBrowser` rewriting `globalThis.location =` / `window.location =` so Chromium/WebView does not navigate away and destroy JS state.
  - Ensure `ChromiumCdpJsRunner` drains both `stdout` and `stderr` continuously to prevent pipe deadlocks and cleans up the process and temp dir on `dispose()`.
- **SABR/UMP invariants** (`lib/src/reverse_engineering/sabr/`, `stream_client.dart`):
  - Keep `BytesBuilder(copy: true)` in `SabrUmpProcessor` (`UmpReader._buffer` is reused across chunks).
  - For `SabrVideoStreamInfo`, populate `SabrBootstrap.audioFormat` with a distinct discard audio format (never the video's own `formatId`).
  - Keep `SabrStream.chunks()` supporting `onPause`/`onResume` backpressure and non-blocking `onCancel`.
- **What breaks most often (churn order)** — track upstream `yt-dlp`, `yt-dlp-ejs`, `bgutils-js`, and `googlevideo`:
  1. **High churn**: `ejs_modules.g.dart` (`n`/`sig` obfuscation changes from `yt-dlp-ejs`); `YoutubeApiClient` versions/payloads (`youtube_api_client.dart`) and `YoutubeClientPoPolicy` rules (`po_token_policy.dart`) as YouTube tightens or retires clients.
  2. **Medium churn**: BotGuard watch-page scraping (`web_page_attestation.dart`: `ytAtN`, `ytAtR`, `ytcfg.set` field count limit, `EVENT_ID`, `eacrToken`, `_googleThPathExp`), `/api/jnn/v1/GenerateIT` keys/constants, `kBotGuardRuntimeScript` (`bgVm.a` glue), or PO token identity binding (e.g. if logged-in clients later require `requiresPlayerPoToken: true` bound to `dataSyncId` instead of `visitorData`). The BotGuard interpreter VM itself is fetched live at runtime.
  3. **Low churn**: UMP framing (`ump_reader.dart`) and protobuf field numbers (`sabr_proto_codec.dart`), which safely skip unknown parts/fields unless YouTube adds a required control message.

| Symptom | Where to check |
|---|---|
| `403` / throttling on `WEB_REMIX` or `n`/`sig` solver errors | Update `ejs_modules.g.dart` (`yt-dlp-ejs`) and check `RunnerEJSSolver` sanitization |
| `Watch page has no paired BotGuard challenge` or empty VM snapshot | Check `web_page_attestation.dart` / `botguard_po_token_provider.dart` (`yt-dlp`, `bgutils-js`) |
| Persistent `StreamProtectionStatus = 3` with valid PO token | Check `po_token_policy.dart`, `dataSyncId` vs `visitorData` binding, or `StreamerContext` fields |
| Logged-out playback failures (`visionos` / `visionosSabr` / `androidVr`) | Update client versions/headers in `youtube_api_client.dart` and `po_token_policy.dart` |

## Errors

Throw a subclass of `YoutubeExplodeException`. The message says whether the failure is on YouTube's side or a library bug, and includes the request when it came from HTTP.

| Situation | Type | `retry()` cost |
|---|---|---|
| HTTP 5xx | `TransientFailureException` | 1 |
| HTTP 429 or `/sorry/` | `RequestLimitExceededException` | 2 |
| HTTP 4xx | `FatalFailureException` | 3 |
| SABR network error (`SabrFailureKind.network`) | `SabrProtocolException` | 1 |
| SABR protocol / attestation / reload | `SabrProtocolException` | 5 (no further retries) |
| Video unplayable | `VideoUnplayableException` | 5 (no further retries) |
| Client already closed | `HttpClientClosedException` | never retry |

`retry()` starts at 5 and subtracts that cost. A new exception that should fail fast needs a cost in `getExceptionCost`.

## Parsing

- Prefer structured data (`ytInitialData`, player response) and keep a DOM or regex fallback for fields YouTube moves.
- Shared string and JSON helpers belong on the extensions in `lib/src/extensions/helpers_extension.dart` (`nullIfWhitespace`, `extractJson`, duration parsing). Do not copy those snippets into a page class.
- A missing optional field becomes null or an empty list. A missing field required to build the public model throws a domain exception that asks the caller to report the issue.
- Log with `Logger('YoutubeExplode.<Area>')`. Do not `print`.

## Style

`analysis_options.yaml` includes `package:lints/recommended.yaml` and sets `prefer_relative_imports: true`. Use relative imports inside `lib/src`.

- `strict-casts` is off and `avoid_dynamic_calls` is off because page JSON is dynamic. New public signatures stay typed. `dynamic` is only for the id-or-URL entry points.
- Stream capabilities are mixins (`StreamInfo`, `VideoStreamInfo`, `AudioStreamInfo`, `SabrStreamInfo`). Concrete formats are types under `streams/types` (muxed, audio-only, video-only, HLS, and `streams/types/sabr/` for SABR). Extend the mixin when every format shares the field; add a type when the format differs.
- Paged results extend `BasePagedList` and implement `nextPage()`.
- Run `dart analyze` on the files you change. Analyzer excludes `*.g.dart` and `*.freezed.dart`.

## Tests

`dart test` is the suite CI runs.

- Id parsing, URL parsing, SABR/UMP codec/stream logic (`test/sabr/`), BotGuard/EJS (`test/botguard/`), and offline client policies (`test/stream_client_unit_test.dart`) use mocks/fixtures and do not touch the network.
- Changes in `packages/youtube_explode_webview/` must also pass `flutter analyze` and `flutter test` inside that package directory.
- Tests that request YouTube pass `skip: skipGH` (`test/skip_gh.dart`). GitHub Actions is blocked by YouTube.
- Local-only maintainer live smoke tests live in `test/live_client_smoke_test.dart` (`@Tags(['live'])`), skipped by default unless `YT_LIVE_TESTS=1` (add `YT_LIVE_CHROMIUM=1` to include the Chromium CDP BotGuard/EJS check).
- A parser fix adds a case to the existing group, or a fixture, for the page shape that broke.

## Change size

Fix the extraction that failed. Do not reformat an unrelated client, rename public fields, or swap default Innertube clients in the same change.

Before finishing:

1. The new parse path lives under `reverse_engineering`, and the public client only maps its result.
2. Public exports and deprecations match the version bump.
3. `dart analyze` is clean on the edited Dart files.
4. Unit tests cover the new id or parser branch; live tests still skip on GitHub Actions.
