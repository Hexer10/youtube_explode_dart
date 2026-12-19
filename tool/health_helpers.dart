// Internal tooling helper for `tool/check_health.dart`.
// Not exported from lib/.
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// Maps CLI client names to their [YoutubeApiClient] definitions.
final Map<String, YoutubeApiClient> namedApiClients = {
  'visionos': YoutubeApiClient.visionos,
  'visionosSabr': YoutubeApiClient.visionosSabr,
  'androidVr': YoutubeApiClient.androidVr,
  'ios': YoutubeApiClient.ios,
  'android': YoutubeApiClient.android,
  'androidMusic': YoutubeApiClient.androidMusic,
  'safari': YoutubeApiClient.safari,
  'tv': YoutubeApiClient.tv,
  'mweb': YoutubeApiClient.mweb,
  'webRemix': YoutubeApiClient.webRemix,
  'web': YoutubeApiClient.web,
  'tvHtml5Simply': YoutubeApiClient.tvHtml5Simply,
};

final RegExp _ejsVersionExp = RegExp(r'^//\s*VERSION=(.+)$', multiLine: true);
final RegExp _ytcfgClientVersionExp = RegExp(
  r'"INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)"',
);

/// Extracts the pinned EJS bundle version from `ejs_modules.g.dart`.
String? extractCurrentEjsVersion(String ejsModulesSource) {
  final match = _ejsVersionExp.firstMatch(ejsModulesSource);
  final value = match?.group(1)?.trim();
  return (value == null || value.isEmpty) ? null : value;
}

/// Extracts `INNERTUBE_CLIENT_VERSION` from raw YouTube or YouTube Music HTML.
String? extractYtcfgClientVersion(String html) {
  final match = _ytcfgClientVersionExp.firstMatch(html);
  final value = match?.group(1)?.trim();
  return (value == null || value.isEmpty) ? null : value;
}

const Set<String> _droppedPlayerKeys = {
  'responseContext',
  'trackingParams',
  'clickTrackingParams',
  'adPlacements',
  'playerAds',
  'adSlots',
  'adBreakHeartbeatParams',
  'heartbeatParams',
  'attestation',
};

const Set<String> _redactedPlayerKeys = {
  'visitorData',
  'poToken',
  'serverAbrStreamingUrl',
  'url',
  'signatureCipher',
  'cipher',
  'dashManifestUrl',
  'hlsManifestUrl',
  'playbackTracking',
  'cookie',
  'authorization',
};

/// Returns a deep copy of a `/youtubei/v1/player` JSON payload safe for
/// committing as an offline fixture (no signed URLs, PO tokens, or tracking
/// noise; keeps format metadata like `itag`, `mimeType`, `bitrate`, etc.).
dynamic sanitizePlayerJson(dynamic data) {
  dynamic clean(dynamic node) {
    if (node is Map) {
      final out = <String, dynamic>{};
      for (final entry in node.entries) {
        final key = entry.key.toString();
        if (_droppedPlayerKeys.contains(key)) {
          continue;
        }
        if (_redactedPlayerKeys.contains(key)) {
          out[key] = '<REDACTED>';
          continue;
        }
        out[key] = clean(entry.value);
      }
      return out;
    }
    if (node is List) {
      return node.map(clean).toList();
    }
    return node;
  }

  return clean(data);
}

/// Returns a compact human-readable summary of a raw `/player` response.
String summarizePlayerResponse(Map<String, dynamic> data) {
  final playability = data['playabilityStatus'] as Map<String, dynamic>?;
  final status = playability?['status']?.toString() ?? 'unknown';
  final reason = playability?['reason']?.toString();

  final streaming = data['streamingData'] as Map<String, dynamic>?;
  final formats = (streaming?['formats'] as List?) ?? const [];
  final adaptive = (streaming?['adaptiveFormats'] as List?) ?? const [];
  final hasSabr =
      streaming?['serverAbrStreamingUrl']?.toString().isNotEmpty ?? false;
  final hasHls = streaming?['hlsManifestUrl']?.toString().isNotEmpty ?? false;
  final hasDash = streaming?['dashManifestUrl']?.toString().isNotEmpty ?? false;

  var directUrlCount = 0;
  var cipherCount = 0;
  for (final item in [...formats, ...adaptive]) {
    if (item is! Map) continue;
    if (item['url'] != null) directUrlCount++;
    if (item['signatureCipher'] != null || item['cipher'] != null) {
      cipherCount++;
    }
  }

  final buf = StringBuffer()
    ..writeln('playabilityStatus: $status${reason != null ? ' ($reason)' : ''}')
    ..writeln(
      'formats: ${formats.length} muxed, ${adaptive.length} adaptive '
      '(directUrl=$directUrlCount, cipher=$cipherCount)',
    )
    ..writeln('manifests: sabr=$hasSabr, hls=$hasHls, dash=$hasDash');
  return buf.toString().trimRight();
}
