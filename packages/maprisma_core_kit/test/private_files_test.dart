import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('kit-priv-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  int mode(String path) => FileStat.statSync(path).mode & 0x1ff;

  test('createPrivateTempDirectory creates 0700 directory atomically', () {
    final dir = createPrivateTempDirectory(prefix: 'kit-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(dir.existsSync(), isTrue);
    expect(mode(dir.path), 0x1c0);
    expect(() => createPrivateTempDirectory(prefix: 'bad/prefix'), throwsArgumentError);
  });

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
    expect(mode(path), 0x180);
    expect(() => writeNewPrivate(path, utf8.encode('overwrite')), throwsA(isA<FileSystemException>()));

    final target = File(p.join(tmp.path, 'target'))..writeAsStringSync('keep');
    final link = p.join(tmp.path, 'sym');
    Link(link).createSync(target.path);
    expect(() => writeNewPrivate(link, utf8.encode('bad')), throwsA(isA<FileSystemException>()));
    expect(target.readAsStringSync(), 'keep');
  });

  test('atomicPrivateWrite creates 0700 parent and 0600 file, enforces requirePrivateFolder', () {
    final target = p.join(tmp.path, 'private', 'config.json');
    atomicPrivateWrite(target, '{"ok":true}', privateFolder: true);
    expect(mode(p.dirname(target)), 0x1c0);
    expect(mode(target), 0x180);
    expect(File(target).readAsStringSync(), '{"ok":true}');

    final openDir = Directory(p.join(tmp.path, 'open'))..createSync();
    chmodPath(openDir.path, 0x1ed); // 0755
    expect(
      () => atomicPrivateWrite(p.join(openDir.path, 'x'), 'no', privateFolder: true),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('StagingFile writes, resumes, locks exclusively, and publishes atomically', () {
    final stagingPath = p.join(tmp.path, 'part');
    final finalPath = p.join(tmp.path, 'done');
    final s = StagingFile(stagingPath, exclusive: true);
    try {
      s.add(utf8.encode('abc'));
      expect(s.size, 3);
      // Advisory non-blocking lock prevents a second open.
      expect(() => StagingFile(stagingPath), throwsStateError);
      s.publish(finalPath);
    } finally {
      s.close();
    }
    expect(File(finalPath).readAsStringSync(), 'abc');
    expect(mode(finalPath), 0x180);
    expect(File(stagingPath).existsSync(), isFalse);
  });

  test('PrivateFolder enforces 0700 creation, rejects symlinks and group/world-writable dirs, supports replace', () {
    final dirPath = p.join(tmp.path, 'box');
    final box = PrivateFolder.open(dirPath);
    addTearDown(box.close);
    expect(mode(dirPath), 0x1c0);
    expect(box.taken('a.txt'), isFalse);
    box.writeNew('a.txt', utf8.encode('v1'));
    expect(box.taken('a.txt'), isTrue);
    expect(mode(p.join(dirPath, 'a.txt')), 0x180);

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

  test('withFileLock creates 0600 lock file and refuses symlink lock', () {
    final lock = p.join(tmp.path, 'settings.lock');
    final result = withFileLock(lock, () => 42);
    expect(result, 42);
    expect(mode(lock), 0x180);

    final target = File(p.join(tmp.path, 'other'))..writeAsStringSync('x');
    final symLock = p.join(tmp.path, 'sym.lock');
    Link(symLock).createSync(target.path);
    expect(() => withFileLock(symLock, () => 1), throwsA(isA<FileSystemException>()));
  });

  test('executableByUser and whichCommand find executables on PATH', () {
    final bin = Directory(p.join(tmp.path, 'bin'))..createSync();
    final exe = File(p.join(bin.path, 'mytool'))..writeAsStringSync('#!/bin/sh\n');
    chmodPath(exe.path, 0x1ed); // 0755
    final data = File(p.join(bin.path, 'plain'))..writeAsStringSync('text');
    chmodPath(data.path, 0x1a4); // 0644

    expect(executableByUser(exe.path), isTrue);
    expect(executableByUser(data.path), isFalse);
    expect(whichCommand('mytool', {'PATH': bin.path}), exe.path);
    expect(whichCommand('plain', {'PATH': bin.path}), isNull);
    expect(whichCommand('missing', {'PATH': bin.path}), isNull);
  });
}
