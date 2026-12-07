/// Strict allowlisted HTTPS networking, streaming binary downloads, rate-limit backoff parsing,
/// `.sha256` sidecar parsing, and constant-time digest comparison for Maprisma self-updates.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';

import '../net/http.dart';

/// Public releases catalog API on Netcup.
const defaultReleasesUrl = 'https://maprisma.com/api/releases.php';

/// Fixed User-Agent sent by the updater (no identifying host or user data).
const updateUserAgent = 'Maprisma-Updater/1';

/// Maximum JSON API response size (1 MiB).
const maxUpdateApiBytes = 1024 * 1024;

/// Maximum `.sha256` sidecar file size (4 KiB).
const maxSha256SidecarBytes = 4 * 1024;

/// Hard upper bound for a downloaded AppImage/tarball binary (512 MiB).
const maxUpdateBinaryBytes = 512 * 1024 * 1024;

/// Maximum redirects allowed for API and binary requests.
const maxUpdateRedirects = 5;

/// Connect timeout (15 s), stall timeout (30 s), and overall download deadline (15 min).
const updateConnectTimeout = Duration(seconds: 15);
const updateStallTimeout = Duration(seconds: 30);
const updateDownloadTimeout = Duration(minutes: 15);
const updateApiTotalTimeout = Duration(seconds: 60);

const _maxRedirectBody = 64 * 1024;

/// Fixed initial HTTPS hosts allowed for update metadata & release downloads.
const updateAllowedHosts = <String>{
  'maprisma.com',
  'api.github.com',
  'github.com',
};

/// Fixed HTTPS hosts allowed as redirect targets (re-checked on every hop).
const updateAllowedRedirectHosts = <String>{
  'maprisma.com',
  'api.github.com',
  'github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
};

/// Fixed HTTPS hosts allowed when opening a release page in the user's browser.
const updateAllowedReleasePageHosts = <String>{
  'github.com',
  'maprisma.com',
};

/// Validates [uri] against the strict HTTPS-only host allowlist.
///
/// Rejects non-HTTPS schemes, empty hosts, userinfo (`user@host`), invalid ports,
/// and any host outside the allowlist.
bool isAllowedUpdateUri(
  Uri uri, {
  bool isRedirect = false,
  Set<String>? extraAllowedHosts,
}) {
  if (uri.scheme != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.host.isEmpty || uri.port <= 0 || uri.port > 65535) return false;
  final host = uri.host.toLowerCase();
  if (extraAllowedHosts != null && extraAllowedHosts.contains(host)) return true;
  final allowed = isRedirect ? updateAllowedRedirectHosts : updateAllowedHosts;
  return allowed.contains(host);
}

/// Validates a release page URL before passing it to `xdg-open`.
bool isAllowedReleasePageUri(Uri uri, {Set<String>? extraAllowedHosts}) {
  if (uri.scheme != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.host.isEmpty || uri.port <= 0 || uri.port > 65535) return false;
  final host = uri.host.toLowerCase();
  if (extraAllowedHosts != null && extraAllowedHosts.contains(host)) return true;
  return updateAllowedReleasePageHosts.contains(host);
}

/// Builds the canonical pinned GitHub release asset download URI:
/// `https://github.com/<repo>/releases/download/v<version>/<assetName>`.
Uri buildPinnedGitHubReleaseAssetUri({
  required String repo,
  required String version,
  required String assetName,
}) => Uri.https('github.com', '/$repo/releases/download/v$version/$assetName');

/// Verifies that [uri] strictly matches
/// `https://github.com/<repo>/releases/download/v<version>/<assetName>`
/// with case-insensitive comparison on `<repo>` only.
///
/// Rejects `maprisma.com`, any other GitHub repository, non-HTTPS schemes,
/// non-default ports, userinfo, query parameters, fragments, or path tricks.
bool isPinnedGitHubReleaseAssetUri(
  Uri uri, {
  required String repo,
  required String version,
  required String assetName,
}) {
  if (uri.scheme != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.host.toLowerCase() != 'github.com') return false;
  if (uri.hasPort && uri.port != 443) return false;
  if (uri.hasQuery || uri.hasFragment) return false;

  final repoParts = repo.split('/');
  if (repoParts.length != 2 || repoParts[0].isEmpty || repoParts[1].isEmpty) return false;
  if (version.isEmpty || version.contains('/') || version.contains('..')) return false;
  if (assetName.isEmpty || assetName.contains('/') || assetName.contains('..') || assetName.contains('\x00')) {
    return false;
  }

  final segs = uri.pathSegments;
  if (segs.length != 6) return false;
  if (segs[0].toLowerCase() != repoParts[0].toLowerCase()) return false;
  if (segs[1].toLowerCase() != repoParts[1].toLowerCase()) return false;
  if (segs[2] != 'releases' || segs[3] != 'download') return false;
  if (segs[4] != 'v$version') return false;
  if (segs[5] != assetName) return false;

  return uri.path == '/${segs.join('/')}';
}

