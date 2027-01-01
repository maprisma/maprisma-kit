part of 'private_files.dart';

// Loaded only on Windows. All mutations use the handle checked below, never a
// second open by name. No FILE_SHARE_DELETE until the operation is finished.
final _kernel = DynamicLibrary.open('kernel32.dll');
final _localAlloc = _kernel.lookupFunction<Pointer<Void> Function(Uint32, IntPtr), Pointer<Void> Function(int, int)>(
  'LocalAlloc',
);
final _localFree = _kernel.lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
  'LocalFree',
);
final _createFile = _kernel
    .lookupFunction<
      IntPtr Function(Pointer<Uint16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr),
      int Function(Pointer<Uint16>, int, int, Pointer<Void>, int, int, int)
    >('CreateFileW');
final _closeHandle = _kernel.lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final _getLastError = _kernel.lookupFunction<Uint32 Function(), int Function()>('GetLastError');
final _getFileType = _kernel.lookupFunction<Uint32 Function(IntPtr), int Function(int)>('GetFileType');
final _fileInfo = _kernel.lookupFunction<Int32 Function(IntPtr, Pointer<Uint32>), int Function(int, Pointer<Uint32>)>(
  'GetFileInformationByHandle',
);
typedef _InfoNative = Int32 Function(IntPtr, Uint32, Pointer<Void>, Uint32);
typedef _InfoDart = int Function(int, int, Pointer<Void>, int);
final _getInfo = _kernel.lookupFunction<_InfoNative, _InfoDart>('GetFileInformationByHandleEx');
final _setInfo = _kernel.lookupFunction<_InfoNative, _InfoDart>('SetFileInformationByHandle');
final _readFile = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)
    >('ReadFile');
final _writeFile = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)
    >('WriteFile');
final _flushFile = _kernel.lookupFunction<Int32 Function(IntPtr), int Function(int)>('FlushFileBuffers');
final _lockFile = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Uint32, Uint32, Uint32, Uint32, Pointer<Void>),
      int Function(int, int, int, int, int, Pointer<Void>)
    >('LockFileEx');
final _unlockFile = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Uint32, Uint32, Uint32, Pointer<Void>),
      int Function(int, int, int, int, Pointer<Void>)
    >('UnlockFileEx');

const _createNew = 1, _openExisting = 3, _openAlways = 4;
const _genericWrite = 0x40000000, _deleteAccess = 0x10000, _appendData = 4;
const _shareRead = 1, _shareWrite = 2, _shareDelete = 4;

Pointer<Void> _winBuffer(int length) {
  final buffer = _localAlloc(0x40, length); // LPTR, zero-initialized
  if (buffer == nullptr) throw StateError('Cannot allocate a file buffer.');
  return buffer;
}

final class _WindowsFile {
  _WindowsFile._(this.path, this.handle);

  final String path;
  final int handle;

  static _WindowsFile open(
    String path,
    int access,
    int creation, {
    int share = _shareRead,
    bool noFollow = true,
    bool inspect = false,
  }) {
    if (path.contains('\x00')) throw ArgumentError('Invalid file path.');
    const openReparsePoint = 0x00200000, backupSemantics = 0x02000000;
    // Append-only access prevents overwriting bytes. Use write-through here
    // because FlushFileBuffers requires a GENERIC_WRITE handle.
    const writeThrough = 0x80000000;
    final flags =
        (noFollow ? openReparsePoint : 0) |
        (inspect ? backupSemantics : 0) |
        (access == _appendData ? writeThrough : 0);
    final name = _winBuffer((path.length + 1) * 2).cast<Uint16>();
    try {
      name.asTypedList(path.length).setAll(0, path.codeUnits);
      final error = _getLastError;
      const readAttributes = 0x80;
      final h = _createFile(name, access | readAttributes, share, nullptr, creation, flags, 0);
      if (h == -1) throw FileSystemException('CreateFileW', path, OSError('Windows error', error()));
      final file = _WindowsFile._(path, h);
      try {
        if (_getFileType(h) != 1) throw FileSystemException('Expected a disk file', path);
        if (!inspect) {
          final info = file.identity();
          if (info.mode & 0xf000 != 0x8000 || info.links != 1) {
            throw FileSystemException('Expected a single-link regular file', path);
          }
        }
        return file;
      } catch (_) {
        file.close();
        rethrow;
      }
    } finally {
      _localFree(name.cast());
    }
  }

