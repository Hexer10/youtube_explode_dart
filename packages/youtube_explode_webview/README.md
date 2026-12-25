# youtube_explode_webview

Flutter companion package for `youtube_explode_dart` providing `WebViewJsRunner` (an offscreen `BaseWebJsRunner` backed by `webview_flutter`) and `WebViewBotGuardBundle` to share a single hidden WebView between `BotGuardPoTokenProvider` and `RunnerEJSSolver`.

## Usage

```dart
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'package:youtube_explode_webview/youtube_explode_webview.dart';

final httpClient = YoutubeHttpClient();
final bundle = WebViewBotGuardBundle(httpClient: httpClient);
final yt = YoutubeExplode(
  httpClient: httpClient,
  jsSolver: bundle.jsSolver,
  poTokenProvider: bundle.poTokenProvider,
);
```