/// Parses `retry-after` or `x-ratelimit-reset` headers from a 403/429 response into a UTC deadline,
/// clamped to at most `now + 24 h` so a far-future header cannot disable checks indefinitely.
DateTime? parseRateLimitBackoff({
  String? retryAfter,
  String? rateLimitReset,
  required DateTime now,
}) {
  final utcNow = now.toUtc();
  final maxDeadline = utcNow.add(const Duration(hours: 24));
  DateTime clampDeadline(DateTime parsed) => parsed.isAfter(maxDeadline) ? maxDeadline : parsed;

  if (retryAfter != null && retryAfter.trim().isNotEmpty) {
    final trimmed = retryAfter.trim();
    final seconds = int.tryParse(trimmed);
    if (seconds != null && seconds > 0) {
      return utcNow.add(Duration(seconds: seconds.clamp(1, 24 * 3600)));
    }
    try {
      final parsed = HttpDate.parse(trimmed).toUtc();
      if (parsed.isAfter(utcNow)) return clampDeadline(parsed);
    } on Object {
      // ignore invalid HTTP-date
    }
  }
  if (rateLimitReset != null && rateLimitReset.trim().isNotEmpty) {
    final epochSeconds = int.tryParse(rateLimitReset.trim());
    if (epochSeconds != null && epochSeconds > 0) {
      final parsed = DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000, isUtc: true);
      if (parsed.isAfter(utcNow)) return clampDeadline(parsed);
    }
  }
  return null;
}

final _sha256LinePattern = RegExp(r'^([0-9a-fA-F]{64})\s+\*?([^\s/]+)$');

/// Parses a `.sha256` sidecar file and returns the lowercase 64-hex digest if and only if:
/// - total content is at most 4 KiB
/// - there is **exactly one** non-empty line
/// - that line matches `<64-hex>  <expectedAssetName>` (or `*<expectedAssetName>`)
///   with no `/` or `..` in the filename.
String? parseSha256Sidecar(String content, String expectedAssetName) {
  if (expectedAssetName.isEmpty ||
      expectedAssetName.contains('/') ||
      expectedAssetName.contains('..') ||
      expectedAssetName.contains('\x00')) {
    return null;
  }
  if (utf8.encode(content).length > maxSha256SidecarBytes) return null;

  final lines = [
    for (final line in content.split(RegExp(r'\r?\n')))
      if (line.trim().isNotEmpty) line.trim(),
  ];
  if (lines.length != 1) return null;

  final match = _sha256LinePattern.firstMatch(lines.single);
  if (match == null) return null;
  final digest = match.group(1)!.toLowerCase();
  final name = match.group(2)!;
  if (name != expectedAssetName) return null;
  return digest;
}

/// Constant-time comparison of two hex digest strings (case-insensitive).
bool constantTimeEqualsHex(String a, String b) {
  final aBytes = utf8.encode(a.trim().toLowerCase());
  final bBytes = utf8.encode(b.trim().toLowerCase());
  if (aBytes.length != bBytes.length || aBytes.isEmpty) return false;
  var diff = 0;
  for (var i = 0; i < aBytes.length; i++) {
    diff |= aBytes[i] ^ bBytes[i];
  }
  return diff == 0;
}

/// [Reply] subclass carrying optional rate-limit backoff headers for 403/429 handling.
final class UpdateReply extends Reply {
  UpdateReply(
    super.status,
    super.body, {
    super.etag,
    super.next,
    super.contentType,
    super.cached,
    this.retryAfter,
    this.rateLimitReset,
  });

  final String? retryAfter;
  final String? rateLimitReset;
}

/// Callback interface for streaming binary downloads (injectable in tests).
typedef BinaryDownloader =
    Future<void> Function(
      Uri url, {
      required int maxBytes,
      required void Function(List<int> chunk) onChunk,
      void Function(int got, int total)? onProgress,
    });

