import 'dart:async';
import 'dart:io';

import 'package:maprisma_core_kit/errors.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_core_kit/net.dart';
import 'package:test/test.dart';

/// Like the apps' `ServiceError extends StateError` with `code` + `reason`.
final class _ServiceError extends StateError implements MaprismaErrorLike {
  _ServiceError(this.code, [this.reason]) : super('Service operation failed: $code');
  @override
  final String code;
  final String? reason;
  @override
  String? get userMessage => reason;
}

void main() {
  group('describeError', () {
    test('file errors by errno, path shortened to ~', () {
      final home = userHome();
      expect(
        describeError(FileSystemException('open', '$home/x.json', const OSError('No such file or directory', 2))),
        'Not found: ~/x.json',
      );
      expect(describeError(const FileSystemException('open', '/etc/x', OSError('Permission denied', 13))), 'Permission denied: /etc/x');
      expect(describeError(const FileSystemException('open', '/etc/x', OSError('Operation not permitted', 1))), 'Permission denied: /etc/x');
      expect(describeError(const FileSystemException('write', '/a', OSError('No space left on device', 28))), 'The disk is full.');
      expect(describeError(const FileSystemException('write', '/a', OSError('Disk quota exceeded', 122))), 'The disk is full.');
      expect(describeError(const FileSystemException('write', '/m', OSError('Read-only file system', 30))), 'The disk is read-only: /m');
      expect(describeError(const FileSystemException('mkdir', '/b', OSError('File exists', 17))), 'Already exists: /b');
      expect(describeError(const FileSystemException('read', '/c', OSError('Input/output error', 5))), 'File error: Input/output error (/c)');
      expect(describeError(const FileSystemException('Unsafe lock', '/d')), 'File error: Unsafe lock (/d)');
      expect(describeError(const FileSystemException('Broken')), 'File error: Broken');
      // PathNotFoundException is a FileSystemException
      expect(describeError(const PathNotFoundException('/nope', OSError('No such file or directory', 2))), 'Not found: /nope');
    });

    test('process, network, timeout and format errors', () {
      expect(describeError(const ProcessException('hyprctl', [], 'No such file or directory', 2)), 'Program not found: hyprctl');
      expect(describeError(const ProcessException('x', [], 'Permission denied', 13)), 'Could not start x: Permission denied');
      expect(describeError(const SocketException('x', osError: OSError('Connection refused', 111))), 'No connection: Connection refused');
      expect(describeError(const SocketException('Failed host lookup')), 'No connection: Failed host lookup');
      expect(describeError(const HandshakeException('bad cert')), 'Secure connection failed: bad cert');
      expect(describeError(const HttpException('Connection closed')), 'Network error: Connection closed');
      expect(describeError(const OSError('Broken pipe', 32)), 'System error: Broken pipe');
      expect(describeError(const OSError('', 32)), 'System error: 32');
      expect(describeError(TimeoutException('slow')), 'This took too long and was stopped.');
      expect(describeError(const FormatException('Unexpected character')), 'Unreadable data: Unexpected character');
    });

    test('FetchError keeps its own (already readable) message', () {
      expect(describeError(FetchError('GitHub is not reachable.', status: 503)), 'GitHub is not reachable.');
    });

    test('MaprismaError and MaprismaErrorLike', () {
      expect(describeError(const MaprismaError('busy', 'Another update is running.')), 'Another update is running.');
      expect(describeError(const MaprismaError('busy', '  ')), 'Something went wrong (busy).');
      expect(describeError(_ServiceError('not_found', 'No such shortcut.')), 'No such shortcut.');
      expect(describeError(_ServiceError('request_too_large')), 'Something went wrong (request_too_large).');
      expect(describeError(_ServiceError('x'), language: 'de'), 'Etwas ist schiefgelaufen (x).');
      // the type stays what it was
      expect(_ServiceError('x'), isA<StateError>());
      final e = MaprismaError('c', 'm', cause: StateError('inner'), details: {'k': 1});
      expect(e, isA<Exception>());
      expect(e.toString(), 'm');
      expect(const MaprismaError('c', '').toString(), 'MaprismaError(c)');
      expect(e.cause, isA<StateError>());
      expect(e.details, {'k': 1});
    });

    test('anything else: its text without "Exception: "', () {
      expect(describeError(Exception('plain')), 'plain');
      expect(describeError(StateError('odd')), 'Bad state: odd');
      expect(describeError('just a string'), 'just a string');
    });

    test('languages: catalog text, unknown language → English, region codes', () {
      const e = FileSystemException('write', '/a', OSError('No space left on device', 28));
      expect(describeError(e, language: 'de'), 'Der Datenträger ist voll.');
      expect(describeError(e, language: 'fr'), 'Le disque est plein.');
      expect(describeError(e, language: 'es'), 'El disco está lleno.');
      expect(describeError(e, language: 'it'), 'Il disco è pieno.');
      expect(describeError(e, language: 'pt'), 'O disco está cheio.');
      expect(describeError(e, language: 'nl'), 'De schijf is vol.');
      expect(describeError(e, language: 'pl'), 'Dysk jest pełny.');
      expect(describeError(e, language: 'de_DE.UTF-8'), 'Der Datenträger ist voll.');
      expect(describeError(e, language: 'ja'), 'The disk is full.');
      expect(
        describeError(const ProcessException('gsettings', [], 'Permission denied', 13), language: 'de'),
        'gsettings konnte nicht gestartet werden: Permission denied',
      );
    });

    test('fmt overrides the catalog with the English template', () {
      final seen = <(String, List<Object?>)>[];
      String fmt(String t, List<Object?> v) {
        seen.add((t, v));
        return 'APP:$t:${v.join(',')}';
      }

      expect(describeError(const FormatException('x'), language: 'de', fmt: fmt), 'APP:Unreadable data: {0}:x');
      expect(seen.single.$1, 'Unreadable data: {0}');
    });

    test('catalog: 8 languages, every template, same placeholders', () {
      expect(errorCatalog.keys.toSet(), {'en', 'de', 'fr', 'es', 'it', 'pt', 'nl', 'pl'});
      final placeholder = RegExp(r'\{\d+\}');
      for (final MapEntry(key: lang, value: texts) in errorCatalog.entries) {
        expect(texts.keys.toSet(), errorTemplates.toSet(), reason: lang);
        for (final t in errorTemplates) {
          final want = placeholder.allMatches(t).map((m) => m[0]).toSet();
          final got = placeholder.allMatches(texts[t]!).map((m) => m[0]).toSet();
          expect(got, want, reason: '$lang: $t');
          if (lang != 'en') expect(texts[t], isNot(t), reason: '$lang not translated: $t');
        }
      }
    });
  });
}
