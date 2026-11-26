import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../files/private_files.dart';

/// Formats a message template containing `{0}`, `{1}`, ... placeholders.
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
/// response byte cap, deadline per request, and configurable `userAgent`.
final class IoFetcher implements Fetcher {
  IoFetcher({
    this.timeout = const Duration(seconds: 30),
    Duration connectionTimeout = const Duration(seconds: 15),
    String userAgent = 'maprisma',
    this.maxRedirects = 3,
    NetMessageFormatter? formatMessage,
  }) : _format = formatMessage ?? _defaultFormatMessage,
       _client = HttpClient()
         ..connectionTimeout = connectionTimeout
         ..userAgent = userAgent;

  final Duration timeout;
  final int maxRedirects;
  final NetMessageFormatter _format;
  final HttpClient _client;

  @override
  Future<Reply> get(
    String url, {
    Map<String, String> headers = const {},
    int maxBytes = 8 << 20,
    String? etag,
  }) async {
    final initialUri = Uri.parse(url);
    if (initialUri.scheme != 'https') {
      throw FetchError(_format('Only https is fetched: {0}', [initialUri.host]));
    }

    Future<Reply> run() async {
      var currentUri = initialUri;
      var activeHeaders = Map<String, String>.from(headers);

      for (var redirects = 0; redirects <= maxRedirects; redirects++) {
        final request = await _client.getUrl(currentUri);
        request.followRedirects = false;
        activeHeaders.forEach(request.headers.set);
        if (etag != null && redirects == 0) {
          request.headers.set(HttpHeaders.ifNoneMatchHeader, etag);
        }
        final response = await request.close();

        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>();
          if (location == null || location.isEmpty) {
            throw FetchError(_format('{0}: redirect without Location header.', [currentUri.host]), status: response.statusCode);
          }
          if (redirects == maxRedirects) {
            throw FetchError(_format('Too many redirects from {0}.', [currentUri.host]), status: response.statusCode);
          }
          final nextUri = currentUri.resolve(location);
          if (nextUri.scheme != 'https') {
            throw FetchError(_format('Only https is fetched: {0}', [nextUri.host]));
          }
          if (nextUri.host.toLowerCase() != currentUri.host.toLowerCase() || nextUri.port != currentUri.port) {
            activeHeaders.removeWhere(
              (k, _) {
                final lower = k.toLowerCase();
                return lower == HttpHeaders.authorizationHeader || lower == HttpHeaders.cookieHeader;
              },
            );
          }
          currentUri = nextUri;
          continue;
        }

        final chunks = <int>[];
        await for (final chunk in response) {
          chunks.addAll(chunk);
          if (chunks.length > maxBytes) {
            throw FetchError(_format('The answer of {0} is too large.', [currentUri.host]));
          }
        }
        final link = response.headers.value('link') ?? '';
        final next = RegExp(r'<([^>]+)>;\s*rel="next"').firstMatch(link)?[1];
        return Reply(
          response.statusCode,
          utf8.decode(chunks, allowMalformed: true),
          etag: response.headers.value(HttpHeaders.etagHeader),
          next: next,
          contentType: response.headers.contentType?.mimeType ?? '',
        );
      }

      throw FetchError(_format('Too many redirects from {0}.', [initialUri.host]));
    }

    try {
      return await run().timeout(timeout);
    } on FetchError {
      rethrow;
    } on TimeoutException {
      throw FetchError(_format('{0} did not answer in time.', [initialUri.host]));
    } on SocketException catch (e) {
      throw FetchError(_format('{0} cannot be reached: {1}', [initialUri.host, e.osError?.message ?? e.message]));
    } on HandshakeException {
      throw FetchError(_format('The secure connection to {0} failed.', [initialUri.host]));
    } on HttpException catch (e) {
      throw FetchError('${initialUri.host}: ${e.message}');
    }
  }

  void close() => _client.close(force: true);
}

/// Concurrency limiter: runs at most [limit] async jobs at once.
final class Gate {
  Gate(this.limit) {
    if (limit <= 0) throw ArgumentError.value(limit, 'limit', 'must be positive');
  }

  final int limit;
  var _running = 0;
  final _waiting = <Completer<void>>[];

  Future<T> run<T>(Future<T> Function() job) async {
    if (_running >= limit) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    _running++;
    try {
      return await job();
    } finally {
      _running--;
      if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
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
      final data = jsonDecode(readRegularNoFollow(_file(url), maxBytes: maxBytes, requireOwner: true));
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
      atomicPrivateWrite(_file(url), jsonEncode({'etag': etag, 'body': body, 'next': next}), privateFolder: true);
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
  }) =>
      _gate.run(() async {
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