/// Strict HTTPS-only, host-allowlisted HTTP client used by [Updater] for both API JSON
/// requests ([Fetcher]) and streaming binary downloads ([download]).
final class AllowlistedUpdateHttp implements Fetcher {
  AllowlistedUpdateHttp({
    Duration connectTimeout = updateConnectTimeout,
    this.stallTimeout = updateStallTimeout,
    this.downloadTimeout = updateDownloadTimeout,
    this.apiTotalTimeout = updateApiTotalTimeout,
    this.maxRedirects = maxUpdateRedirects,
    String userAgent = updateUserAgent,
    this.extraAllowedHosts,
    HttpClient? client,
  }) : _ownsClient = client == null,
       _client =
           client ??
           (HttpClient()
             ..connectionTimeout = connectTimeout
             ..userAgent = userAgent);

  final Duration stallTimeout;
  final Duration downloadTimeout;
  final Duration apiTotalTimeout;
  final int maxRedirects;
  final Set<String>? extraAllowedHosts;
  final bool _ownsClient;
  final HttpClient _client;

  static bool _isSensitiveHeader(String name) {
    final lower = name.toLowerCase();
    return lower == HttpHeaders.authorizationHeader ||
        lower == 'proxy-authorization' ||
        lower == HttpHeaders.cookieHeader;
  }

  @override
  Future<UpdateReply> get(
    String url, {
    Map<String, String> headers = const {},
    int maxBytes = maxUpdateApiBytes,
    String? etag,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !isAllowedUpdateUri(uri, isRedirect: false, extraAllowedHosts: extraAllowedHosts)) {
      throw FetchError('Disallowed update URL host: ${uri?.host ?? url}');
    }

    final responseAndUri = await _openAllowlisted(
      uri,
      headers: headers,
      etag: etag,
    );
    final response = responseAndUri.response;
    final request = responseAndUri.request;

    final builder = BytesBuilder(copy: false);
    await _consumeBounded(
      response: response,
      request: request,
      maxBytes: maxBytes,
      host: responseAndUri.uri.host,
      totalTimeout: apiTotalTimeout,
      onChunk: builder.add,
    );

    final link = response.headers.value('link') ?? '';
    final next = RegExp(r'<([^>]+)>;\s*rel="next"').firstMatch(link)?[1];
    return UpdateReply(
      response.statusCode,
      utf8.decode(builder.takeBytes(), allowMalformed: true),
      etag: response.headers.value(HttpHeaders.etagHeader),
      next: next,
      contentType: response.headers.contentType?.mimeType ?? '',
      retryAfter: response.headers.value(HttpHeaders.retryAfterHeader),
      rateLimitReset: response.headers.value('x-ratelimit-reset'),
    );
  }

  /// Streams a binary response directly into [onChunk] while enforcing:
  /// - strict HTTPS + host allowlist on initial URL and every redirect (up to [maxRedirects])
  /// - byte cap (`maxBytes`, hard-capped at [maxUpdateBinaryBytes])
  /// - 30 s per-chunk stall timeout.
  Future<void> download(
    Uri url, {
    required int maxBytes,
    required void Function(List<int> chunk) onChunk,
    void Function(int got, int total)? onProgress,
  }) async {
    if (!isAllowedUpdateUri(url, isRedirect: false, extraAllowedHosts: extraAllowedHosts)) {
      throw FetchError('Disallowed download host: ${url.host}');
    }
    final cap = min(maxBytes, maxUpdateBinaryBytes);
    if (cap <= 0) {
      throw FetchError('Invalid download size limit');
    }

    final opened = await _openAllowlisted(url, headers: const {});
    final response = opened.response;
    final request = opened.request;

    if (response.statusCode < 200 || response.statusCode >= 300) {
      request.abort();
      throw FetchError(
        'Download failed with HTTP ${response.statusCode}',
        status: response.statusCode,
      );
    }

    final contentLength = response.contentLength;
    if (contentLength > cap) {
      request.abort();
      throw FetchError('Download exceeds allowed size limit ($contentLength > $cap)');
    }
    final expectedTotal = contentLength > 0 ? contentLength : maxBytes;

    var got = 0;
    await _consumeBounded(
      response: response,
      request: request,
      maxBytes: cap,
      host: opened.uri.host,
      totalTimeout: downloadTimeout,
      onChunk: (chunk) {
        onChunk(chunk);
        got += chunk.length;
        onProgress?.call(got, expectedTotal);
      },
    );
  }