  FileIdentity identity() {
    // BY_HANDLE_FILE_INFORMATION is 13 DWORDs. Windows has no POSIX mode or uid.
    final info = _winBuffer(52).cast<Uint32>();
    try {
      if (_fileInfo(handle, info) == 0) throw FileSystemException('Cannot inspect file', path);
      final mode = info[0] & 0x400 != 0 ? 0xa1ff : (info[0] & 0x10 != 0 ? 0x41c0 : 0x8180);
      final size = (info[8] << 32) | info[9];
      final links = info[10];
      // FILE_ID_INFO has a volume serial and a 128-bit file ID. Never
      // truncate an ID that does not fit FileIdentity (e.g. on ReFS).
      final id = info.cast<Uint64>();
      final usable = _getInfo(handle, 18, info.cast(), 24) != 0 && id[2] == 0 && id[1] != 0;
      return (uid: 0, mode: mode, size: size, links: links, inode: usable ? id[1] : 0, device: usable ? id[0] : 0);
    } finally {
      _localFree(info.cast());
    }
  }

  void markDeleted() {
    final flag = _winBuffer(1);
    try {
      flag.cast<Uint8>().value = 1;
      if (_setInfo(handle, 4, flag, 1) == 0) throw FileSystemException('Cannot remove file', path);
    } finally {
      _localFree(flag);
    }
  }

  void write(List<int> bytes, {required bool flush}) {
    final buffer = _winBuffer(4 + min(65536, bytes.length));
    try {
      final count = buffer.cast<Uint32>();
      final data = buffer.cast<Uint8>() + 4;
      for (var offset = 0; offset < bytes.length;) {
        final length = _writeLength(path, offset, min(65536, bytes.length - offset));
        data.asTypedList(length).setRange(0, length, bytes, offset);
        if (debugWriteReturnsZero || _writeFile(handle, data, length, count, nullptr) == 0 || count.value == 0) {
          throw FileSystemException('Cannot write file', path);
        }
        offset += count.value;
      }
      if (flush && _flushFile(handle) == 0) throw FileSystemException('Cannot flush file', path);
    } finally {
      _localFree(buffer);
    }
  }

  void close() => _closeHandle(handle);
}

OwnFileRead _readWindowsFile(String path, int maxBytes) {
  const genericRead = 0x80000000;
  try {
    final file = _WindowsFile.open(path, genericRead, _openExisting);
    try {
      // No write or delete sharing. Bound the total even for a growing file.
      final size = file.identity().size;
      if (size < 0 || size > maxBytes) return (missing: false, bytes: null);
      final result = Uint8List(size);
      final buffer = _winBuffer(4 + min(65536, size));
      try {
        final count = buffer.cast<Uint32>();
        final data = buffer.cast<Uint8>() + 4;
        for (var offset = 0; offset < size;) {
          final length = min(65536, size - offset);
          if (_readFile(file.handle, data, length, count, nullptr) == 0 || count.value == 0) {
            return (missing: false, bytes: null);
          }
          result.setRange(offset, offset + count.value, data.asTypedList(count.value));
          offset += count.value;
        }
        return (missing: false, bytes: result);
      } finally {
        _localFree(buffer);
      }
    } finally {
      file.close();
    }
  } on FileSystemException catch (error) {
    final code = error.osError?.errorCode;
    return (missing: code == 2 || code == 3, bytes: null);
  }
}

FileIdentity _writeWindowsFile(String path, List<int> bytes, {bool append = false}) {
  final file = _WindowsFile.open(
    path,
    append ? _appendData : _genericWrite | _deleteAccess,
    append ? _openAlways : _createNew,
  );
  try {
    file.write(bytes, flush: !append);
    return file.identity();
  } catch (_) {
    if (!append) file.markDeleted();
    rethrow;
  } finally {
    file.close();
  }
}

bool _removeWindowsFile(String path, FileIdentity written) {
  if (written.inode == 0) return false;
  try {
    final file = _WindowsFile.open(path, _deleteAccess, _openExisting);
    try {
      final now = file.identity();
      if (now.device != written.device || now.inode != written.inode) return false;
      file.markDeleted();
      return true;
    } finally {
      file.close();
    }
  } on FileSystemException {
    return false;
  }
}

// Lock byte zero, overlapping dart:io's full-file locks. Async acquisition
// retries contention without blocking the isolate that may own the lock.
final class _WindowsLock {
  _WindowsLock(String path)
    : file = _WindowsFile.open(path, _genericWrite, _openAlways, share: _shareRead | _shareWrite);
  final _WindowsFile file;
  bool locked = false;

  bool acquire({bool wait = false}) {
    final overlapped = _winBuffer(32);
    try {
      final error = _getLastError;
      locked = _lockFile(file.handle, wait ? 2 : 3, 0, 1, 0, overlapped) != 0;
      if (locked) return true;
      final code = error();
      if (!wait && code == 33) return false; // ERROR_LOCK_VIOLATION
      throw FileSystemException('Cannot lock file', file.path, OSError('Windows error', code));
    } finally {
      _localFree(overlapped);
    }
  }

  void close() {
    try {
      if (locked) {
        final overlapped = _winBuffer(32);
        try {
          _unlockFile(file.handle, 0, 1, 0, overlapped);
        } finally {
          _localFree(overlapped);
        }
      }
    } finally {
      file.close();
    }
  }
}
