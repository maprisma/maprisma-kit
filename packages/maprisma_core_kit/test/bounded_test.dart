import 'dart:io';

import 'package:maprisma_core_kit/process.dart';
import 'package:test/test.dart';

import 'process_fixture.dart';

void main() {
  setUpProcessFixture();
  test('readBoundedText / readBoundedOutput captures bounded stdout and rejects shell injection', () async {
    final out = await readBoundedOutput(Platform.isWindows ? child('print', 'hello; rm -rf /') : ['/bin/echo', 'hello; rm -rf /']);
    expect(out?.trim(), 'hello; rm -rf /');
    expect(await readBoundedText([]), isNull);
    expect(await readBoundedText(['/nonexistent-binary-maprisma']), isNull);
  });

  test('readBoundedBytes enforces maxBytes, timeout, and okCodes', () async {
    // Exceeding maxBytes kills the process and returns null.
    final tooBig = await readBoundedBytes(
      Platform.isWindows ? child('print', 'x' * 200) : ['/bin/sh', '-c', 'head -c 200 /dev/zero'],
      maxBytes: 50,
    );
    expect(tooBig, isNull);

    // Timeout kills the process and returns null.
    final timedOut = await readBoundedBytes(
      Platform.isWindows ? child('sleep') : ['/bin/sleep', '5'],
      timeout: const Duration(milliseconds: 150),
    );
    expect(timedOut, isNull);

    // Non-zero exit code rejected unless in okCodes or okCodes is empty.
    expect(await readBoundedText(Platform.isWindows ? child('print', 'miss', '2') : ['/bin/sh', '-c', 'echo miss; exit 2']), isNull);
    expect(
      (await readBoundedText(
        Platform.isWindows ? child('print', 'miss', '2') : ['/bin/sh', '-c', 'echo miss; exit 2'],
        okCodes: {0, 2},
      ))?.trim(),
      'miss',
    );
    expect(
      (await readBoundedText(
        Platform.isWindows ? child('print', 'any', '7') : ['/bin/sh', '-c', 'echo any; exit 7'],
        okCodes: const {},
      ))?.trim(),
      'any',
    );
  });

  test('runBounded captures combined output and respects timeout / stopWhen / maxBytes', () async {
    final (code, text) = await runBounded(Platform.isWindows ? child('streams') : ['/bin/sh', '-c', 'echo out; echo err >&2; exit 3']);
    expect(code, 3);
    expect(text, contains('out'));
    expect(text, contains('err'));

    final (toCode, _) = await runBounded(
      Platform.isWindows ? child('sleep') : ['/bin/sleep', '5'],
      timeout: const Duration(milliseconds: 150),
    );
    expect(toCode, isNull);

    final (bigCode, _) = await runBounded(
      Platform.isWindows ? child('print', 'x' * 200) : ['/bin/sh', '-c', 'head -c 200 /dev/zero'],
      maxBytes: 32,
    );
    expect(bigCode, isNull);
  });

  test('environment overlays parent environment by default and isolates when includeParentEnvironment is false', () async {
    // With default includeParentEnvironment: true, passing one override keeps PATH intact.
    final inherited = await readBoundedText(
      Platform.isWindows ? child('env', 'MAPRISMA_TEST_VAR', 'PATH') : ['/bin/sh', '-c', 'printf "%s|%s" "\$MAPRISMA_TEST_VAR" "\$PATH"'],
      environment: {'MAPRISMA_TEST_VAR': 'ok'},
    );
    expect(inherited, isNotNull);
    final parts = inherited!.split('|');
    expect(parts[0], 'ok');
    expect(parts[1], isNotEmpty);

    // With includeParentEnvironment: false, parent vars are omitted.
    final isolated = await readBoundedText(
      Platform.isWindows
          ? child('env', 'MAPRISMA_TEST_VAR', 'USERPROFILE')
          : ['/bin/sh', '-c', 'printf "%s|%s" "\$MAPRISMA_TEST_VAR" "\$HOME"'],
      environment: {'MAPRISMA_TEST_VAR': 'only'},
      includeParentEnvironment: false,
    );
    expect(isolated, 'only|');
  });
}
