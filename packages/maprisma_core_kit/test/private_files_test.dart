import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'private_expectations.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('kit-priv-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('createPrivateTempDirectory creates 0700 directory atomically', () {
    final dir = createPrivateTempDirectory(prefix: 'kit-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(dir.existsSync(), isTrue);
    expectPrivateDirectory(dir.path);
    expect(() => createPrivateTempDirectory(prefix: 'bad/prefix'), throwsArgumentError);
  });

  if (Platform.isWindows) {
    test('new and replaced files inherit the same ACL as a sibling in the temporary directory', () {
      final path = p.join(tmp.path, 'data');
      File(p.join(tmp.path, 'control')).writeAsStringSync('control');
      writeNewPrivate(path, [1]);
      void checkAcl() {
        final result = Process.runSync('powershell.exe', [
          '-NoProfile', '-NonInteractive', '-Command',
          r'''
          $ErrorActionPreference = 'Stop'
          $acl = Get-Acl -LiteralPath (Join-Path $env:KIT_DIR data)
          $control = Get-Acl -LiteralPath (Join-Path $env:KIT_DIR control)
          if ($acl.AreAccessRulesProtected -or $acl.Access.Count -eq 0 -or
              $acl.Sddl -ne $control.Sddl) { exit 1 }
          ''',
        ], environment: {'KIT_DIR': tmp.path});
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }
      checkAcl();
      atomicPrivateWriteBytes(path, [2]);
      checkAcl();
    });
  }

  test('readRegularNoFollow refuses symlinks, directories, and oversized files', () {
    final real = File(p.join(tmp.path, 'real.txt'))..writeAsStringSync('secret');
    final link = p.join(tmp.path, 'link.txt');
    Link(link).createSync(real.path);

    expect(readRegularNoFollow(real.path), 'secret');
    expect(readRegularNoFollow(real.path, requireOwner: true), 'secret');
    expect(readRegularNoFollow(link), '');
    expect(readRegularNoFollow(tmp.path), '');
    expect(readRegularNoFollow(real.path, maxBytes: 3), '');
    expect(readRegularNoFollow(p.join(tmp.path, 'missing')), '');
    expect(() => readRegularNoFollow(real.path, maxBytes: -1), throwsArgumentError);
  });

  test('writeNewPrivate creates 0600 file and refuses existing files or symlinks', () {
    final path = p.join(tmp.path, 'secret.json');
    writeNewPrivate(path, utf8.encode('hello'));
    expect(File(path).readAsStringSync(), 'hello');
    expectPrivateFile(path);
    expect(() => writeNewPrivate(path, utf8.encode('overwrite')), throwsA(isA<FileSystemException>()));

    final target = File(p.join(tmp.path, 'target'))..writeAsStringSync('keep');
    final link = p.join(tmp.path, 'sym');
    Link(link).createSync(target.path);
    expect(() => writeNewPrivate(link, utf8.encode('bad')), throwsA(isA<FileSystemException>()));
    expect(target.readAsStringSync(), 'keep');
  });

  test('bounded reads round-trip multi-chunk private writes and distinguish missing files', () {
    final path = p.join(tmp.path, 'large');
    expect(readOwnFile(path).missing, isTrue);
    final bytes = List.generate(131073, (i) => i & 255);
    writeNewPrivate(path, bytes);
    final refused = readOwnFile(path, maxBytes: bytes.length - 1);
    expect(refused.missing, isFalse);
    expect(refused.bytes, isNull);
    expect(readOwnFile(path, maxBytes: bytes.length).bytes, bytes);
    atomicPrivateWriteBytes(path, const []);
    expect(readOwnFile(path, maxBytes: 0).bytes, isEmpty);
  });

  test('atomicPrivateWrite creates 0700 parent and 0600 file, enforces requirePrivateFolder', () {
    final target = p.join(tmp.path, 'private', 'config.json');
    atomicPrivateWrite(target, '{"ok":true}', privateFolder: true);
    expectPrivateDirectory(p.dirname(target));
    expectPrivateFile(target);
    expect(File(target).readAsStringSync(), '{"ok":true}');

    final openDir = Directory(p.join(tmp.path, 'open'))..createSync();
    final unsafe = Platform.isWindows ? p.join(tmp.path, 'linked') : openDir.path;
    if (Platform.isWindows) {
      Link(unsafe).createSync(openDir.path);
    } else {
      chmodPath(openDir.path, 0x1ed);
    }
    expect(
      () => atomicPrivateWrite(p.join(unsafe, 'x'), 'no', privateFolder: true),
      throwsA(isA<FileSystemException>()),
    );
    expect(openDir.listSync(), isEmpty);
  });

  test('StagingFile writes, locks exclusively, publishes atomically, and cleans up exclusive temp on close', () {
    final stagingPath = p.join(tmp.path, 'part');
    final finalPath = p.join(tmp.path, 'done');
    final s = StagingFile(stagingPath, exclusive: true);
    try {
      s.add(utf8.encode('abc'));
      expect(s.size, 3);
      // Advisory non-blocking lock prevents a second open.
      expect(() => StagingFile(stagingPath), throwsStateError);
      expect(() => StagingFile(stagingPath, resume: false), throwsStateError);
      expect(s.size, 3);
      s.publish(finalPath);
    } finally {
      s.close();
    }
    expect(File(finalPath).readAsStringSync(), 'abc');
    expectPrivateFile(finalPath);
    expect(File(stagingPath).existsSync(), isFalse);

    // Closing an unpublished exclusive StagingFile automatically unlinks it.
    final abandoned = p.join(tmp.path, 'abandoned.tmp');
    final s2 = StagingFile(abandoned, exclusive: true);
    s2.add(utf8.encode('partial'));
    expect(File(abandoned).existsSync(), isTrue);
    s2.close();
    expect(File(abandoned).existsSync(), isFalse);
  });

  test('PrivateFolder.writeNew returns the identity; identity, unlink and removeIfSame stay in the pinned folder', () {
    final root = Directory.systemTemp.createTempSync('pf-unlink');
    addTearDown(() => root.deleteSync(recursive: true));
    final box = PrivateFolder.open(p.join(root.path, 'box'));
    addTearDown(box.close);
    final written = box.writeNew('a.pdf', [1, 2, 3]);
    expect(written, isNotNull);
    expect(written!.size, 3);
    expect(written.mode & 0x1ff, 0x180);
    final now = box.identity('a.pdf')!;
    expect((now.inode, now.device), (written.inode, written.device));
    expect(box.identity('missing'), isNull);

    // removeIfSame removes only the very file that was written
    final other = box.writeNew('b.pdf', [4]);
    File(p.join(box.path, 'b.pdf')).deleteSync();
    box.writeNew('b.pdf', [5, 6]); // a different file under the same name
    expect(box.removeIfSame('b.pdf', other), isFalse);
    expect(File(p.join(box.path, 'b.pdf')).existsSync(), isTrue);
    expect(box.removeIfSame('a.pdf', written), isTrue);
    expect(File(p.join(box.path, 'a.pdf')).existsSync(), isFalse);
    expect(box.removeIfSame('a.pdf', written), isFalse); // already gone
    expect(box.removeIfSame('b.pdf', null), isFalse);

    // unlink removes a symlink itself, never its target, and never leaves the folder
    final target = File(p.join(root.path, 'target.txt'))..writeAsStringSync('keep');
    Link(p.join(box.path, 'link')).createSync(target.path);
    box.unlink('link');
    expect(Link(p.join(box.path, 'link')).existsSync(), isFalse);
    expect(target.readAsStringSync(), 'keep');
    expect(() => box.unlink('../target.txt'), throwsArgumentError);
    expect(() => box.unlink('missing'), throwsA(isA<FileSystemException>()));
    Directory(p.join(box.path, 'sub')).createSync();
    expect(() => box.unlink('sub'), throwsA(isA<FileSystemException>()));
    // a regular file only: removeIfSame never removes a directory or a link
    final sub = box.identity('sub');
    expect(box.removeIfSame('sub', sub), isFalse);
    expect(Directory(p.join(box.path, 'sub')).existsSync(), isTrue);
  });

  test('cleanup distinguishes a same-sized replacement from the original', () {
    final box = PrivateFolder.open(p.join(tmp.path, 'box'));
    addTearDown(box.close);
    final original = box.writeNew('out', [1, 2]);
    final replacement = box.writeNew('new', [3, 4]);
    box.rename('new', 'out');
    expect(box.removeIfSame('out', original), isFalse);
    expect(File(p.join(box.path, 'out')).readAsBytesSync(), [3, 4]);
    expect(box.removeIfSame('out', replacement), isTrue);
  });

  test('linked locks reject all callbacks and leave the target intact', () async {
    final target = File(p.join(tmp.path, 'target'))..writeAsStringSync('keep');
    final lock = p.join(tmp.path, 'lock');
    Link(lock).createSync(target.path);
    var calls = 0;
    expect(() => withFileLock(lock, () => ++calls), throwsA(isA<FileSystemException>()));
    await expectLater(withFileLockAsync(lock, () async => ++calls), throwsA(isA<FileSystemException>()));
    await expectLater(tryWithFileLock(lock, () async => ++calls), throwsA(isA<FileSystemException>()));
    expect(calls, 0);
    expect(target.readAsStringSync(), 'keep');
  });

  test('PrivateFolder enforces 0700 creation, rejects symlinks and group/world-writable dirs, supports replace', () {
    final dirPath = p.join(tmp.path, 'box');
    final box = PrivateFolder.open(dirPath);
    addTearDown(box.close);
    expectPrivateDirectory(dirPath);
    expect(box.taken('a.txt'), isFalse);
    box.writeNew('a.txt', utf8.encode('v1'));
    expect(box.taken('a.txt'), isTrue);
    expectPrivateFile(p.join(dirPath, 'a.txt'));

    // replace atomically updates the file and replaces a symlink without following it.
    box.replace('a.txt', utf8.encode('v2'));
    expect(File(p.join(dirPath, 'a.txt')).readAsStringSync(), 'v2');

    final outside = File(p.join(tmp.path, 'outside'))..writeAsStringSync('untouched');
    Link(p.join(dirPath, 'sym.txt')).createSync(outside.path);
    box.replace('sym.txt', utf8.encode('replaced'));
    expect(outside.readAsStringSync(), 'untouched');
    expect(FileSystemEntity.typeSync(p.join(dirPath, 'sym.txt'), followLinks: false), FileSystemEntityType.file);
    expect(File(p.join(dirPath, 'sym.txt')).readAsStringSync(), 'replaced');

    // Short writes and write failure cleanup.
    debugShortWrite = 2;
    addTearDown(() => debugShortWrite = null);
    box.writeNew('short.bin', [1, 2, 3, 4, 5, 6, 7]);
    expect(File(p.join(dirPath, 'short.bin')).readAsBytesSync(), [1, 2, 3, 4, 5, 6, 7]);
    debugShortWrite = null;

    debugFailWriteAfter = 2;
    addTearDown(() => debugFailWriteAfter = null);
    expect(() => box.writeNew('fail.bin', [1, 2, 3, 4]), throwsA(isA<FileSystemException>()));
    expect(box.taken('fail.bin'), isFalse);
    debugFailWriteAfter = null;

    debugWriteReturnsZero = true;
    addTearDown(() => debugWriteReturnsZero = false);
    expect(() => box.writeNew('zero.bin', [1, 2]), throwsA(isA<FileSystemException>()));
    expect(box.taken('zero.bin'), isFalse);
  });

  test('withFileLock rejects async callbacks, and withFileLockAsync / tryWithFileLock hold lock across await', () async {
    final lock = p.join(tmp.path, 'settings.lock');
    final result = withFileLock(lock, () => 42);
    expect(result, 42);
    expectPrivateFile(lock);

    // Passing an async closure to synchronous withFileLock is rejected.
    expect(() => withFileLock(lock, () async => 1), throwsArgumentError);

    // withFileLockAsync holds the lock across await; nested tryWithFileLock sees it busy and returns null.
    final asyncResult = await withFileLockAsync(lock, () async {
      final nested = await tryWithFileLock(lock, () async => 'should-not-run');
      expect(nested, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return 'held';
    });
    expect(asyncResult, 'held');

    // Once released, tryWithFileLock acquires immediately and releases even on exception.
    expect(await tryWithFileLock(lock, () async => 'acquired'), 'acquired');
    await expectLater(
      tryWithFileLock(lock, () async => throw StateError('boom')),
      throwsStateError,
    );
    expect(await tryWithFileLock(lock, () async => 'after-error'), 'after-error');

    final target = File(p.join(tmp.path, 'other'))..writeAsStringSync('x');
    final symLock = p.join(tmp.path, 'sym.lock');
    Link(symLock).createSync(target.path);
    expect(() => withFileLock(symLock, () => 1), throwsA(isA<FileSystemException>()));
  });

  test('executableByUser and whichCommand find executables on PATH and skip empty segments', () {
    final bin = Directory(p.join(tmp.path, 'bin'))..createSync();
    final separator = Platform.isWindows ? ';' : ':';
    final exe = File(p.join(bin.path, Platform.isWindows ? 'mytool.EXE' : 'mytool'))..writeAsStringSync('#!/bin/sh\n');
    chmodPath(exe.path, 0x1ed); // 0755
    final data = File(p.join(bin.path, Platform.isWindows ? 'plain.txt' : 'plain'))..writeAsStringSync('text');
    chmodPath(data.path, 0x1a4); // 0644

    expect(executableByUser(exe.path), isTrue);
    if (!Platform.isWindows) expect(executableByUser(data.path), isFalse);
    expect(whichCommand('mytool', {'PATH': '$separator$separator${bin.path}$separator'}), exe.path);
    expect(whichCommand('plain', {'PATH': bin.path}), isNull);
    expect(whichCommand('missing', {'PATH': bin.path}), isNull);

    // Empty PATH segments must never search the current working directory.
    final cwdExe = File(p.join(Directory.current.path, '.kit_which_probe_$pid'))
      ..writeAsStringSync('#!/bin/sh\n');
    chmodPath(cwdExe.path, 0x1ed);
    addTearDown(() {
      if (cwdExe.existsSync()) cwdExe.deleteSync();
    });
    expect(whichCommand(p.basename(cwdExe.path), {'PATH': '$separator${bin.path}$separator'}), isNull);
    expect(whichCommand(p.basename(cwdExe.path), {'PATH': ''}), isNull);
  });

  test('custom message formatter localizes private_files errors', () {
    final openDir = Directory(p.join(tmp.path, 'open755'))..createSync();
    final unsafe = Platform.isWindows ? p.join(tmp.path, 'linked') : openDir.path;
    if (Platform.isWindows) {
      Link(unsafe).createSync(openDir.path);
    } else {
      chmodPath(openDir.path, 0x1ed);
    }
    expect(
      () => requirePrivateFolder(unsafe, formatMessage: (tpl, _) => 'DE:$tpl'),
      throwsA(isA<FileSystemException>().having((e) => e.message, 'message', startsWith('DE:'))),
    );
  });
}
