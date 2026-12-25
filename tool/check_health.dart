// ignore_for_file: avoid_print
//
// Maintainer health-check & discovery CLI for youtube_explode_dart.
//
// Usage (run from the package root):
//   dart run tool/check_health.dart ejs
//   dart run tool/check_health.dart drift
//   dart run tool/check_health.dart clients [videoId] [--only a,b] [--probe-stream] [--chromium]
//   dart run tool/check_health.dart botguard [videoId] [--chromium]
//   dart run tool/check_health.dart dump-player <videoId> --client <name> [--sanitize]
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/js_challenge.dart';
import 'package:youtube_explode_dart/solvers.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'health_helpers.dart';

const String _defaultVideoId = 'dQw4w9WgXcQ';
const String _ejsModulesPath =
    'lib/src/reverse_engineering/challenges/ejs/ejs_modules.g.dart';
const List<String> _defaultClients = [
  'visionos',
  'visionosSabr',
  'androidVr',
  'ios',
  'safari',
  'webRemix',
  'web',
];

class _CliArgs {
  String? only;
  String? client;
  bool probeStream = false;
  bool chromium = false;
  bool sanitize = false;
  final List<String> positional = [];
}

_CliArgs _parseArgs(List<String> args) {
  final parsed = _CliArgs();
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    switch (arg) {
      case '--probe-stream':
        parsed.probeStream = true;
      case '--chromium':
        parsed.chromium = true;
      case '--sanitize':
        parsed.sanitize = true;
      case '--only':
        if (i + 1 >= args.length) {
          throw ArgumentError('--only requires a comma-separated client list');
        }
        parsed.only = args[++i];
      case '--client':
        if (i + 1 >= args.length) {
          throw ArgumentError('--client requires a client name');
        }
        parsed.client = args[++i];
      default:
        parsed.positional.add(arg);
    }
  }
  return parsed;
}

String? _clientVersion(YoutubeApiClient client) {
  final context = client.payload['context'] as Map<String, dynamic>?;
  final clientMap = context?['client'] as Map<String, dynamic>?;
  return clientMap?['clientVersion']?.toString();
}

Future<void> _cmdEjs() async {
  final file = File(_ejsModulesPath);
  if (!file.existsSync()) {
    throw StateError('Missing $_ejsModulesPath');
  }
  final current = extractCurrentEjsVersion(file.readAsStringSync());
  final response = await http.get(
    Uri.parse('https://api.github.com/repos/yt-dlp/ejs/releases/latest'),
    headers: const {'Accept': 'application/vnd.github+json'},
  );
  if (response.statusCode != 200) {
    throw StateError('GitHub API returned HTTP ${response.statusCode}');
  }
  final json = jsonDecode(response.body) as Map<String, dynamic>;
  final latest = json['tag_name']?.toString();

  print('=== EJS Solver Module Status ===');
  print('Local pinned version : ${current ?? 'unknown'}');
  print('Latest yt-dlp/ejs    : ${latest ?? 'unknown'}');
  if (current != null && latest != null && current == latest) {
    print('Status               : UP TO DATE');
  } else {
    print(
      'Status               : UPDATE AVAILABLE (run: dart run bin/ejs_updater.dart)',
    );
  }
}

Future<void> _cmdDrift() async {
  const headers = {
    'User-Agent': YoutubeApiClient.defaultBrowserUserAgent,
    'Cookie': 'SOCS=CAI',
    'Accept-Language': 'en-US,en;q=0.9',
  };

  final ytResp = await http.get(
    Uri.parse('https://www.youtube.com/'),
    headers: headers,
  );
  final ytmResp = await http.get(
    Uri.parse('https://music.youtube.com/'),
    headers: headers,
  );

  final liveWeb = extractYtcfgClientVersion(ytResp.body);
  final liveWebRemix = extractYtcfgClientVersion(ytmResp.body);
  final pinnedWeb = _clientVersion(YoutubeApiClient.web);
  final pinnedWebRemix = _clientVersion(YoutubeApiClient.webRemix);

  print('=== Client Version Drift Report ===');
  print(
    'defaultBrowserUserAgent : ${YoutubeApiClient.defaultBrowserUserAgent}',
  );
  print('WEB       pinned=$pinnedWeb | live=${liveWeb ?? 'not found'}');
  print(
    'WEB_REMIX pinned=$pinnedWebRemix | live=${liveWebRemix ?? 'not found'}',
  );
  print('ANDROID_VR pinned=${_clientVersion(YoutubeApiClient.androidVr)}');
  print('VISIONOS   pinned=${_clientVersion(YoutubeApiClient.visionos)}');
  print(
    'ANDROID_MUSIC pinned=${_clientVersion(YoutubeApiClient.androidMusic)}',
  );
  print('TVHTML5    pinned=${_clientVersion(YoutubeApiClient.tv)}');
}

