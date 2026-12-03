import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../files/private_files.dart';

/// Formats a message template containing `{0}`, `{1}`, ... placeholders.
/// Largest redirect body read before the connection is dropped.
const _maxRedirectBody = 64 * 1024;

typedef NetMessageFormatter = String Function(String template, List<Object?> values);

String _defaultFormatMessage(String template, List<Object?> values) =>
    template.replaceAllMapped(RegExp(r'\{(\d+)\}'), (m) {
      final index = int.parse(m[1]!);
      return index < values.length ? '${values[index]}' : m[0]!;
    });

/// One HTTP answer: status, body (also for 304: the cached one), ETag, next page link.
final class Reply {
  Reply(this.status, this.body, {this.etag, this.next, this.contentType = '', this.cached = false});

  final int status;
  final String body;
  final String? etag;

  /// `Link: <...>; rel="next"` header URL, if any.
  final String? next;
  final String contentType;

  /// Whether [body] came from the local cache (304 Not Modified).
  final bool cached;

  bool get ok => (status >= 200 && status < 300) || status == 304;
  Object? get json => jsonDecode(body);
}

/// A failed network request with a human-readable message.
final class FetchError implements Exception {
  FetchError(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

/// Network interface for pure-Dart core packages (tests inject a fake).
abstract interface class Fetcher {
  Future<Reply> get(String url, {Map<String, String> headers, int maxBytes, String? etag});
}

/// `dart:io` HTTPS client: HTTPS-only (including across redirects), redirect limit,
/// response byte cap, deadline per request (aborting the socket on timeout),
/// credential header stripping on cross-origin redirects, and configurable `userAgent`.
final class IoFetcher implements Fetcher {
  IoFetcher({
    this.timeout = const Duration(seconds: 30),
    Duration connectionTimeout = const Duration(seconds: 15),
    String userAgent = 'maprisma',
    this.maxRedirects = 3,
    NetMessageFormatter? formatMessage,
    HttpClient? client,
  }) : _format = formatMessage ?? _defaultFormatMessage,
       _client =
           client ??
           (HttpClient()
             ..connectionTimeout = connectionTimeout
             ..userAgent = userAgent);

  final Duration timeout;
  final int maxRedirects;
  final NetMessageFormatter _format;
  final HttpClient _client;

  static bool _isSensitiveHeader(String name) {
    final lower = name.toLowerCase();
    return lower == HttpHeaders.authorizationHeader ||
        lower == 'proxy-authorization' ||
        lower == HttpHeaders.cookieHeader;
  }

  @override
  Future<Reply> get(
    String url, {
    Map<String, String> headers = const {},
    int maxBytes = 8 << 20,
    String? etag,
  }) async {
    final Uri initialUri;
    try {
      initialUri = Uri.parse(url);
    } on FormatException {
      // e.g. a server's `Link: <…>; rel="next"` that is no valid address: a FetchError, never a crash
      final shown = url.length > 80 ? '${url.substring(0, 80)}…' : url;
      throw FetchError(_format('{0} cannot be reached: {1}', [shown, 'invalid address']));
    }
    if (initialUri.scheme != 'https') {
      throw FetchError(_format('Only https is fetched: {0}', [initialUri.host]));
    }
    _checkAddress(initialUri, 'invalid address');

    HttpClientRequest? activeRequest;
    StreamSubscription<List<int>>? activeSub;
    var aborted = false;

    void abortActive() {
      aborted = true;
      final sub = activeSub;
      activeSub = null;
      sub?.cancel().ignore();
      try {
        activeRequest?.abort();
      } on Object {
        // already finished or closed
      }
      activeRequest = null;
    }

    Future<Reply> run() async {
      var currentUri = initialUri;
      final activeHeaders = Map<String, String>.from(headers);

      for (var redirects = 0; redirects <= maxRedirects; redirects++) {
        if (aborted) throw TimeoutException('Request aborted');
        final request = await _client.getUrl(currentUri);
        if (aborted) {
          // timed out while connecting: this request is never sent
          request.abort();
          throw TimeoutException('Request aborted');
        }
        activeRequest = request;
        request.followRedirects = false;
        activeHeaders.forEach(request.headers.set);
        if (etag != null && redirects == 0) {
          try {
            request.headers.set(HttpHeaders.ifNoneMatchHeader, etag);
          } on FormatException {
            // a damaged cached ETag only costs a full answer
          }
        }
        final response = await request.close();

        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          // every check before the body is read: a refused redirect never downloads its body
          Never refuse(String message) {
            request.abort();
            throw FetchError(message, status: response.statusCode);
          }

          if (location == null || location.isEmpty) {
            refuse(_format('{0}: redirect without Location header.', [currentUri.host]));
          }
          if (redirects == maxRedirects) {
            refuse(_format('Too many redirects from {0}.', [currentUri.host]));
          }
          Uri? resolved;
          try {
            resolved = currentUri.resolve(location);
          } on FormatException {
            resolved = null;
          }
          if (resolved == null || !_validAddress(resolved)) {
            refuse(_format('{0} cannot be reached: {1}', [currentUri.host, 'invalid redirect address']));
          }
          final nextUri = resolved;
          if (nextUri.scheme != 'https') {
            refuse(_format('Only https is fetched: {0}', [nextUri.host]));
          }
          // a redirect's own body: at most 64 KiB is read, then the connection is dropped
          var drained = 0;
          await for (final chunk in response) {
            drained += chunk.length;
            if (drained > _maxRedirectBody) {
              request.abort();
              break;
            }
          }
          if (nextUri.host.toLowerCase() != currentUri.host.toLowerCase() || nextUri.port != currentUri.port) {
            activeHeaders.removeWhere((k, _) => _isSensitiveHeader(k));
          }
          currentUri = nextUri;
          continue;
        }

        final builder = BytesBuilder(copy: false);
        final done = Completer<void>();
        activeSub = response.listen(
          (chunk) {
            if (builder.length + chunk.length > maxBytes) {
              abortActive();
              if (!done.isCompleted) {
                done.completeError(FetchError(_format('The answer of {0} is too large.', [currentUri.host])));
              }
              return;
            }
            builder.add(chunk);
          },
          onDone: () {
            activeSub = null;
            if (!done.isCompleted) done.complete();
          },
          onError: (Object error, StackTrace stack) {
            activeSub = null;
            if (!done.isCompleted) done.completeError(error, stack);
          },
          cancelOnError: true,
        );
        await done.future;
        activeRequest = null;

        final link = response.headers.value('link') ?? '';
        final next = RegExp(r'<([^>]+)>;\s*rel="next"').firstMatch(link)?[1];
        return Reply(
          response.statusCode,
          utf8.decode(builder.takeBytes(), allowMalformed: true),
          etag: response.headers.value(HttpHeaders.etagHeader),
          next: next,
          contentType: response.headers.contentType?.mimeType ?? '',
        );
      }

      throw FetchError(_format('Too many redirects from {0}.', [initialUri.host]));
    }

    try {
      return await run().timeout(
        timeout,
        onTimeout: () {
          abortActive();
          throw TimeoutException('Request timed out');
        },
      );
    } on FetchError {
      rethrow;
    } on TimeoutException {
      abortActive();
      throw FetchError(_format('{0} did not answer in time.', [initialUri.host]));
    } on SocketException catch (e) {
      throw FetchError(_format('{0} cannot be reached: {1}', [initialUri.host, e.osError?.message ?? e.message]));
    } on TlsException {
      // HandshakeException, CertificateException
      throw FetchError(_format('The secure connection to {0} failed.', [initialUri.host]));
    } on HttpException catch (e) {
      throw FetchError('${initialUri.host}: ${e.message}');
    } on FormatException {
      throw FetchError(_format('{0} cannot be reached: {1}', [initialUri.host, 'invalid address']));
    } on ArgumentError {
      // dart:io refusing an address (no host, bad port) or a header value
      throw FetchError(_format('{0} cannot be reached: {1}', [initialUri.host, 'invalid address']));
    }
  }

  /// A host and a port `dart:io` can connect to (`https://`, `https:///x` and `:99999` are not).
  static bool _validAddress(Uri uri) => uri.host.isNotEmpty && uri.port > 0 && uri.port <= 65535;

  void _checkAddress(Uri uri, String why) {
    if (!_validAddress(uri)) {
      throw FetchError(_format('{0} cannot be reached: {1}', [uri.host.isEmpty ? uri.toString() : uri.host, why]));
    }
  }

  void close() => _client.close(force: true);
}

/// Concurrency limiter: runs at most [limit] async jobs at once.
///
/// Active slots are transferred directly to the next queued waiter in `finally`
/// so a newcomer can never sneak in and exceed [limit] while a waiter is waking up.
final class Gate {
  Gate(this.limit) {
    if (limit <= 0) throw ArgumentError.value(limit, 'limit', 'must be positive');
  }

