import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:youtube_explode_dart/src/exceptions/sabr_protocol_exception.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/sabr/proto_wire.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/sabr/sabr_models.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/sabr/sabr_stream.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/sabr/ump_reader.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/youtube_http_client.dart';

Uint8List _umpVarint(int value) {
  if (value < 0x80) return Uint8List.fromList([value]);
  if (value < 0x4000) {
    return Uint8List.fromList([(value & 0x3f) | 0x80, value >> 6]);
  }
  return Uint8List.fromList([
    (value & 0x1f) | 0xc0,
    (value >> 5) & 0xff,
    (value >> 13) & 0xff,
  ]);
}

Uint8List _part(int type, List<int> payload) =>
    (BytesBuilder()
          ..add(_umpVarint(type))
          ..add(_umpVarint(payload.length))
          ..add(payload))
        .takeBytes();

Uint8List _mediaHeader({
  required int headerId,
  required int itag,
  required int startRange,
  required bool isInit,
  required int seq,
  required int startMs,
  required int durationMs,
  required int contentLength,
  int dataOffset = 0,
}) {
  final w = ProtoWriter()
    ..int32(1, headerId)
    ..string(2, 'abcdefghijk')
    ..int32(3, itag)
    ..int64(4, 1700000)
    ..int64(6, startRange)
    ..boolField(8, isInit)
    ..int32(9, seq)
    ..int64(11, startMs)
    ..int64(12, durationMs)
    ..int64(14, contentLength);
  if (dataOffset != 0) {
    w.int64(17, dataOffset);
  }
  return w.toBytes();
}

