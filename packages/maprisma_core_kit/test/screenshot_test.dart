import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_core_kit/screenshot.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('kit-shot-'));
  tearDown(() => folder.deleteSync(recursive: true));

  int mode(String path) => FileStat.statSync(path).mode & 0x1ff;

  test('freeScreenshotName avoids collisions with PNGs, notes, and dangling symlinks', () {
    final handle = PrivateFolder.open(folder.path);
    addTearDown(handle.close);
    final first = freeScreenshotName(handle, '20261110-120000', filePrefix: 'maprisma-demo');
    expect(first, 'maprisma-demo-20261110-120000.png');
    File(p.join(folder.path, first)).writeAsBytesSync([1]);
    expect(
      freeScreenshotName(handle, '20261110-120000', filePrefix: 'maprisma-demo'),
      'maprisma-demo-20261110-120000-2.png',
    );
    File(p.join(folder.path, 'maprisma-demo-20261110-120000-2.txt')).writeAsStringSync('note');
    expect(
      freeScreenshotName(handle, '20261110-120000', filePrefix: 'maprisma-demo'),
      'maprisma-demo-20261110-120000-3.png',
    );
    Link(p.join(folder.path, 'maprisma-demo-20261110-120000-3.png')).createSync(p.join(folder.path, 'gone'));
    expect(
      freeScreenshotName(handle, '20261110-120000', filePrefix: 'maprisma-demo'),
      'maprisma-demo-20261110-120000-4.png',
    );
  });

  test('saveScreenshot and saveScreenshotNote enforce private permissions and limits', () {
    final where = p.join(folder.path, 'Pictures', 'Maprisma Demo');
    final at = DateTime(2026, 11, 10, 12, 0, 0);
    final first = saveScreenshot(where, [0x89, 0x50, 0x4e, 0x47], filePrefix: 'maprisma-demo', at: at);
    expect(p.basename(first), 'maprisma-demo-20261110-120000.png');
    expect(mode(where), 0x1c0);
    expect(mode(first), 0x180);

    expect(saveScreenshotNote(first, '   '), isNull);
    final note = saveScreenshotNote(first, ' Broken layout ')!;
    expect(File(note).readAsStringSync(), 'Broken layout\n');
    expect(mode(note), 0x180);
    expect(() => saveScreenshotNote(first, 'again'), throwsA(isA<FileSystemException>()));

    final second = saveScreenshot(where, [1], filePrefix: 'maprisma-demo', at: at);
    final longNote = saveScreenshotNote(second, 'x' * (screenshotNoteLimit + 20))!;
    expect(File(longNote).readAsStringSync().length, screenshotNoteLimit + 1);
  });

  test('screenshotFolder respects user-dirs.dirs without following symlinks and homeShort shortens HOME', () {
    final home = folder.path;
    expect(screenshotFolder(appName: 'Maprisma Demo', environment: {'HOME': home}), p.join(home, 'Pictures', 'Maprisma Demo'));
    Directory(p.join(home, '.config')).createSync();
    File(p.join(home, '.config', 'user-dirs.dirs')).writeAsStringSync('XDG_PICTURES_DIR="\$HOME/Bilder"\n');
    expect(screenshotFolder(appName: 'Maprisma Demo', environment: {'HOME': home}), p.join(home, 'Bilder', 'Maprisma Demo'));

    final real = File(p.join(home, 'dirs'))..writeAsStringSync('XDG_PICTURES_DIR="\$HOME/Bilder"\n');
    File(p.join(home, '.config', 'user-dirs.dirs')).deleteSync();
    Link(p.join(home, '.config', 'user-dirs.dirs')).createSync(real.path);
    expect(screenshotFolder(appName: 'Maprisma Demo', environment: {'HOME': home}), p.join(home, 'Pictures', 'Maprisma Demo'));

    expect(homeShort('/home/u/Pictures/a.png', {'HOME': '/home/u'}), '~/Pictures/a.png');
    expect(homeShort('/tmp/a.png', {'HOME': '/home/u'}), '/tmp/a.png');
    expect(() => screenshotFolder(appName: '../evil', environment: {'HOME': home}), throwsArgumentError);
  });
}
