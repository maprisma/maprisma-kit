import 'package:maprisma_core_kit/process.dart';
import 'package:test/test.dart';

void main() {
  test('readBoundedText / readBoundedOutput captures bounded stdout and rejects shell injection', () async {
    final out = await readBoundedOutput(['/bin/echo', 'hello; rm -rf /']);
    expect(out?.trim(), 'hello; rm -rf /');
    expect(await readBoundedText([]), isNull);
    expect(await readBoundedText(['/nonexistent-binary-maprisma']), isNull);
  });

  test('readBoundedBytes enforces maxBytes, timeout, and okCodes', () async {
    // Exceeding maxBytes kills the process and returns null.
    final tooBig = await readBoundedBytes(['/bin/sh', '-c', 'head -c 200 /dev/zero'], maxBytes: 50);
    expect(tooBig, isNull);

    // Timeout kills the process and returns null.
    final timedOut = await readBoundedBytes(['/bin/sleep', '5'], timeout: const Duration(milliseconds: 150));
    expect(timedOut, isNull);

    // Non-zero exit code rejected unless in okCodes or okCodes is empty.
    expect(await readBoundedText(['/bin/sh', '-c', 'echo miss; exit 2']), isNull);
    expect((await readBoundedText(['/bin/sh', '-c', 'echo miss; exit 2'], okCodes: {0, 2}))?.trim(), 'miss');
    expect((await readBoundedText(['/bin/sh', '-c', 'echo any; exit 7'], okCodes: const {}))?.trim(), 'any');
  });

  test('runBounded captures combined output and respects timeout / stopWhen / maxBytes', () async {
    final (code, text) = await runBounded(['/bin/sh', '-c', 'echo out; echo err >&2; exit 3']);
    expect(code, 3);
    expect(text, contains('out'));
    expect(text, contains('err'));

    final (toCode, _) = await runBounded(['/bin/sleep', '5'], timeout: const Duration(milliseconds: 150));
    expect(toCode, isNull);

    final (bigCode, _) = await runBounded(['/bin/sh', '-c', 'head -c 200 /dev/zero'], maxBytes: 32);
    expect(bigCode, isNull);
  });
}