  final int limit;
  var _running = 0;
  final _waiting = <Completer<void>>[];

  Future<T> run<T>(Future<T> Function() job) async {
    if (_running < limit) {
      _running++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      return await job();
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeAt(0).complete();
      } else {
        _running--;
      }
    }
  }
}

/// Disk cache of HTTP responses keyed by SHA-256 of the URL, stored privately (`0700`/`0600`).
///
/// Auth tokens are never included in the key or stored content.
final class EtagCache {
  EtagCache(this.folder, {this.maxBytes = 32 << 20});

  final String folder;
  final int maxBytes;

  String _file(String url) => p.join(folder, '${sha256.convert(utf8.encode(url))}.json');

  ({String etag, String body, String? next})? read(String url) {
    try {
      final bytes = readOwnFile(_file(url), maxBytes: maxBytes).bytes; // own, one link, not group/other-writable
      if (bytes == null) return null;
      final data = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (data is Map && data['etag'] is String && data['body'] is String) {
        return (etag: data['etag'] as String, body: data['body'] as String, next: data['next'] as String?);
      }
    } on Object {
      // cache miss or unreadable entry
    }
    return null;
  }

  void write(String url, String etag, String body, [String? next]) {
    try {
      // through the pinned private folder (as shared_ai and windows.json)
      final dir = PrivateFolder.open(folder);
      try {
        dir.restrictToOwner();
        dir.replace(p.basename(_file(url)), utf8.encode(jsonEncode({'etag': etag, 'body': body, 'next': next})));
      } finally {
        dir.close();
      }
    } on Object {
      // a cache that cannot be written only costs a full answer next time
    }
  }
}

/// Combines a [Fetcher], an optional [EtagCache], and a concurrency [Gate].
final class Net {
  Net(this.fetcher, {this.cache, int parallel = 6}) : _gate = Gate(parallel);

  final Fetcher fetcher;
  final EtagCache? cache;
  final Gate _gate;

  Future<Reply> get(
    String url, {
    Map<String, String> headers = const {},
    int maxBytes = 8 << 20,
    bool keep = true,
  }) => _gate.run(() async {
    final kept = keep ? cache?.read(url) : null;
    final reply = await fetcher.get(url, headers: headers, maxBytes: maxBytes, etag: kept?.etag);
    if (reply.status == 304 && kept != null) {
      return Reply(
        304,
        kept.body,
        etag: kept.etag,
        next: reply.next ?? kept.next,
        contentType: reply.contentType,
        cached: true,
      );
    }
    if (keep && reply.status == 200 && reply.etag != null) {
      cache?.write(url, reply.etag!, reply.body, reply.next);
    }
    return reply;
  });
}