Future<void> _cmdClients(String videoId, _CliArgs opts) async {
  final names = opts.only != null
      ? opts.only!
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList()
      : _defaultClients;

  ChromiumCdpJsRunner? runner;
  YoutubeExplode? yt;
  final httpClient = YoutubeHttpClient();

  try {
    if (opts.chromium) {
      runner = await ChromiumCdpJsRunner.tryCreate();
      if (runner == null) {
        print(
          'Warning: no Chromium/Chrome binary found; continuing without JS runner',
        );
      }
    }

    final jsSolver = runner != null ? RunnerEJSSolver(runner: runner) : null;
    final poProvider = runner != null
        ? BotGuardPoTokenProvider(runner: runner, httpClient: httpClient)
        : null;

    yt = YoutubeExplode(
      httpClient: httpClient,
      jsSolver: jsSolver,
      poTokenProvider: poProvider,
    );

    print(
      '=== Client Matrix for $videoId '
      '(probe=${opts.probeStream}, chromium=${runner != null}) ===',
    );
    print(
      'client          | total | audio | video | muxed | hls | sabr | probe    | notes',
    );
    print(
      '----------------+-------+-------+-------+-------+-----+------+----------+------',
    );

    for (final name in names) {
      final client = namedApiClients[name];
      if (client == null) {
        print('${name.padRight(15)} | UNKNOWN CLIENT');
        continue;
      }

      try {
        final manifest = await yt.videos.streams.getManifest(
          videoId,
          ytClients: [client],
        );
        final httpAudio = manifest.audioOnly
            .where((s) => s is! SabrStreamInfo)
            .toList();
        final httpVideo = manifest.videoOnly
            .where((s) => s is! SabrStreamInfo)
            .toList();

        var probeStatus = 'skip';
        if (opts.probeStream) {
          StreamInfo? target;
          if (manifest.sabrAudio.isNotEmpty) {
            target = manifest.sabrAudio.first;
          } else if (httpAudio.isNotEmpty) {
            target = httpAudio.first;
          } else if (manifest.muxed.isNotEmpty) {
            target = manifest.muxed.first;
          }
          if (target == null) {
            probeStatus = 'none';
          } else {
            try {
              final chunk = await yt.videos.streams
                  .get(target)
                  .first
                  .timeout(const Duration(seconds: 15));
              probeStatus = chunk.isNotEmpty ? 'OK' : 'empty';
            } catch (e) {
              probeStatus = 'FAIL';
              print(
                '${name.padRight(15)} | '
                '${manifest.streams.length.toString().padLeft(5)} | '
                '${httpAudio.length.toString().padLeft(5)} | '
                '${httpVideo.length.toString().padLeft(5)} | '
                '${manifest.muxed.length.toString().padLeft(5)} | '
                '${manifest.hls.length.toString().padLeft(3)} | '
                '${manifest.sabr.length.toString().padLeft(4)} | '
                '${probeStatus.padRight(8)} | ${e.runtimeType}: $e',
              );
              continue;
            }
          }
        }

        print(
          '${name.padRight(15)} | '
          '${manifest.streams.length.toString().padLeft(5)} | '
          '${httpAudio.length.toString().padLeft(5)} | '
          '${httpVideo.length.toString().padLeft(5)} | '
          '${manifest.muxed.length.toString().padLeft(5)} | '
          '${manifest.hls.length.toString().padLeft(3)} | '
          '${manifest.sabr.length.toString().padLeft(4)} | '
          '${probeStatus.padRight(8)} | ok',
        );
      } catch (e) {
        print('${name.padRight(15)} | ERROR | ${e.runtimeType}: $e');
      }
    }
  } finally {
    yt?.close();
    runner?.dispose();
  }
}

