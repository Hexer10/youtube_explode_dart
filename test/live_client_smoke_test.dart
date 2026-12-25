@Tags(['live'])
@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:youtube_explode_dart/js_challenge.dart';
import 'package:youtube_explode_dart/solvers.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() {
  final runLive = Platform.environment['YT_LIVE_TESTS'] == '1';
  final runChromium = Platform.environment['YT_LIVE_CHROMIUM'] == '1';
  const sampleVideoId = 'dQw4w9WgXcQ';

  group(
    'Default Cookieless Clients',
    () {
      late YoutubeExplode yt;

      setUpAll(() {
        yt = YoutubeExplode();
      });

      tearDownAll(() {
        yt.close();
      });

      test('visionos returns playable audio and video streams', () async {
        final manifest = await yt.videos.streams.getManifest(
          sampleVideoId,
          ytClients: [YoutubeApiClient.visionos],
        );
        expect(manifest.audioOnly, isNotEmpty);
        expect(manifest.videoOnly, isNotEmpty);

        final firstChunk = await yt.videos.streams
            .get(manifest.audioOnly.first)
            .first
            .timeout(const Duration(seconds: 20));
        expect(firstChunk, isNotEmpty);
      });

      test('androidVr returns playable audio and video streams', () async {
        final manifest = await yt.videos.streams.getManifest(
          sampleVideoId,
          ytClients: [YoutubeApiClient.androidVr],
        );
        expect(manifest.audioOnly, isNotEmpty);
        expect(manifest.videoOnly, isNotEmpty);

        final firstChunk = await yt.videos.streams
            .get(manifest.audioOnly.first)
            .first
            .timeout(const Duration(seconds: 20));
        expect(firstChunk, isNotEmpty);
      });
    },
    skip: runLive
        ? null
        : 'Set YT_LIVE_TESTS=1 to run live maintainer smoke tests',
  );

  group(
    'Cookieless SABR',
    () {
      late YoutubeExplode yt;

      setUpAll(() {
        yt = YoutubeExplode();
      });

      tearDownAll(() {
        yt.close();
      });

      test('visionosSabr returns playable SABR audio', () async {
        final manifest = await yt.videos.streams.getManifest(
          sampleVideoId,
          ytClients: [YoutubeApiClient.visionosSabr],
        );
        expect(manifest.sabrAudio, isNotEmpty);

        final firstChunk = await yt.videos.streams
            .get(manifest.sabrAudio.first)
            .first
            .timeout(const Duration(seconds: 20));
        expect(firstChunk, isNotEmpty);
      });
    },
    skip: runLive
        ? null
        : 'Set YT_LIVE_TESTS=1 to run live maintainer smoke tests',
  );

  group(
    'Watch Page BotGuard Attestation',
    () {
      test('extracts paired BotGuard challenge from watch page', () async {
        final resp = await http.get(
          Uri.parse('https://www.youtube.com/watch?v=$sampleVideoId'),
          headers: const {
            'User-Agent': YoutubeApiClient.defaultBrowserUserAgent,
            'Cookie': 'SOCS=CAI',
            'Accept-Language': 'en-US,en;q=0.9',
          },
        );
        final ctx = extractWebPageAttestationContext(resp.body);
        expect(ctx, isNotNull);
        expect(ctx!.challenge, isNotNull);
        expect(ctx.challenge, isNotEmpty);
      });
    },
    skip: runLive
        ? null
        : 'Set YT_LIVE_TESTS=1 to run live maintainer smoke tests',
  );

  group(
    'Core Metadata Sanity',
    () {
      late YoutubeExplode yt;

      setUpAll(() {
        yt = YoutubeExplode();
      });

      tearDownAll(() {
        yt.close();
      });

      test('videos.get, search.search, and closedCaptions work', () async {
        final video = await yt.videos.get(sampleVideoId);
        expect(video.title, isNotEmpty);
        expect(video.author, isNotEmpty);

        final results = await yt.search.search('daft punk');
        expect(results, isNotEmpty);

        final captions = await yt.videos.closedCaptions.getManifest(
          sampleVideoId,
        );
        expect(captions, isA<ClosedCaptionManifest>());
      });
    },
    skip: runLive
        ? null
        : 'Set YT_LIVE_TESTS=1 to run live maintainer smoke tests',
  );

  group(
    'Optional Chromium CDP Solver & BotGuard Minting',
    () {
      test(
        'mints PO token and resolves webRemix manifest with Chromium',
        () async {
          final runner = await ChromiumCdpJsRunner.tryCreate();
          if (runner == null) {
            markTestSkipped('No Chromium/Chrome binary available');
            return;
          }

          final httpClient = YoutubeHttpClient();
          final jsSolver = RunnerEJSSolver(runner: runner);
          final poProvider = BotGuardPoTokenProvider(
            runner: runner,
            httpClient: httpClient,
          );
          final yt = YoutubeExplode(
            httpClient: httpClient,
            jsSolver: jsSolver,
            poTokenProvider: poProvider,
          );

          try {
            final token = await poProvider.getPoToken(
              client: YoutubeApiClient.webRemix,
              videoId: VideoId(sampleVideoId),
            );
            expect(token, isNotNull);
            expect(
              token!.streamingDataPoToken ?? token.sessionPoToken,
              isNotEmpty,
            );

            final manifest = await yt.videos.streams.getManifest(
              sampleVideoId,
              ytClients: [YoutubeApiClient.webRemix],
            );
            expect(manifest.streams, isNotEmpty);
          } finally {
            yt.close();
            runner.dispose();
          }
        },
      );
    },
    skip: !runLive
        ? 'Set YT_LIVE_TESTS=1 to run live maintainer smoke tests'
        : !runChromium
        ? 'Set YT_LIVE_CHROMIUM=1 to run Chromium CDP BotGuard/EJS smoke test'
        : null,
  );
}
