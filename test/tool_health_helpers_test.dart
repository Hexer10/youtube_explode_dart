import 'dart:io';

import 'package:test/test.dart';

import '../tool/health_helpers.dart';

void main() {
  group('extractCurrentEjsVersion', () {
    test('reads version from real ejs_modules.g.dart', () {
      final src = File(
        'lib/src/reverse_engineering/challenges/ejs/ejs_modules.g.dart',
      ).readAsStringSync();
      final version = extractCurrentEjsVersion(src);
      expect(version, isNotNull);
      expect(version, matches(RegExp(r'^\d+\.\d+\.\d+')));
    });

    test('returns null when header is absent', () {
      expect(extractCurrentEjsVersion('const modules = {};'), isNull);
    });
  });

  group('extractYtcfgClientVersion', () {
    test('extracts INNERTUBE_CLIENT_VERSION from HTML', () {
      const html =
          '<script>ytcfg.set({"INNERTUBE_CLIENT_VERSION":"1.20261213.16.00"});</script>';
      expect(extractYtcfgClientVersion(html), equals('1.20261213.16.00'));
    });

    test('returns null when missing', () {
      expect(extractYtcfgClientVersion('<html></html>'), isNull);
    });
  });

  group('sanitizePlayerJson', () {
    test('drops noisy keys, redacts secrets, and keeps format metadata', () {
      final raw = {
        'responseContext': {'visitorData': 'SECRET'},
        'trackingParams': 'abc',
        'clickTrackingParams': 'def',
        'adPlacements': [],
        'playerAds': [],
        'adSlots': [],
        'adBreakHeartbeatParams': 'hb',
        'heartbeatParams': 'hb2',
        'attestation': {'playerAttestationRenderer': {}},
        'playbackTracking': {'videostatsPlaybackUrl': {}},
        'playabilityStatus': {'status': 'OK'},
        'visitorData': 'VISITOR_SECRET',
        'poToken': 'PO_SECRET',
        'streamingData': {
          'serverAbrStreamingUrl': 'https://rr1.googlevideo.com/sabr',
          'hlsManifestUrl': 'https://manifest.googlevideo.com/hls',
          'dashManifestUrl': 'https://manifest.googlevideo.com/dash',
          'formats': [
            {
              'itag': 18,
              'mimeType': 'video/mp4',
              'bitrate': 500000,
              'url': 'https://rr1.googlevideo.com/videoplayback?sig=123',
            },
          ],
          'adaptiveFormats': [
            {
              'itag': 251,
              'mimeType': 'audio/webm; codecs="opus"',
              'bitrate': 160000,
              'signatureCipher': 's=abc&url=https://...',
            },
          ],
        },
      };

      final sanitized = sanitizePlayerJson(raw) as Map<String, dynamic>;
      for (final dropped in const [
        'responseContext',
        'trackingParams',
        'clickTrackingParams',
        'adPlacements',
        'playerAds',
        'adSlots',
        'adBreakHeartbeatParams',
        'heartbeatParams',
        'attestation',
      ]) {
        expect(sanitized.containsKey(dropped), isFalse, reason: dropped);
      }

      expect(sanitized['visitorData'], equals('<REDACTED>'));
      expect(sanitized['poToken'], equals('<REDACTED>'));
      expect(sanitized['playbackTracking'], equals('<REDACTED>'));
      expect(sanitized['playabilityStatus'], equals({'status': 'OK'}));

      final streaming = sanitized['streamingData'] as Map<String, dynamic>;
      expect(streaming['serverAbrStreamingUrl'], equals('<REDACTED>'));
      expect(streaming['hlsManifestUrl'], equals('<REDACTED>'));
      expect(streaming['dashManifestUrl'], equals('<REDACTED>'));

      final format = (streaming['formats'] as List).first as Map;
      expect(format['itag'], equals(18));
      expect(format['mimeType'], equals('video/mp4'));
      expect(format['bitrate'], equals(500000));
      expect(format['url'], equals('<REDACTED>'));

      final adaptive = (streaming['adaptiveFormats'] as List).first as Map;
      expect(adaptive['itag'], equals(251));
      expect(adaptive['signatureCipher'], equals('<REDACTED>'));
    });
  });

  group('summarizePlayerResponse', () {
    test('reports playability, format counts, and manifest flags', () {
      final summary = summarizePlayerResponse({
        'playabilityStatus': {'status': 'OK'},
        'streamingData': {
          'serverAbrStreamingUrl': 'https://example.com',
          'formats': [
            {'itag': 18, 'url': 'https://example.com'},
          ],
          'adaptiveFormats': [
            {'itag': 251, 'signatureCipher': 's=...'},
          ],
        },
      });
      expect(summary, contains('playabilityStatus: OK'));
      expect(
        summary,
        contains('formats: 1 muxed, 1 adaptive (directUrl=1, cipher=1)'),
      );
      expect(summary, contains('manifests: sabr=true, hls=false, dash=false'));
    });
  });
}
