import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:test/test.dart';

/// NTFS inherits the parent's ACL. FileStat.mode on Windows is synthetic.
/// Check native object type and link count here, ACL inheritance separately.
void expectPrivateFile(String path) {
  if (Platform.isWindows) {
    final info = fileIdentity(path)!;
    expect(info.mode & 0xf000, 0x8000, reason: path);
    expect(info.links, 1, reason: path);
  } else {
    expect(FileStat.statSync(path).mode & 0x1ff, 0x180, reason: path);
  }
}

void expectPrivateDirectory(String path) {
  if (Platform.isWindows) {
    expect(fileIdentity(path)!.mode & 0xf000, 0x4000, reason: path);
  } else {
    expect(FileStat.statSync(path).mode & 0x1ff, 0x1c0, reason: path);
  }
}