  Future<({HttpClientRequest request, HttpClientResponse response, Uri uri})> _openAllowlisted(
    Uri initialUri, {
    required Map<String, String> headers,
    String? etag,
  }) async {
    var currentUri = initialUri;
    // Strip any auth/cookie headers proactively — updater never sends tokens.
    final activeHeaders = <String, String>{
      for (final e in headers.entries)
        if (!_isSensitiveHeader(e.key)) e.key: e.value,
    };

    try {
      for (var redirects = 0; redirects <= maxRedirects; redirects++) {
        final request = await _client.getUrl(currentUri).timeout(updateConnectTimeout);
        request.followRedirects = false;
        activeHeaders.forEach(request.headers.set);
        request.headers.set(HttpHeaders.userAgentHeader, updateUserAgent);
        if (etag != null && redirects == 0) {
          try {
            request.headers.set(HttpHeaders.ifNoneMatchHeader, etag);
          } on FormatException {
            // ignore corrupted cached ETag
          }
        }
        HttpClientResponse response;
        try {
          response = await request.close().timeout(stallTimeout);
        } on TimeoutException {
          try {
            request.abort();
          } on Object {
            // already aborted
          }
          rethrow;
        }

        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          Never refuse(String message) {
            request.abort();
            throw FetchError(message, status: response.statusCode);
          }

          if (location == null || location.isEmpty) {
            refuse('Redirect without Location header from ${currentUri.host}');
          }
          if (redirects == maxRedirects) {
            refuse('Too many redirects from ${currentUri.host}');
          }

          Uri? resolved;
          try {
            resolved = currentUri.resolve(location);
          } on FormatException {
            resolved = null;
          }
          if (resolved == null ||
              !isAllowedUpdateUri(resolved, isRedirect: true, extraAllowedHosts: extraAllowedHosts)) {
            refuse('Disallowed redirect host: ${resolved?.host ?? location}');
          }

          var drained = 0;
          try {
            await for (final chunk in response.timeout(stallTimeout)) {
              drained += chunk.length;
              if (drained > _maxRedirectBody) {
                request.abort();
                break;
              }
            }
          } on TimeoutException {
            try {
              request.abort();
            } on Object {
              // already aborted
            }
            rethrow;
          }
          currentUri = resolved;
          continue;
        }

        return (request: request, response: response, uri: currentUri);
      }
      throw FetchError('Too many redirects from ${initialUri.host}');
    } on FetchError {
      rethrow;
    } on TimeoutException {
      throw FetchError('${initialUri.host} did not answer in time.');
    } on SocketException catch (e) {
      throw FetchError('${initialUri.host}: ${e.osError?.message ?? e.message}');
    } on TlsException {
      throw FetchError('TLS connection to ${initialUri.host} failed.');
    } on HttpException catch (e) {
      throw FetchError('${initialUri.host}: ${e.message}');
    } on ArgumentError {
      throw FetchError('Invalid URL for ${initialUri.host}');
    }
  }

  Future<void> _consumeBounded({
    required HttpClientResponse response,
    required HttpClientRequest request,
    required int maxBytes,
    required String host,
    Duration? totalTimeout,
    required void Function(List<int> chunk) onChunk,
  }) async {
    var received = 0;
    final done = Completer<void>();
    late StreamSubscription<List<int>> sub;
    Timer? stallTimer;
    Timer? totalTimer;

    void cancelTimers() {
      stallTimer?.cancel();
      totalTimer?.cancel();
    }

    void abortWith(Object error) {
      cancelTimers();
      sub.cancel().ignore();
      try {
        request.abort();
      } on Object {
        // already aborted
      }
      if (!done.isCompleted) done.completeError(error);
    }

    void resetStall() {
      stallTimer?.cancel();
      stallTimer = Timer(stallTimeout, () {
        abortWith(FetchError('Download stalled from $host'));
      });
    }

    if (totalTimeout != null) {
      totalTimer = Timer(totalTimeout, () {
        abortWith(FetchError('Download timed out from $host'));
      });
    }

    sub = response.listen(
      (chunk) {
        resetStall();
        if (received + chunk.length > maxBytes) {
          abortWith(FetchError('Response from $host exceeded $maxBytes bytes'));
          return;
        }
        received += chunk.length;
        try {
          onChunk(chunk);
        } on Object catch (e) {
          abortWith(e);
        }
      },
      onDone: () {
        cancelTimers();
        if (!done.isCompleted) done.complete();
      },
      onError: (Object error, StackTrace stack) {
        cancelTimers();
        if (!done.isCompleted) done.completeError(error, stack);
      },
      cancelOnError: true,
    );
    resetStall();

    await done.future;
  }

  void close() {
    if (_ownsClient) _client.close(force: true);
  }
}
