import 'dart:io';

import 'package:test/test.dart';

late String _child;

/// Compile once per suite so deadlines include process startup, without JIT
/// compilation or a command interpreter between the runner and its child.
void setUpProcessFixture() {
  if (!Platform.isWindows) return;
  setUpAll(() async {
    final dir = Directory.systemTemp.createTempSync('kit-child-');
    addTearDown(() => dir.delete(recursive: true));
    _child = '${dir.path}/test child.exe';
    final result = await Process.run(Platform.resolvedExecutable, ['compile', 'exe', 'test/fixtures/process_child.dart', '-o', _child]);
    if (result.exitCode != 0) fail('Cannot compile test child: ${result.stdout} ${result.stderr}');
  });
}

List<String> child(String mode, [String? arg, String? extra]) => [_child, mode, ?arg, ?extra];