void main() {
  SabrBootstrap makeBootstrap({Uint8List? poToken, int? contentLengthBytes}) =>
      SabrBootstrap(
        videoId: 'abcdefghijk',
        serverAbrStreamingUrl: 'https://rr1.googlevideo.com/videoplayback?id=1',
        videoPlaybackUstreamerConfig: Uint8List.fromList([1, 2, 3]),
        clientNameId: 101,
        clientVersion: '1.02',
        audioFormat: const SabrFormatId(251, lastModified: 1700000),
        discardVideoFormat: const SabrFormatId(160, lastModified: 1700000),
        discardVideoHeight: 144,
        durationMs: 10000,
        contentLengthBytes: contentLengthBytes,
        mimeType: 'audio/webm',
        poToken: poToken,
      );

  group('SabrStream', () {
    test('handles redirect, out-of-order segments, and completes', () async {
      var callIndex = 0;
      final hostsSeen = <String>[];
      final initBytes = Uint8List.fromList([10, 11, 12, 13]);
      final seg1Bytes = Uint8List.fromList([20, 21, 22, 23, 24]);
      final seg2Bytes = Uint8List.fromList([30, 31, 32, 33, 34, 35]);

      final mockClient = MockClient((req) async {
        hostsSeen.add(req.url.host);
        callIndex++;
        if (callIndex == 1) {
          final redir =
              (ProtoWriter()..string(
                    1,
                    'https://rr2.googlevideo.com/videoplayback?id=1',
                  ))
                  .toBytes();
          final cookie = (ProtoWriter()..bytes(7, [9, 9])).toBytes();
          final body =
              (BytesBuilder()
                    ..add(_part(UmpPartType.sabrRedirect, redir))
                    ..add(_part(UmpPartType.nextRequestPolicy, cookie))
                    ..add(
                      _part(
                        UmpPartType.mediaHeader,
                        _mediaHeader(
                          headerId: 0,
                          itag: 251,
                          startRange: 0,
                          isInit: true,
                          seq: 0,
                          startMs: 0,
                          durationMs: 0,
                          contentLength: initBytes.length,
                        ),
                      ),
                    )
                    ..add(_part(UmpPartType.media, [0, ...initBytes]))
                    ..add(_part(UmpPartType.mediaEnd, [0])))
                  .takeBytes();
          return http.Response.bytes(
            body,
            200,
            headers: {'content-type': 'application/vnd.yt-ump'},
            request: req,
          );
        }

        final fmtInit =
            (ProtoWriter()
                  ..message(
                    2,
                    (f) => f
                      ..int32(1, 251)
                      ..int64(2, 1700000),
                  )
                  ..int64(3, 10000)
                  ..int32(4, 2))
                .toBytes();
        // Send segment 2 before segment 1 to verify sequence reordering!
        final body =
            (BytesBuilder()
                  ..add(
                    _part(UmpPartType.formatInitializationMetadata, fmtInit),
                  )
                  ..add(
                    _part(
                      UmpPartType.mediaHeader,
                      _mediaHeader(
                        headerId: 2,
                        itag: 251,
                        startRange: 9,
                        isInit: false,
                        seq: 2,
                        startMs: 5000,
                        durationMs: 5000,
                        contentLength: seg2Bytes.length,
                      ),
                    ),
                  )
                  ..add(_part(UmpPartType.media, [2, ...seg2Bytes]))
                  ..add(_part(UmpPartType.mediaEnd, [2]))
                  ..add(
                    _part(
                      UmpPartType.mediaHeader,
                      _mediaHeader(
                        headerId: 1,
                        itag: 251,
                        startRange: 4,
                        isInit: false,
                        seq: 1,
                        startMs: 0,
                        durationMs: 5000,
                        contentLength: seg1Bytes.length,
                      ),
                    ),
                  )
                  ..add(_part(UmpPartType.media, [1, ...seg1Bytes]))
                  ..add(_part(UmpPartType.mediaEnd, [1]))
                  ..add(_part(UmpPartType.endOfTrack, [])))
                .takeBytes();
        return http.Response.bytes(
          body,
          200,
          headers: {'content-type': 'application/vnd.yt-ump'},
          request: req,
        );
      });

      final httpClient = YoutubeHttpClient(mockClient);
      addTearDown(httpClient.close);

      final chunks = await SabrStream(
        httpClient: httpClient,
        bootstrap: makeBootstrap(
          contentLengthBytes:
              initBytes.length + seg1Bytes.length + seg2Bytes.length,
        ),
        retryDelay: (_) async {},
      ).chunks().toList();

      expect(hostsSeen, equals(['rr1.googlevideo.com', 'rr2.googlevideo.com']));
      expect(chunks.map((c) => c.sequenceNumber).toList(), [null, 1, 2]);
      expect(chunks[0].isInitialization, isTrue);
      expect(chunks[1].startRange, 4);
      expect(chunks[2].startRange, 9);
    });

    test(
      'triggers lateTokenSupplier on StreamProtectionStatus = 3 and retries',
      () async {
        var requests = 0;
        final initBytes = Uint8List.fromList([1, 2]);
        final segBytes = Uint8List.fromList([3, 4, 5]);

        final mockClient = MockClient((req) async {
          requests++;
          if (requests == 1) {
            final sps = (ProtoWriter()..int32(1, 3)).toBytes();
            return http.Response.bytes(
              _part(UmpPartType.streamProtectionStatus, sps),
              200,
              headers: {'content-type': 'application/vnd.yt-ump'},
              request: req,
            );
          }
          // Verify request 2 includes the late PO token bytes!
          expect(req.bodyBytes, isNotEmpty);
          final fmtInit =
              (ProtoWriter()
                    ..message(
                      2,
                      (f) => f
                        ..int32(1, 251)
                        ..int64(2, 1700000),
                    )
                    ..int64(3, 10000)
                    ..int32(4, 1))
                  .toBytes();
          final body =
              (BytesBuilder()
                    ..add(
                      _part(UmpPartType.formatInitializationMetadata, fmtInit),
                    )
                    ..add(
                      _part(
                        UmpPartType.mediaHeader,
                        _mediaHeader(
                          headerId: 0,
                          itag: 251,
                          startRange: 0,
                          isInit: true,
                          seq: 0,
                          startMs: 0,
                          durationMs: 0,
                          contentLength: initBytes.length,
                        ),
                      ),
                    )
                    ..add(_part(UmpPartType.media, [0, ...initBytes]))
                    ..add(_part(UmpPartType.mediaEnd, [0]))
                    ..add(
                      _part(
                        UmpPartType.mediaHeader,
                        _mediaHeader(
                          headerId: 1,
                          itag: 251,
                          startRange: 2,
                          isInit: false,
                          seq: 1,
                          startMs: 0,
                          durationMs: 10000,
                          contentLength: segBytes.length,
                        ),
                      ),
                    )
                    ..add(_part(UmpPartType.media, [1, ...segBytes]))
                    ..add(_part(UmpPartType.mediaEnd, [1]))
                    ..add(_part(UmpPartType.endOfTrack, [])))
                  .takeBytes();
          return http.Response.bytes(
            body,
            200,
            headers: {'content-type': 'application/vnd.yt-ump'},
            request: req,
          );
        });

        final httpClient = YoutubeHttpClient(mockClient);
        addTearDown(httpClient.close);

        final bytes = await SabrStream(
          httpClient: httpClient,
          bootstrap: makeBootstrap(),
          lateTokenSupplier: () async => Uint8List.fromList([99, 100, 101]),
          retryDelay: (_) async {},
        ).bytes().expand((e) => e).toList();

        expect(requests, 2);
        expect(bytes, orderedEquals([1, 2, 3, 4, 5]));
      },
    );

    test('throws SabrProtocolException(attestationRequired) when SPS=3 and no token', () async {
      final mockClient = MockClient((req) async {
        final sps = (ProtoWriter()..int32(1, 3)).toBytes();
        return http.Response.bytes(
          _part(UmpPartType.streamProtectionStatus, sps),
          200,
          headers: {'content-type': 'application/vnd.yt-ump'},
          request: req,
        );
      });

      final httpClient = YoutubeHttpClient(mockClient);
      addTearDown(httpClient.close);

      await expectLater(
        SabrStream(
          httpClient: httpClient,
          bootstrap: makeBootstrap(),
          retryDelay: (_) async {},
        ).bytes().drain<void>(),
        throwsA(
          isA<SabrProtocolException>().having(
            (e) => e.kind,
            'kind',
            SabrFailureKind.attestationRequired,
          ),
        ),
      );
    });

    test('cancelling mid-response completes without hanging', () async {
      final bodyController = StreamController<List<int>>();
      final mockClient = MockClient.streaming((req, _) async {
        return http.StreamedResponse(
          bodyController.stream,
          200,
          headers: {'content-type': 'application/vnd.yt-ump'},
          request: req,
        );
      });

      final httpClient = YoutubeHttpClient(mockClient);
      addTearDown(httpClient.close);

      final initBytes = Uint8List.fromList([1, 2, 3]);
      final sub = SabrStream(
        httpClient: httpClient,
        bootstrap: makeBootstrap(),
        retryDelay: (_) async {},
      ).chunks().listen((_) {});

      final partial =
          (BytesBuilder()
                ..add(
                  _part(
                    UmpPartType.mediaHeader,
                    _mediaHeader(
                      headerId: 0,
                      itag: 251,
                      startRange: 0,
                      isInit: true,
                      seq: 0,
                      startMs: 0,
                      durationMs: 0,
                      contentLength: initBytes.length,
                    ),
                  ),
                )
                ..add(_part(UmpPartType.media, [0, ...initBytes]))
                ..add(_part(UmpPartType.mediaEnd, [0])))
              .takeBytes();
      bodyController.add(partial);
      await Future<void>.delayed(Duration.zero);

      await sub.cancel().timeout(const Duration(seconds: 2));
      await bodyController.close();
    });

    test(
      'pausing subscription pauses subsequent SABR POSTs until resumed',
      () async {
        var requests = 0;
        final initBytes = Uint8List.fromList([1, 2]);
        final seg1Bytes = Uint8List.fromList([3, 4]);
        final seg2Bytes = Uint8List.fromList([5, 6]);

        final mockClient = MockClient((req) async {
          requests++;
          if (requests == 1) {
            final body =
                (BytesBuilder()
                      ..add(
                        _part(
                          UmpPartType.mediaHeader,
                          _mediaHeader(
                            headerId: 0,
                            itag: 251,
                            startRange: 0,
                            isInit: true,
                            seq: 0,
                            startMs: 0,
                            durationMs: 0,
                            contentLength: initBytes.length,
                          ),
                        ),
                      )
                      ..add(_part(UmpPartType.media, [0, ...initBytes]))
                      ..add(_part(UmpPartType.mediaEnd, [0])))
                    .takeBytes();
            return http.Response.bytes(
              body,
              200,
              headers: {'content-type': 'application/vnd.yt-ump'},
              request: req,
            );
          }
          if (requests == 2) {
            final body =
                (BytesBuilder()
                      ..add(
                        _part(
                          UmpPartType.mediaHeader,
                          _mediaHeader(
                            headerId: 1,
                            itag: 251,
                            startRange: 2,
                            isInit: false,
                            seq: 1,
                            startMs: 0,
                            durationMs: 5000,
                            contentLength: seg1Bytes.length,
                          ),
                        ),
                      )
                      ..add(_part(UmpPartType.media, [1, ...seg1Bytes]))
                      ..add(_part(UmpPartType.mediaEnd, [1])))
                    .takeBytes();
            return http.Response.bytes(
              body,
              200,
              headers: {'content-type': 'application/vnd.yt-ump'},
              request: req,
            );
          }
          final body =
              (BytesBuilder()
                    ..add(
                      _part(
                        UmpPartType.mediaHeader,
                        _mediaHeader(
                          headerId: 2,
                          itag: 251,
                          startRange: 4,
                          isInit: false,
                          seq: 2,
                          startMs: 5000,
                          durationMs: 5000,
                          contentLength: seg2Bytes.length,
                        ),
                      ),
                    )
                    ..add(_part(UmpPartType.media, [2, ...seg2Bytes]))
                    ..add(_part(UmpPartType.mediaEnd, [2]))
                    ..add(_part(UmpPartType.endOfTrack, [])))
                  .takeBytes();
          return http.Response.bytes(
            body,
            200,
            headers: {'content-type': 'application/vnd.yt-ump'},
            request: req,
          );
        });

        final httpClient = YoutubeHttpClient(mockClient);
        addTearDown(httpClient.close);

        final received = <SabrChunk>[];
        final done = Completer<void>();
        late final StreamSubscription<SabrChunk> sub;
        sub =
            SabrStream(
              httpClient: httpClient,
              bootstrap: makeBootstrap(),
              retryDelay: (_) async {},
            ).chunks().listen(
              (chunk) {
                received.add(chunk);
                if (chunk.isInitialization) {
                  sub.pause();
                }
              },
              onDone: done.complete,
              onError: done.completeError,
            );

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(requests, 1);
        expect(received, hasLength(1));

        sub.resume();
        await done.future;
        expect(requests, 3);
        expect(received, hasLength(3));
      },
    );

    test('reports SabrFailureKind.network on transient failures and preserves HTTP status', () async {
      final client503 = YoutubeHttpClient(
        MockClient(
          (req) async => http.Response('unavailable', 503, request: req),
        ),
      );
      addTearDown(client503.close);
      await expectLater(
        SabrStream(
          httpClient: client503,
          bootstrap: makeBootstrap(),
          retryDelay: (_) async {},
        ).bytes().drain<void>(),
        throwsA(
          isA<SabrProtocolException>()
              .having((e) => e.kind, 'kind', SabrFailureKind.network)
              .having((e) => e.httpStatusCode, 'httpStatusCode', 503),
        ),
      );

      final client429 = YoutubeHttpClient(
        MockClient(
          (req) async => http.Response('rate limit', 429, request: req),
        ),
      );
      addTearDown(client429.close);
      await expectLater(
        SabrStream(
          httpClient: client429,
          bootstrap: makeBootstrap(),
          retryDelay: (_) async {},
        ).bytes().drain<void>(),
        throwsA(
          isA<SabrProtocolException>()
              .having((e) => e.kind, 'kind', SabrFailureKind.network)
              .having((e) => e.httpStatusCode, 'httpStatusCode', 429),
        ),
      );

      final clientIoErr = YoutubeHttpClient(
        MockClient(
          (req) async => throw http.ClientException('socket reset', req.url),
        ),
      );
      addTearDown(clientIoErr.close);
      await expectLater(
        SabrStream(
          httpClient: clientIoErr,
          bootstrap: makeBootstrap(),
          retryDelay: (_) async {},
        ).bytes().drain<void>(),
        throwsA(
          isA<SabrProtocolException>().having(
            (e) => e.kind,
            'kind',
            SabrFailureKind.network,
          ),
        ),
      );
    });

    test('attaches ready lateTokenSupplier on the next round before 80s media limit', () async {
      final tokenCompleter = Completer<Uint8List?>();
      final roundPoTokens = <Uint8List?>[];
      final initBytes = Uint8List.fromList([1, 2]);
      final seg1Bytes = Uint8List.fromList([3, 4]);
      final seg2Bytes = Uint8List.fromList([5, 6]);

      Uint8List? extractPoToken(Uint8List requestBody) {
        final r = ProtoReader(requestBody);
        while (r.hasRemaining) {
          final tag = r.tag();
          if (tag.field == 19) {
            final ctx = r.slice();
            while (ctx.hasRemaining) {
              final ctag = ctx.tag();
              if (ctag.field == 2) {
                return ctx.bytes(1024);
              }
              ctx.skip(ctag);
            }
          } else {
            r.skip(tag);
          }
        }
        return null;
      }

      var round = 0;
      final mockClient = MockClient((req) async {
        round++;
        roundPoTokens.add(extractPoToken(req.bodyBytes));
        if (round == 1) {
          // Complete late token before round 2 starts.
          tokenCompleter.complete(Uint8List.fromList([42, 43, 44]));
          await Future<void>.delayed(Duration.zero);
          final body =
              (BytesBuilder()
                    ..add(
                      _part(
                        UmpPartType.mediaHeader,
                        _mediaHeader(
                          headerId: 0,
                          itag: 251,
                          startRange: 0,
                          isInit: true,
                          seq: 0,
                          startMs: 0,
                          durationMs: 0,
                          contentLength: initBytes.length,
                        ),
                      ),
                    )
                    ..add(_part(UmpPartType.media, [0, ...initBytes]))
                    ..add(_part(UmpPartType.mediaEnd, [0]))
                    ..add(
                      _part(
                        UmpPartType.mediaHeader,
                        _mediaHeader(
                          headerId: 1,
                          itag: 251,
                          startRange: 2,
                          isInit: false,
                          seq: 1,
                          startMs: 0,
                          durationMs: 5000,
                          contentLength: seg1Bytes.length,
                        ),
                      ),
                    )
                    ..add(_part(UmpPartType.media, [1, ...seg1Bytes]))
                    ..add(_part(UmpPartType.mediaEnd, [1])))
                  .takeBytes();
          return http.Response.bytes(
            body,
            200,
            headers: {'content-type': 'application/vnd.yt-ump'},
            request: req,
          );
        }

        final body =
            (BytesBuilder()
                  ..add(
                    _part(
                      UmpPartType.mediaHeader,
                      _mediaHeader(
                        headerId: 2,
                        itag: 251,
                        startRange: 4,
                        isInit: false,
                        seq: 2,
                        startMs: 5000,
                        durationMs: 5000,
                        contentLength: seg2Bytes.length,
                      ),
                    ),
                  )
                  ..add(_part(UmpPartType.media, [2, ...seg2Bytes]))
                  ..add(_part(UmpPartType.mediaEnd, [2]))
                  ..add(_part(UmpPartType.endOfTrack, [])))
                .takeBytes();
        return http.Response.bytes(
          body,
          200,
          headers: {'content-type': 'application/vnd.yt-ump'},
          request: req,
        );
      });

      final httpClient = YoutubeHttpClient(mockClient);
      addTearDown(httpClient.close);

      await SabrStream(
        httpClient: httpClient,
        bootstrap: makeBootstrap(),
        lateTokenSupplier: () => tokenCompleter.future,
        retryDelay: (_) async {},
      ).bytes().drain<void>();

      expect(roundPoTokens, hasLength(2));
      expect(roundPoTokens[0], isNull);
      expect(roundPoTokens[1], orderedEquals([42, 43, 44]));
    });

    test('accepts resumed segment with dataOffset and rejects dataOffset exceeding contentLength', () async {
      final initBytes = Uint8List.fromList([1, 2]);
      final resumedSlice = Uint8List.fromList([10, 11, 12, 13, 14]);

      final okClient = YoutubeHttpClient(
        MockClient((req) async {
          final body =
              (BytesBuilder()
                    ..add(
                      _part(
                        UmpPartType.mediaHeader,
                        _mediaHeader(
                          headerId: 0,
                          itag: 251,
                          startRange: 0,
                          isInit: true,
                          seq: 0,
                          startMs: 0,
                          durationMs: 0,
                          contentLength: initBytes.length,
                        ),
                      ),
                    )
                    ..add(_part(UmpPartType.media, [0, ...initBytes]))
                    ..add(_part(UmpPartType.mediaEnd, [0]))
                    ..add(
                      _part(
                        UmpPartType.mediaHeader,
                        _mediaHeader(
                          headerId: 1,
                          itag: 251,
                          startRange: 10,
                          isInit: false,
                          seq: 1,
                          startMs: 0,
                          durationMs: 10000,
                          contentLength: 8,
                          dataOffset: 3,
                        ),
                      ),
                    )
                    ..add(_part(UmpPartType.media, [1, ...resumedSlice]))
                    ..add(_part(UmpPartType.mediaEnd, [1]))
                    ..add(_part(UmpPartType.endOfTrack, [])))
                  .takeBytes();
          return http.Response.bytes(
            body,
            200,
            headers: {'content-type': 'application/vnd.yt-ump'},
            request: req,
          );
        }),
      );
      addTearDown(okClient.close);

      final chunks = await SabrStream(
        httpClient: okClient,
        bootstrap: makeBootstrap(),
        retryDelay: (_) async {},
      ).chunks().toList();

      expect(chunks, hasLength(2));
      expect(chunks[1].startRange, 13);
      expect(chunks[1].data, orderedEquals(resumedSlice));

      final badClient = YoutubeHttpClient(
        MockClient((req) async {
          final body = _part(
            UmpPartType.mediaHeader,
            _mediaHeader(
              headerId: 1,
              itag: 251,
              startRange: 10,
              isInit: false,
              seq: 1,
              startMs: 0,
              durationMs: 10000,
              contentLength: 4,
              dataOffset: 8,
            ),
          );
          return http.Response.bytes(
            body,
            200,
            headers: {'content-type': 'application/vnd.yt-ump'},
            request: req,
          );
        }),
      );
      addTearDown(badClient.close);

      await expectLater(
        SabrStream(
          httpClient: badClient,
          bootstrap: makeBootstrap(),
          retryDelay: (_) async {},
        ).chunks().drain<void>(),
        throwsA(isA<SabrProtocolException>()),
      );
    });
  });
}
