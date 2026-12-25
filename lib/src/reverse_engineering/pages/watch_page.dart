import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as parser;
import 'package:http/http.dart' show HeadersWithSplitValues;

import '../../../youtube_explode_dart.dart';
import '../../extensions/helpers_extension.dart';
import '../../retry.dart';
import '../models/initial_data.dart';
import '../models/youtube_page.dart';
import '../player/player_response.dart';
import 'player_config_base.dart';

///
class WatchPage extends YoutubePage<WatchPageInitialData> {
  final VideoId videoId;

  static final RegExp _videoLikeExp = RegExp(
    r'"label"\s*:\s*"([\d,\.]+) likes"',
  );
  static final RegExp _videoDislikeExp = RegExp(
    r'"label"\s*:\s*"([\d,\.]+) dislikes"',
  );

  @override
  // Overridden to be non-nullable.
  // ignore: overridden_fields
  final Document root;

  /// Cookies linked to this webpage
  final Map<String, String> cookies;

  String get cookieString =>
      cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

  ///
  String? get sourceUrl {
    final url = root
        .querySelectorAll('script')
        .map((e) => e.attributes['src'])
        .nonNulls
        .firstWhereOrNull(
          (e) =>
              (e.contains('player_ias') || e.contains('player_es6')) &&
              e.endsWith('.js'),
        );
    if (url == null) {
      return null;
    }
    return 'https://youtube.com$url';
  }

  ///
  bool get isOk => root.body?.querySelector('#player') != null;

  ///
  bool get isVideoAvailable =>
      root.querySelector('meta[property="og:url"]') != null;

  ///
  int get videoLikeCount =>
      initialData.likesCount ??
      int.parse(
        _videoLikeExp
                .firstMatch(root.outerHtml)
                ?.group(1)
                ?.stripNonDigits()
                .nullIfWhitespace ??
            root
                .querySelector('.like-button-renderer-like-button')
                ?.text
                .stripNonDigits()
                .nullIfWhitespace ??
            '0',
      );

  ///
  int get videoDislikeCount =>
      initialData.disLikesCount ??
      int.parse(
        _videoDislikeExp
                .firstMatch(root.outerHtml)
                ?.group(1)
                ?.stripNonDigits()
                .nullIfWhitespace ??
            root
                .querySelector('.like-button-renderer-dislike-button')
                ?.text
                .stripNonDigits()
                .nullIfWhitespace ??
            '0',
      );

  static final _playerConfigExp = RegExp(r'ytplayer\.config\s*=\s*(\{.*\})');

  late final WatchPlayerConfig? playerConfig = getPlayerConfig();

  late final PlayerResponse? playerResponse = getInitialPlayerResponse();

  late final Map<String, dynamic> ytCfg = _getYtCfg();

  Map<String, dynamic> _getYtCfg() {
    final merged = <String, dynamic>{};
    const marker = 'ytcfg.set(';
    final scriptSources = root
        .querySelectorAll('script')
        .map((e) => e.text)
        .where((t) => t.contains(marker))
        .toList(growable: false);
    final sources = scriptSources.isNotEmpty ? scriptSources : [root.outerHtml];

    for (final source in sources) {
      var pos = 0;
      while (true) {
        final idx = source.indexOf(marker, pos);
        if (idx == -1) break;
        var start = idx + marker.length;
        while (start < source.length) {
          final ch = source.codeUnitAt(start);
          if (ch != 0x20 && ch != 0x09 && ch != 0x0A && ch != 0x0D) {
            break;
          }
          start++;
        }
        if (start < source.length && source.codeUnitAt(start) == 0x7B) {
          final block = _extractJsonObjectAt(source, start);
          if (block != null) {
            merged.addAll(block);
          }
        }
        pos = idx + marker.length;
      }
    }
    return merged;
  }

  static Map<String, dynamic>? _extractJsonObjectAt(
    String source,
    int openBraceIndex,
  ) {
    if (openBraceIndex < 0 ||
        openBraceIndex >= source.length ||
        source.codeUnitAt(openBraceIndex) != 0x7B) {
      return null;
    }

    var depth = 0;
    var inString = false;
    var escaped = false;

    for (var i = openBraceIndex; i < source.length; i++) {
      final ch = source.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C) {
          escaped = true;
        } else if (ch == 0x22) {
          inString = false;
        }
        continue;
      }