Future<void> _cmdBotguard(String videoId, _CliArgs opts) async {
  final httpClient = YoutubeHttpClient();
  ChromiumCdpJsRunner? runner;

  try {
    final resp = await http.get(
      Uri.parse('https://www.youtube.com/watch?v=$videoId'),
      headers: const {
        'User-Agent': YoutubeApiClient.defaultBrowserUserAgent,
        'Cookie': 'SOCS=CAI',
        'Accept-Language': 'en-US,en;q=0.9',
      },
    );
    final ctx = extractWebPageAttestationContext(resp.body);
    print('=== BotGuard Watch-Page Attestation ($videoId) ===');
    if (ctx == null) {
      print('context: MISSING (extraction returned null)');
      exitCode = 1;
      return;
    }
    String present(String? s) =>
        (s == null || s.isEmpty) ? 'empty' : 'set (${s.length} chars)';
    print('challenge      : ${present(ctx.challenge)}');
    print('eventId        : ${present(ctx.eventId)}');
    print('eacrToken      : ${present(ctx.eacrToken)}');
    print('visitorData    : ${present(ctx.visitorData)}');
    print('clientVersion  : ${present(ctx.clientVersion)}');
    print('sts            : ${present(ctx.signatureTimestamp)}');

    if (opts.chromium) {
      runner = await ChromiumCdpJsRunner.tryCreate();
      if (runner == null) {
        print('chromium       : NOT FOUND');
        return;
      }
      final provider = BotGuardPoTokenProvider(
        runner: runner,
        httpClient: httpClient,
      );
      final token = await provider.getPoToken(
        client: YoutubeApiClient.webRemix,
        videoId: VideoId(videoId),
      );
      print('sessionToken   : ${present(token?.sessionPoToken)}');
      print('gvsToken       : ${present(token?.streamingDataPoToken)}');
    }
  } finally {
    httpClient.close();
    runner?.dispose();
  }
}

Future<void> _cmdDumpPlayer(String videoId, _CliArgs opts) async {
  final clientName = opts.client ?? 'visionos';
  final client = namedApiClients[clientName];
  if (client == null) {
    throw ArgumentError(
      'Unknown client "$clientName". Valid: ${namedApiClients.keys.join(', ')}',
    );
  }

  final body = Map<String, dynamic>.from(client.payload)..['videoId'] = videoId;
  final headers = <String, String>{
    'Content-Type': 'application/json',
    ...client.headers.map((k, v) => MapEntry(k, v.toString())),
  };

  final resp = await http.post(
    Uri.parse(client.apiUrl),
    headers: headers,
    body: jsonEncode(body),
  );
  if (resp.statusCode != 200) {
    throw StateError('Player endpoint returned HTTP ${resp.statusCode}');
  }

  final data = jsonDecode(resp.body) as Map<String, dynamic>;
  print('=== Player Response Summary ($clientName / $videoId) ===');
  print(summarizePlayerResponse(data));

  final dir = Directory('tool/output');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final suffix = opts.sanitize ? '_sanitized' : '';
  final file = File('${dir.path}/player_${clientName}_$videoId$suffix.json');
  final output = opts.sanitize ? sanitizePlayerJson(data) : data;
  await file.writeAsString(const JsonEncoder.withIndent('  ').convert(output));
  print('wrote ${file.path}');
}

Future<void> main(List<String> args) async {
  final opts = _parseArgs(args);
  if (opts.positional.isEmpty) {
    print(
      'Usage: dart run tool/check_health.dart '
      '<ejs|drift|clients|botguard|dump-player> [videoId] '
      '[--only a,b] [--probe-stream] [--chromium] [--client name] [--sanitize]',
    );
    exit(64);
  }

  final cmd = opts.positional[0];
  final videoId = opts.positional.length > 1
      ? opts.positional[1]
      : _defaultVideoId;

  switch (cmd) {
    case 'ejs':
      await _cmdEjs();
    case 'drift':
      await _cmdDrift();
    case 'clients':
      await _cmdClients(videoId, opts);
    case 'botguard':
      await _cmdBotguard(videoId, opts);
    case 'dump-player':
      await _cmdDumpPlayer(videoId, opts);
    default:
      throw ArgumentError('Unknown command: $cmd');
  }
}