      if (ch == 0x22) {
        inString = true;
      } else if (ch == 0x7B) {
        depth++;
      } else if (ch == 0x7D) {
        depth--;
        if (depth == 0) {
          try {
            final decoded = json.decode(
              source.substring(openBraceIndex, i + 1),
            );
            return decoded is Map<String, dynamic> ? decoded : null;
          } on FormatException {
            return null;
          }
        }
      }
    }
    return null;
  }

  ///
  WatchPlayerConfig? getPlayerConfig() {
    final jsonMap = _playerConfigExp
        .firstMatch(root.getElementsByTagName('html').first.text)
        ?.group(1)
        ?.extractJson();
    if (jsonMap == null) {
      return null;
    }
    return WatchPlayerConfig(jsonMap);
  }

  PlayerResponse? getInitialPlayerResponse() {
    final scriptText = root
        .querySelectorAll('script')
        .map((e) => e.text)
        .toList(growable: false);
    //TODO: Implement player response extraction from PlayerConfig if extracting from the script fails.
    return scriptText.extractGenericData(
      ['var ytInitialPlayerResponse = '],
      (root) => PlayerResponse(root),
      () => TransientFailureException(
        'Failed to retrieve initial player response, please report this to the project GitHub page.',
      ),
    );
  }

  ///
  WatchPage.parse(String raw, this.videoId, this.cookies)
    : root = parser.parse(raw),
      super(parser.parse(raw), (root) => WatchPageInitialData(root));

  ///
  static Future<WatchPage> get(YoutubeHttpClient httpClient, String videoId) {
    final url = Uri.parse(
      'https://www.youtube.com/watch?v=$videoId&bpctr=9999999999&has_verified=1&hl=en',
    );
    const defaultCookies = 'PREF=hl=en&tz=UTC; SOCS=CAI; GPS=1';
    const headers = {
      'User-Agent': YoutubeApiClient.defaultBrowserUserAgent,
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'en-us,en;q=0.5',
      'Sec-Fetch-Mode': 'navigate',
      'Cookie': defaultCookies,
    };

    return retry(httpClient, () async {
      final req = await httpClient.get(url, headers: headers, validate: true);

      final cookieList =
          req.headersSplitValues['set-cookie'] ?? const <String>[];
      final cookies = <String, String>{};
      for (final raw in cookieList) {
        final pair = raw.split(';').first;
        final eq = pair.indexOf('=');
        if (eq <= 0) continue;
        final name = pair.substring(0, eq).trim();
        final value = pair.substring(eq + 1).trim();
        if (name.isEmpty || value.isEmpty) continue;
        cookies[name] = value;
      }
      cookies.addAll({'PREF': 'hl=en', 'SOCS': 'CAI', 'GPS': '1'});

      final result = WatchPage.parse(req.body, VideoId(videoId), cookies);

      if (!result.isOk) {
        throw TransientFailureException('Video watch page is broken.');
      }

      if (!result.isVideoAvailable) {
        throw VideoUnavailableException.unavailable(VideoId(videoId));
      }
      return result;
    });
  }
}

/// Used internally
class WatchPlayerConfig implements PlayerConfigBase {
  @override
  final JsonMap root;

  ///
  WatchPlayerConfig(this.root);

  @override
  late final String sourceUrl =
      'https://youtube.com${root.getJson<String>('assets/js')}';

  ///
  late final PlayerResponse playerResponse = PlayerResponse.parse(
    root.getJson<String>('args/playerResponse')!,
  );
}

class WatchPageInitialData extends InitialData {
  WatchPageInitialData(super.root);

  late final int? likesCount = _getLikes();
  late final int? disLikesCount = _getDislikes();

  int? _getLikes() {
    if (root['contents'] != null) {
      final contents = root.getJson<List<dynamic>>(
        'contents/twoColumnWatchNextResults/results/results/contents',
      );
      final primaryInfo = contents?.firstWhereOrNull(
        (e) => e['videoPrimaryInfoRenderer'] != null,
      ) as JsonMap?;
      final topLevelButtons = primaryInfo?.getJson<List<dynamic>>(
        'videoPrimaryInfoRenderer/videoActions/menuRenderer/topLevelButtons',
      );

      if (topLevelButtons == null) {
        return null;
      }

      final likes =
          (topLevelButtons.elementAtOrNull(0) as JsonMap?)?.getJson<String>(
            'segmentedLikeDislikeButtonViewModel/likeButtonViewModel/likeButtonViewModel/toggleButtonViewModel/toggleButtonViewModel/defaultButtonViewModel/buttonViewModel/accessibilityText',
          ) ??
          (topLevelButtons.firstWhereOrNull(
            (e) => e['toggleButtonRenderer'] != null,
          ) as JsonMap?)?.getJson<String>(
            'toggleButtonRenderer/defaultText/accessibility/accessibilityData/label',
          );

      return likes.parseInt();
    }
    return null;
  }

  int? _getDislikes() {
    if (root['contents'] != null) {
      final contents = root.getJson<List<dynamic>>(
        'contents/twoColumnWatchNextResults/results/results/contents',
      );
      final primaryInfo = contents?.firstWhereOrNull(
        (e) => e['videoPrimaryInfoRenderer'] != null,
      ) as JsonMap?;
      final topLevelButtons = primaryInfo?.getJson<List<dynamic>>(
        'videoPrimaryInfoRenderer/videoActions/menuRenderer/topLevelButtons',
      );
      final likes =
          (topLevelButtons
                      ?.where((e) => e['toggleButtonRenderer'] != null)
                      .elementAtSafe(1)
                  as JsonMap?)
              ?.getJson<String>(
                'toggleButtonRenderer/defaultText/accessibility/accessibilityData/label',
              );

      return likes.parseInt();
    }
    return null;
  }

  List<MusicData>? getMusicData() {
    final panels = root.getJson<List<dynamic>>('engagementPanels');
    final section = panels?.firstWhereOrNull(
      (e) =>
          e['engagementPanelSectionListRenderer'] != null &&
          e['engagementPanelSectionListRenderer']['panelIdentifier'] ==
              'engagement-panel-structured-description',
    ) as JsonMap?;
    final items = section?.getJson<List<dynamic>>(
      'engagementPanelSectionListRenderer/content/structuredDescriptionContentRenderer/items',
    );
    final cardList = items?.firstWhereOrNull(
      (e) => e['horizontalCardListRenderer'] != null,
    ) as JsonMap?;
    final cards = cardList?.getJson<List<dynamic>>(
      'horizontalCardListRenderer/cards',
    );
    return cards
        ?.map((e) => (e as JsonMap).getJson<JsonMap>('videoAttributeViewModel'))
        .nonNulls
        .map(
          (e) => (
            song: e.getT<String>('title'),
            artist: e.getT<String>('subtitle'),
            album: e.getJson<String>('secondarySubtitle/content'),
            image: e.getJson<String>('image/sources/0/url')?.toUri(),
          ),
        )
        .toList();
  }
}
