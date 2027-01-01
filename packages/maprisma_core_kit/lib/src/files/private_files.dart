/// Linux private-file primitives backed directly by `dart:ffi` (`libc.so.6`).
///
/// Gives the guarantees `dart:io` cannot express: atomic 0700 folder creation,
/// `O_NOFOLLOW`, `O_EXCL`, `O_NONBLOCK`, `O_CLOEXEC`, `statx` identity checks on
/// opened descriptors, `flock`, and `openat`/`renameat`/`unlinkat` relative to
/// an opened directory descriptor.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

part 'windows_private_files.dart';

const _oRdonly = 0;
const _oWronly = 1;
const _oRdwr = 2;
const _oCreat = 0x40;
const _oExcl = 0x80;
const _oNoctty = 0x100;
const _oAppend = 0x400; // the same on every supported Linux ABI (asm-generic and arm)
const _oNonblock = 0x800;
// O_DIRECTORY / O_NOFOLLOW differ per architecture: arm and arm64 use 0x4000 / 0x8000 (there
// 0x10000 is O_DIRECT and 0x20000 O_LARGEFILE); x86, x86_64 and riscv the asm-generic values.
// Any other Linux ABI is refused in [_Libc] (its other flags may differ too).
const _armAbis = {Abi.linuxArm, Abi.linuxArm64};
const _genericAbis = {Abi.linuxX64, Abi.linuxIA32, Abi.linuxRiscv64, Abi.linuxRiscv32};
final _oDirectory = _armAbis.contains(Abi.current()) ? 0x4000 : 0x10000;
final _oNofollow = _armAbis.contains(Abi.current()) ? 0x8000 : 0x20000;
const _oCloexec = 0x80000;
const _lockEx = 2;
const _lockNb = 4;
const _eAgain = 11; // EAGAIN == EWOULDBLOCK on Linux

var _tempSerial = 0;

/// pid, time and a counter: two writes in the same microsecond never pick the same temp name.
String _tempSuffix() => '$pid.${DateTime.now().microsecondsSinceEpoch}.${_tempSerial++}';

/// Formats a user-facing error template containing `{0}`, `{1}`, ... placeholders.
typedef FileMessageFormatter = String Function(String template, List<Object?> values);

String _defaultFormat(String template, List<Object?> values) =>
    template.replaceAllMapped(RegExp(r'\{(\d+)\}'), (m) {
      final index = int.parse(m[1]!);
      return index < values.length ? '${values[index]}' : m[0]!;
    });

/// Optional global translator/formatter for user-facing error messages thrown by
/// `private_files.dart` (e.g. set `privateFilesMessageFormatter = i18n.trf;` at startup).
FileMessageFormatter? privateFilesMessageFormatter;

String _msg(String template, [List<Object?> values = const [], FileMessageFormatter? override]) =>
    (override ?? privateFilesMessageFormatter ?? _defaultFormat)(template, values);

/// Lazy Linux libc handle so importing this library never fails on non-Linux.
final class _Libc {
  _Libc._() {
    if (!Platform.isLinux) {
      throw UnsupportedError('maprisma_core_kit private file primitives require Linux.');
    }
    if (!_armAbis.contains(Abi.current()) && !_genericAbis.contains(Abi.current())) {
      throw UnsupportedError('maprisma_core_kit private file primitives: unknown open(2) flags on ${Abi.current()}.');
    }
    _lib = DynamicLibrary.open('libc.so.6');
    malloc = _lib.lookupFunction<Pointer<Void> Function(IntPtr), Pointer<Void> Function(int)>('malloc');
    free = _lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('free');
    mkdtemp = _lib
        .lookupFunction<Pointer<Uint8> Function(Pointer<Uint8>), Pointer<Uint8> Function(Pointer<Uint8>)>('mkdtemp');
    // POSIX open(2) and openat(2) are variadic; use VarArgs for ABI correctness across architectures.
    open = _lib.lookupFunction<
      Int32 Function(Pointer<Uint8>, Int32, VarArgs<(Uint32,)>),
      int Function(Pointer<Uint8>, int, int)
    >('open');
    openAt = _lib.lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>, Int32, VarArgs<(Uint32,)>),
      int Function(int, Pointer<Uint8>, int, int)
    >('openat');
    unlinkAt = _lib
        .lookupFunction<Int32 Function(Int32, Pointer<Uint8>, Int32), int Function(int, Pointer<Uint8>, int)>('unlinkat');
    renameAt = _lib.lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>, Int32, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint8>)
    >('renameat');
    read = _lib
        .lookupFunction<IntPtr Function(Int32, Pointer<Uint8>, IntPtr), int Function(int, Pointer<Uint8>, int)>('read');
    write = _lib
        .lookupFunction<IntPtr Function(Int32, Pointer<Uint8>, IntPtr), int Function(int, Pointer<Uint8>, int)>('write');
    close = _lib.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
    fsync = _lib.lookupFunction<Int32 Function(Int32), int Function(int)>('fsync');
    ftruncate = _lib.lookupFunction<Int32 Function(Int32, Int64), int Function(int, int)>('ftruncate');
    fchmod = _lib.lookupFunction<Int32 Function(Int32, Uint32), int Function(int, int)>('fchmod');
    chmod = _lib.lookupFunction<Int32 Function(Pointer<Uint8>, Uint32), int Function(Pointer<Uint8>, int)>('chmod');
    lseek = _lib.lookupFunction<Int64 Function(Int32, Int64, Int32), int Function(int, int, int)>('lseek');
    flock = _lib.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('flock');
    mkdir = _lib.lookupFunction<Int32 Function(Pointer<Uint8>, Uint32), int Function(Pointer<Uint8>, int)>('mkdir');
    access = _lib.lookupFunction<Int32 Function(Pointer<Uint8>, Int32), int Function(Pointer<Uint8>, int)>('access');
    getuid = _lib.lookupFunction<Uint32 Function(), int Function()>('getuid');
    statx = _lib.lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>, Int32, Uint32, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>, int, int, Pointer<Uint8>)
    >('statx');
    errnoLocation = _lib.lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>('__errno_location');
    strerror = _lib.lookupFunction<Pointer<Uint8> Function(Int32), Pointer<Uint8> Function(int)>('strerror');
  }

  static final _Libc instance = _Libc._();

  late final DynamicLibrary _lib;
  late final Pointer<Void> Function(int) malloc;
  late final void Function(Pointer<Void>) free;
  late final Pointer<Uint8> Function(Pointer<Uint8>) mkdtemp;
  late final int Function(Pointer<Uint8>, int, int) open;
  late final int Function(int, Pointer<Uint8>, int, int) openAt;
  late final int Function(int, Pointer<Uint8>, int) unlinkAt;
  late final int Function(int, Pointer<Uint8>, int, Pointer<Uint8>) renameAt;
  late final int Function(int, Pointer<Uint8>, int) read;
  late final int Function(int, Pointer<Uint8>, int) write;
  late final int Function(int) close;
  late final int Function(int) fsync;
  late final int Function(int, int) ftruncate;
  late final int Function(int, int) fchmod;
  late final int Function(Pointer<Uint8>, int) chmod;
  late final int Function(int, int, int) lseek;
  late final int Function(int, int) flock;
  late final int Function(Pointer<Uint8>, int) mkdir;
  late final int Function(Pointer<Uint8>, int) access;
  late final int Function() getuid;
  late final int Function(int, Pointer<Uint8>, int, int, Pointer<Uint8>) statx;
  late final Pointer<Int32> Function() errnoLocation;
  late final Pointer<Uint8> Function(int) strerror;
}

Pointer<Uint8> _allocate(int bytes) {
  final ptr = _Libc.instance.malloc(bytes).cast<Uint8>();
  if (ptr.address == 0) throw StateError(_msg('Cannot allocate a file buffer.'));
  return ptr;
}

Pointer<Uint8> _text(String text) {
  final bytes = utf8.encode(text);
  if (bytes.contains(0)) throw ArgumentError(_msg('Invalid file path.'));
  final ptr = _allocate(bytes.length + 1);
  ptr.asTypedList(bytes.length + 1)
    ..setAll(0, bytes)
    ..[bytes.length] = 0;
  return ptr;
}

/// The last libc error as an [OSError] (with libc's English `strerror` text).
OSError _lastError() {
  final libc = _Libc.instance;
  final code = libc.errnoLocation().value;
  final text = libc.strerror(code);
  var length = 0;
  while (text[length] != 0) {
    length++;
  }
  return OSError(utf8.decode(text.asTypedList(length), allowMalformed: true), code);
}

/// Effective UID of the current process (`getuid(2)` on Linux, `0` elsewhere).
int get fileOwnerUid => Platform.isLinux ? _Libc.instance.getuid() : 0;

/// What [fileIdentity] reports about a file: owner, link count, mode, inode, device, size.
typedef FileIdentity = ({int uid, int links, int mode, int inode, int device, int size});

/// Owner, link count, mode, inode, device and size from Linux `statx(2)`.
/// On Windows, uid and permissions are placeholders, not ACL checks. A zero
/// inode means no representable file identifier is available for cleanup.
///
/// `statx` has a stable ABI layout on every supported Linux architecture.
FileIdentity? fileIdentity(
  String path, {
  int fd = -100,
  bool noFollow = true,
}) {
  if (!Platform.isLinux) {
    if (path.isEmpty || path.contains('\x00')) return null;
    try {
      if (Platform.isWindows) {
        final file = _WindowsFile.open(
          path, 0, _openExisting,
          inspect: true, noFollow: noFollow, share: _shareRead | _shareWrite | _shareDelete,
        );
        try {
          return file.identity();
        } finally {
          file.close();
        }
      }
      final type = FileSystemEntity.typeSync(path, followLinks: !noFollow);
      if (type == FileSystemEntityType.notFound) return null;
      final mode = switch (type) {
        FileSystemEntityType.link => 0xa1ff,
        FileSystemEntityType.directory => 0x41c0,
        FileSystemEntityType.file => 0x8180,
        _ => 0,
      };
      final size = type == FileSystemEntityType.file ? File(path).lengthSync() : 0;
      return (uid: 0, links: 1, mode: mode, inode: 0, device: 0, size: size);
    } on FileSystemException {
      return null;
    }
  }
  final libc = _Libc.instance;
  final name = _text(path);
  final buffer = _allocate(256);
  try {
    final flags = (path.isEmpty ? 0x1000 : 0) | (noFollow ? 0x100 : 0);
    if (libc.statx(fd, name, flags, 0x7ff, buffer) != 0) return null;
    final b = buffer.asTypedList(256).buffer.asByteData();
    return (
      uid: b.getUint32(20, Endian.host),
      links: b.getUint32(16, Endian.host),
      mode: b.getUint16(28, Endian.host),
      inode: b.getUint64(32, Endian.host),
      device: b.getUint32(136, Endian.host) << 32 | b.getUint32(140, Endian.host),
      size: b.getUint64(40, Endian.host),
    );
  } finally {
    libc.free(name.cast());
    libc.free(buffer.cast());
  }
}

/// Lightweight stat stamp (`inode`, `device`, `size`, `mtimeSec`, `mtimeNsec`) for cheap change checks.
typedef FileStatStamp = ({int inode, int device, int size, int mtimeSec, int mtimeNsec});

/// Cheap single-syscall `statx(2)` stamp (`inode`, `device`, `size`, `mtimeSec`, `mtimeNsec`),
/// or `null` when [path] does not exist or cannot be stated.
///
/// Never follows a final symlink when [noFollow] is `true`.
FileStatStamp? fileStatStamp(String path, {bool noFollow = true}) {
  if (path.isEmpty || path.contains('\x00')) return null;
  if (!Platform.isLinux) {
    try {
      final s = FileStat.statSync(path);
      if (s.type == FileSystemEntityType.notFound) return null;
      return (inode: 0, device: 0, size: s.size, mtimeSec: s.modified.microsecondsSinceEpoch, mtimeNsec: 0);
    } on Object {
      return null;
    }
  }
  final libc = _Libc.instance;
  final name = _text(path);
  final buffer = _allocate(256);
  try {
    final flags = noFollow ? 0x100 : 0;
    if (libc.statx(-100, name, flags, 0x7ff, buffer) != 0) return null;
    final b = buffer.asTypedList(256).buffer.asByteData();
    return (
      inode: b.getUint64(32, Endian.host),
      device: b.getUint32(136, Endian.host) << 32 | b.getUint32(140, Endian.host),
      size: b.getUint64(40, Endian.host),
      mtimeSec: b.getInt64(112, Endian.host),
      mtimeNsec: b.getUint32(120, Endian.host),
    );
  } finally {
    libc.free(name.cast());
    libc.free(buffer.cast());
  }
}

/// Whether [path] is executable by the current user (`access(path, X_OK) == 0`).
bool executableByUser(String path) {
  if (path.isEmpty || path.contains('\x00')) return false;
  if (!Platform.isLinux) {
    return FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound && !FileSystemEntity.isDirectorySync(path);
  }
  final libc = _Libc.instance;
  final name = _text(path);
  try {
    return libc.access(name, 1) == 0;
  } finally {
    libc.free(name.cast());
  }
}

/// `chmod(2)` on [path] with permission bits [mode] (e.g. `0x1c0` for `0700`).
bool chmodPath(String path, int mode) {
  if (path.isEmpty || path.contains('\x00')) return false;
  if (!Platform.isLinux) return true;
  final libc = _Libc.instance;
  final name = _text(path);
  try {
    return libc.chmod(name, mode) == 0;
  } finally {
    libc.free(name.cast());
  }
}

/// Finds the first executable, non-directory [program] on `PATH` (like `shutil.which`).
///
/// Empty `PATH` segments are skipped and never treated as the current working directory.
String? whichCommand(String program, [Map<String, String>? environment]) {
  if (program.isEmpty || program.contains('\x00')) return null;
  if (program.contains('/') || (Platform.isWindows && program.contains(r'\'))) {
    return executableByUser(program) && !FileSystemEntity.isDirectorySync(program) ? program : null;
  }
  final env = environment ?? Platform.environment;
  final sep = Platform.isWindows ? ';' : ':';
  final path = env['PATH'] ?? (Platform.isWindows ? '' : '/bin:/usr/bin');
  final List<String> exts;
  if (Platform.isWindows) {
    final pathext = (env['PATHEXT'] ?? '.COM;.EXE;.BAT;.CMD')
        .split(';')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .map((e) => e.startsWith('.') ? e : '.$e')
        .toList();
    final lower = program.toLowerCase();
    final hasKnownExt = pathext.any((e) => lower.endsWith(e.toLowerCase()));
    exts = hasKnownExt ? ['', ...pathext] : [...pathext, ''];
  } else {
    exts = const [''];
  }
  for (final rawDir in path.split(sep)) {
    final dir = Platform.isWindows ? rawDir.trim().replaceAll('"', '') : rawDir;
    if (dir.isEmpty) continue;
    for (final ext in exts) {
      final candidate = Platform.isWindows ? '$dir\\$program$ext' : '$dir/$program$ext';
      if (FileSystemEntity.typeSync(candidate) != FileSystemEntityType.notFound &&
          !FileSystemEntity.isDirectorySync(candidate) &&
          executableByUser(candidate)) {
        return candidate;
      }
    }
  }
  return null;
}

/// Opens or creates a lock file: never through a symlink, never waiting on a FIFO
/// (`O_NONBLOCK`), and only a regular file of this account with one hard link is kept (then `0600`).
int _openLockAt(int dirFd, String name, String where, {FileMessageFormatter? formatMessage}) {
  final libc = _Libc.instance;
  final cName = _text(name);
  int fd;
  OSError? error;
  try {
    fd = libc.openAt(dirFd, cName, _oWronly | _oCreat | _oNofollow | _oCloexec | _oNonblock | _oNoctty, 0x180);
    if (fd < 0) error = _lastError(); // before free can change errno
  } finally {
    libc.free(cName.cast());
  }
  if (fd < 0) throw FileSystemException(_msg('Could not open the lock', const [], formatMessage), where, error);
  final info = fileIdentity('', fd: fd);
  if (info == null ||
      info.mode & 0xf000 != 0x8000 ||
      info.uid != fileOwnerUid ||
      info.links != 1 ||
      libc.fchmod(fd, 0x180) != 0) {
    libc.close(fd);
    throw FileSystemException(_msg('Unsafe lock', const [], formatMessage), where);
  }
  return fd;
}

int _openLockFd(String lockPath, {FileMessageFormatter? formatMessage}) =>
    _openLockAt(-100, lockPath, lockPath, formatMessage: formatMessage);

/// Synchronously runs [body] while holding an exclusive `flock(LOCK_EX)` on [lockPath].
///
/// Throws [ArgumentError] if [body] returns a [Future] (use [withFileLockAsync] or
/// [tryWithFileLock] for async critical sections so the lock is not released early).
T withFileLock<T>(String lockPath, T Function() body, {FileMessageFormatter? formatMessage}) {
  if (Platform.isWindows) {
    final lock = _WindowsLock(lockPath);
    try {
      lock.acquire(wait: true);
      final result = body();
      if (result is Future) throw ArgumentError('withFileLock requires a synchronous callback.');
      return result;
    } finally {
      lock.close();
    }
  }
  if (!Platform.isLinux) {
    final raf = File(lockPath).openSync(mode: FileMode.write);
    try {
      raf.lockSync(FileLock.blockingExclusive);
      final result = body();
      if (result is Future) {
        throw ArgumentError('withFileLock requires a synchronous callback; use withFileLockAsync or tryWithFileLock.');
      }
      return result;
    } finally {
      try {
        raf.unlockSync();
      } on FileSystemException {
        // already unlocked or closed
      }
      raf.closeSync();
    }
  }
  final libc = _Libc.instance;
  final fd = _openLockFd(lockPath, formatMessage: formatMessage);
  try {
    if (libc.flock(fd, _lockEx) != 0) {
      throw FileSystemException(_msg('Could not lock', const [], formatMessage), lockPath, _lastError());
    }
    final result = body();
    if (result is Future) {
      throw ArgumentError('withFileLock requires a synchronous callback; use withFileLockAsync or tryWithFileLock.');
    }
    return result;
  } finally {
    libc.close(fd);
  }
}

/// Asynchronously runs [action] while holding an exclusive `flock(LOCK_EX)` on [lockPath],
/// releasing and closing the descriptor in `finally` after [action] completes.
Future<T> withFileLockAsync<T>(
  String lockPath,
  Future<T> Function() action, {
  FileMessageFormatter? formatMessage,
}) async {
  if (Platform.isWindows) {
    final lock = _WindowsLock(lockPath);
    try {
      while (!lock.acquire()) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return await action();
    } finally {
      lock.close();
    }
  }
  if (!Platform.isLinux) {
    final raf = File(lockPath).openSync(mode: FileMode.write);
    try {
      await raf.lock(FileLock.blockingExclusive);
      return await action();
    } finally {
      try {
        await raf.unlock();
      } on FileSystemException {
        // already unlocked or closed
      }
      await raf.close();
    }
  }
  final libc = _Libc.instance;
  final fd = _openLockFd(lockPath, formatMessage: formatMessage);
  try {
    if (libc.flock(fd, _lockEx) != 0) {
      throw FileSystemException(_msg('Could not lock', const [], formatMessage), lockPath, _lastError());
    }
    return await action();
  } finally {
    libc.close(fd);
  }
}

/// Non-blocking exclusive file lock (`flock(LOCK_EX | LOCK_NB)`): returns `null` immediately
/// when [lockPath] is already locked by another handle/process; otherwise holds the lock
/// across `await action()` and releases it in `finally`.
Future<T?> tryWithFileLock<T>(
  String lockPath,
  Future<T> Function() action, {
  FileMessageFormatter? formatMessage,
}) async {
  if (Platform.isWindows) {
    final lock = _WindowsLock(lockPath);
    try {
      if (!lock.acquire()) return null;
      return await action();
    } finally {
      lock.close();
    }
  }
  if (!Platform.isLinux) {
    final raf = File(lockPath).openSync(mode: FileMode.write);
    var locked = false;
    try {
      try {
        await raf.lock(FileLock.exclusive);
        locked = true;
      } on FileSystemException {
        return null;
      }
      return await action();
    } finally {
      if (locked) {
        try {
          await raf.unlock();
        } on FileSystemException {
          // already unlocked or closed
        }
      }
      await raf.close();
    }
  }
  final libc = _Libc.instance;
  final fd = _openLockFd(lockPath, formatMessage: formatMessage);
  try {
    if (libc.flock(fd, _lockEx | _lockNb) != 0) {
      final err = _lastError();
      if (err.errorCode == _eAgain) return null;
      throw FileSystemException(_msg('Could not lock', const [], formatMessage), lockPath, err);
    }
    return await action();
  } finally {
    libc.close(fd);
  }
}

/// Whether [path] is a single-linked regular file owned by the current user (without following symlinks).
bool ownRegularFile(String path) {
  final s = fileIdentity(path);
  return s != null && s.uid == fileOwnerUid && s.links == 1 && s.mode & 0xf000 == 0x8000;
}

/// Whether [path] is a directory owned by the current user and not group/other writable.
bool ownFolder(String path) {
  final s = fileIdentity(path, noFollow: false);
  return s != null && s.uid == fileOwnerUid && s.mode & 0xf000 == 0x4000 && s.mode & 0x12 == 0;
}

/// Requires a real directory, rejecting a final symlink. Linux also checks
/// ownership and mode 0700. Windows relies on the parent ACL.
void requirePrivateFolder(String path, {FileMessageFormatter? formatMessage}) {
  if (!Platform.isLinux) {
    if (FileSystemEntity.typeSync(_trimTrailingSlashes(path), followLinks: false) != FileSystemEntityType.directory) {
      throw FileSystemException(_msg('Expected own private 0700 folder', const [], formatMessage), path);
    }
    return;
  }
  final s = fileIdentity(_trimTrailingSlashes(path));
  if (s == null || s.uid != fileOwnerUid || s.mode & 0xf000 != 0x4000 || s.mode & 0xfff != 0x1c0) {
    throw FileSystemException(_msg('Expected own private 0700 folder', const [], formatMessage), path);
  }
}

/// Creates an empty private temporary directory with mode `0700` set atomically by `mkdtemp(3)`.
Directory createPrivateTempDirectory({String prefix = 'maprisma-', FileMessageFormatter? formatMessage}) {
  if (prefix.contains('/') || prefix.contains('\u0000')) {
    throw ArgumentError(_msg('Invalid temporary folder prefix.', const [], formatMessage));
  }
  if (!Platform.isLinux) {
    return Directory.systemTemp.createTempSync(prefix);
  }
  final libc = _Libc.instance;
  final template = '${Directory.systemTemp.path}/${prefix}XXXXXX';
  final ptr = _text(template);
  try {
    if (libc.mkdtemp(ptr).address == 0) {
      throw FileSystemException(
        _msg('Cannot create a private temporary folder.', const [], formatMessage),
        template,
        _lastError(),
      );
    }
    return Directory(utf8.decode(ptr.asTypedList(utf8.encode(template).length)));
  } finally {
    libc.free(ptr.cast());
  }
}

/// Bounded, non-blocking read of a regular file as raw bytes; returns `null` when
/// missing, not a regular file, oversized, or failing ownership checks.
///
/// Opens with `O_RDONLY|O_NONBLOCK|O_NOCTTY|O_CLOEXEC` (plus `O_NOFOLLOW` when
/// [follow] is `false`) so a FIFO cannot block and verifies type/owner/size on
/// the opened descriptor.
Uint8List? readRegularBytes(
  String path, {
  int maxBytes = 512 * 1024,
  bool follow = false,
  bool requireOwner = false,
}) {
  if (maxBytes < 0) throw ArgumentError(_msg('Invalid file size limit.'));
  if (!Platform.isLinux) {
    if (path.isEmpty || path.contains('\x00')) return null;
    try {
      if (FileSystemEntity.typeSync(path, followLinks: follow) != FileSystemEntityType.file) {
        return null;
      }
      final f = File(path);
      if (f.lengthSync() > maxBytes) return null;
      return f.readAsBytesSync();
    } on FileSystemException {
      return null;
    }
  }
  try {
    if (!follow && FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) {
      return null;
    }
    final libc = _Libc.instance;
    final name = _text(path);
    int fd;
    try {
      fd = libc.open(name, _oRdonly | _oNonblock | _oNoctty | _oCloexec | (follow ? 0 : _oNofollow), 0);
    } finally {
      libc.free(name.cast());
    }
    if (fd < 0) return null;
    final chunkSize = min(maxBytes + 1, 65536);
    final buffer = _allocate(chunkSize);
    try {
      final identity = fileIdentity('', fd: fd);
      if (identity == null ||
          identity.mode & 0xf000 != 0x8000 ||
          identity.size > maxBytes ||
          (requireOwner && (identity.uid != fileOwnerUid || identity.links != 1))) {
        return null;
      }
      final bytes = BytesBuilder(copy: false);
      while (bytes.length <= maxBytes) {
        final want = min(maxBytes + 1 - bytes.length, chunkSize);
        final count = libc.read(fd, buffer, want);
        if (count < 0) return null;
        if (count == 0) break;
        bytes.add(Uint8List.fromList(buffer.asTypedList(count)));
      }
      return bytes.length > maxBytes ? null : bytes.takeBytes();
    } finally {
      libc.close(fd);
      libc.free(buffer.cast());
    }
  } on Object {
    return null;
  }
}

/// What [readOwnFile] (and [PrivateFolder.readOwn]) found: [missing] only when there is no
/// such file (`ENOENT`); otherwise [bytes], or `null` when the file cannot be read or is refused.
typedef OwnFileRead = ({bool missing, Uint8List? bytes});

const _eNoent = 2;

/// Bounded read of [name] relative to the folder descriptor [dirFd] (`AT_FDCWD` for a path)
/// that trusts only a file of this account. See [readOwnFile].
OwnFileRead _readOwnAt(int dirFd, String name, int maxBytes) {
  if (maxBytes < 0) throw ArgumentError(_msg('Invalid file size limit.'));
  if (name.isEmpty || name.contains('\x00')) return (missing: false, bytes: null);
  final libc = _Libc.instance;
  final cName = _text(name);
  int fd;
  int error;
  try {
    fd = libc.openAt(dirFd, cName, _oRdonly | _oNonblock | _oNoctty | _oCloexec | _oNofollow, 0);
    error = fd < 0 ? libc.errnoLocation().value : 0;
  } finally {
    libc.free(cName.cast());
  }
  if (fd < 0) return (missing: error == _eNoent, bytes: null);
  final chunkSize = min(maxBytes + 1, 65536);
  final buffer = _allocate(chunkSize);
  try {
    final identity = fileIdentity('', fd: fd);
    if (identity == null ||
        identity.mode & 0xf000 != 0x8000 ||
        identity.uid != fileOwnerUid ||
        identity.links != 1 ||
        identity.mode & 0x12 != 0 ||
        identity.size > maxBytes) {
      return (missing: false, bytes: null);
    }
    final bytes = BytesBuilder(copy: false);
    while (bytes.length <= maxBytes) {
      final count = libc.read(fd, buffer, min(maxBytes + 1 - bytes.length, chunkSize));
      if (count < 0) return (missing: false, bytes: null);
      if (count == 0) break;
      bytes.add(Uint8List.fromList(buffer.asTypedList(count)));
    }
    return (missing: false, bytes: bytes.length > maxBytes ? null : bytes.takeBytes());
  } finally {
    libc.close(fd);
    libc.free(buffer.cast());
  }
}

/// Bounded read of a file only this account controls: opened with
/// `O_NOFOLLOW|O_NONBLOCK|O_NOCTTY|O_CLOEXEC` (a final symlink or a FIFO is never followed or
/// waited on), then on the descriptor: a regular file owned by this account, one hard link, not
/// writable by group or others, at most [maxBytes]. `missing` is `true` only when `open` fails
/// with `ENOENT`; an unsearchable folder, a NUL in [path] or any refused file give `bytes: null`.
OwnFileRead readOwnFile(String path, {int maxBytes = 512 * 1024}) {
  if (!Platform.isLinux) {
    if (maxBytes < 0) throw ArgumentError(_msg('Invalid file size limit.'));
    if (path.isEmpty || path.contains('\x00')) return (missing: false, bytes: null);
    if (Platform.isWindows) return _readWindowsFile(path, maxBytes);
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return (missing: true, bytes: null);
    if (type != FileSystemEntityType.file) return (missing: false, bytes: null);
    try {
      final f = File(path);
      if (f.lengthSync() > maxBytes) return (missing: false, bytes: null);
      return (missing: false, bytes: f.readAsBytesSync());
    } on FileSystemException {
      return (missing: false, bytes: null);
    }
  }
  return _readOwnAt(-100, path, maxBytes);
}

/// Bounded configuration read without following a final symlink. `O_NONBLOCK`
/// also prevents a replaced FIFO from blocking the isolate. Returns `''` when
/// the file is missing, not a regular file, fails ownership checks, or exceeds [maxBytes].
String readRegularNoFollow(String path, {int maxBytes = 512 * 1024, bool requireOwner = false}) {
  final bytes = readRegularBytes(path, maxBytes: maxBytes, follow: false, requireOwner: requireOwner);
  return bytes == null ? '' : utf8.decode(bytes, allowMalformed: true);
}

/// Own regular `O_NOFOLLOW` descriptor; an exclusive non-blocking advisory lock
/// survives until [close].
///
/// When [exclusive] is `true`, closing without [publish] automatically unlinks
/// the temporary file so failed writes never leave orphaned staging files behind.
class StagingFile {
  StagingFile(
    this.path, {
    bool resume = true,
    bool exclusive = false,
    int mode = 0x180,
    FileMessageFormatter? formatMessage,
  }) : _exclusive = exclusive,
       _format = formatMessage {
    if (!Platform.isLinux) {
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        if (exclusive || type != FileSystemEntityType.file) {
          throw FileSystemException(_msg('Cannot open staging file', const [], _format), path);
        }
      } else {
        _created = true;
      }
      _raf = File(path).openSync(mode: FileMode.append);
      try {
        _raf!.lockSync(FileLock.exclusive);
      } on FileSystemException {
        close();
        throw StateError(_msg('{0} is locked by another process', [File(path).uri.pathSegments.last], _format));
      }
      if (!resume) {
        try {
          truncate();
        } catch (_) {
          close();
          rethrow;
        }
      }
      inode = 0;
      device = 0;
      return;
    }
    final libc = _Libc.instance;
    final name = _text(path);
    OSError? error;
    try {
      fd = libc.open(name, _oRdwr | _oNofollow | _oCloexec | _oNonblock | _oCreat | _oExcl, mode);
      if (fd >= 0) {
        _created = true;
      } else if (!exclusive) {
        fd = libc.open(name, _oRdwr | _oNofollow | _oCloexec | _oNonblock, mode);
      }
      if (fd < 0) error = _lastError(); // before free can change errno
    } finally {
      libc.free(name.cast());
    }
    if (fd < 0) throw FileSystemException(_msg('Cannot open staging file', const [], _format), path, error);
    final info = fileIdentity('', fd: fd);
    if (info == null || info.uid != fileOwnerUid || info.links != 1 || info.mode & 0xf000 != 0x8000) {
      close();
      throw FileSystemException(
        _msg("{0} is not this account's own regular file; remove it and try again", [
          File(path).uri.pathSegments.last,
        ], _format),
        path,
      );
    }
    if (libc.fchmod(fd, info.mode & mode & 0x1ff) != 0) {
      final err = _lastError();
      close();
      throw FileSystemException(_msg('Cannot set private file permissions', const [], _format), path, err);
    }
    inode = info.inode;
    device = info.device;
    if (libc.flock(fd, _lockEx | _lockNb) != 0) {
      close();
      throw StateError(_msg('{0} is locked by another process', [File(path).uri.pathSegments.last], _format));
    }
    if (!resume) {
      try {
        truncate();
      } catch (_) {
        close();
        rethrow;
      }
    }
  }

  final String path;
  final bool _exclusive;
  final FileMessageFormatter? _format;
  int fd = -1;
  late int inode;
  late int device;
  RandomAccessFile? _raf;
  bool _created = false;
  bool _published = false;

  int get size => _raf != null ? _raf!.lengthSync() : fileIdentity('', fd: fd)!.size;

  void truncate() {
    if (_raf != null) {
      _raf!.truncateSync(0);
      _raf!.setPositionSync(0);
      return;
    }
    if (_Libc.instance.ftruncate(fd, 0) != 0) {
      throw FileSystemException(_msg('Cannot empty staging file', const [], _format), path, _lastError());
    }
  }

  void add(List<int> bytes) {
    if (bytes.isEmpty) return;
    if (_raf != null) {
      _raf!.writeFromSync(bytes);
      return;
    }
    final libc = _Libc.instance;
    final buffer = _allocate(bytes.length);
    try {
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      var offset = 0;
      while (offset < bytes.length) {
        final n = libc.write(fd, buffer + offset, bytes.length - offset);
        if (n <= 0) {
          throw FileSystemException(_msg('Cannot write staging file', const [], _format), path, _lastError());
        }
        offset += n;
      }
    } finally {
      libc.free(buffer.cast());
    }
  }

  void seekEnd() {
    if (_raf != null) {
      _raf!.setPositionSync(_raf!.lengthSync());
      return;
    }
    if (_Libc.instance.lseek(fd, 0, 2) < 0) {
      throw FileSystemException(_msg('Cannot resume staging file', const [], _format), path, _lastError());
    }
  }

  void publish(String target) {
    if (_raf != null) {
      _raf!.flushSync();
      try {
        _raf!.unlockSync();
      } on FileSystemException {
        // ignore
      }
      _raf!.closeSync();
      _raf = null;
      File(path).renameSync(target);
      _published = true;
      return;
    }
    final now = fileIdentity(path);
    if (_Libc.instance.fsync(fd) != 0 || now?.inode != inode || now?.device != device) {
      throw StateError(_msg('{0} was replaced while writing; nothing was kept', [path], _format));
    }
    File(path).renameSync(target);
    _published = true;
  }

  void close() {
    if (_raf != null) {
      try {
        _raf!.unlockSync();
      } on FileSystemException {
        // ignore
      }
      _raf!.closeSync();
      _raf = null;
    }
    if (fd >= 0) {
      _Libc.instance.close(fd);
      fd = -1;
    }
    if (_created && _exclusive && !_published) {
      try {
        File(path).deleteSync();
      } on FileSystemException {
        // already removed
      }
    }
  }
}

/// Exclusive `O_NOFOLLOW` temporary file (`0600` before the first byte), fsynced, then atomically renamed.
void atomicPrivateWriteBytes(
  String path,
  List<int> bytes, {
  bool privateFolder = false,
  FileMessageFormatter? formatMessage,
}) {
  final dir = Directory(File(path).parent.path);
  if (!dir.existsSync()) {
    makePrivateFolder(dir.path);
  }
  if (privateFolder) requirePrivateFolder(dir.path, formatMessage: formatMessage);
  if (!Platform.isLinux) {
    final sep = Platform.pathSeparator;
    final name = File(path).uri.pathSegments.last;
    final temp = '${dir.path}$sep.$name.${_tempSuffix()}';
    final tmpFile = File(temp);
    if (Platform.isWindows) {
      final written = _writeWindowsFile(temp, bytes);
      try {
        tmpFile.renameSync(path);
      } on FileSystemException {
        _removeWindowsFile(temp, written);
        rethrow;
      }
      return;
    }
    try {
      tmpFile.writeAsBytesSync(bytes, flush: true);
      tmpFile.renameSync(path);
    } finally {
      if (tmpFile.existsSync()) {
        try {
          tmpFile.deleteSync();
        } on FileSystemException {
          // already renamed
        }
      }
    }
    return;
  }
  final temp = '${dir.path}/.${File(path).uri.pathSegments.last}.${_tempSuffix()}';
  final output = StagingFile(temp, exclusive: true, formatMessage: formatMessage);
  try {
    output.add(bytes);
    output.publish(path);
  } finally {
    output.close();
  }
}

/// Exclusive `O_NOFOLLOW` temporary UTF-8 file (`0600` before the first byte), fsynced, then atomically renamed.
void atomicPrivateWrite(
  String path,
  String text, {
  bool privateFolder = false,
  FileMessageFormatter? formatMessage,
}) => atomicPrivateWriteBytes(path, utf8.encode(text), privateFolder: privateFolder, formatMessage: formatMessage);

/// Creates a new file only its owner can read (`0600` from the first byte): never
/// through a symlink (`O_NOFOLLOW`) and never over an existing file (`O_EXCL`).
/// Synced on success; unlinked on write failure so nothing half-written remains.
void writeNewPrivate(String path, List<int> bytes) {
  if (Platform.isWindows) {
    _writeWindowsFile(path, bytes);
    return;
  }
  if (!Platform.isLinux) {
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound) {
      throw FileSystemException('open', path, const OSError('File exists', 17));
    }
    File(path).writeAsBytesSync(bytes, flush: true);
    return;
  }
  final libc = _Libc.instance;
  final name = _text(path);
  int fd;
  OSError? error;
  try {
    fd = libc.open(name, _oWronly | _oNofollow | _oCloexec | _oCreat | _oExcl, 0x180);
    if (fd < 0) error = _lastError(); // before free can change errno
  } finally {
    libc.free(name.cast());
  }
  if (fd < 0) throw FileSystemException('open', path, error);
  final buffer = _allocate(bytes.isEmpty ? 1 : bytes.length);
  var ok = false;
  try {
    buffer.asTypedList(bytes.length).setAll(0, bytes);
    var offset = 0;
    while (offset < bytes.length) {
      final n = libc.write(fd, buffer + offset, bytes.length - offset);
      if (n <= 0) throw FileSystemException('write', path, _lastError());
      offset += n;
    }
    if (libc.fsync(fd) != 0) throw FileSystemException('fsync', path, _lastError());
    ok = true;
  } finally {
    libc.free(buffer.cast());
    libc.close(fd);
    if (!ok) {
      try {
        File(path).deleteSync();
      } on FileSystemException {
        // already gone
      }
    }
  }
}

/// [path] without trailing `/` and `/.` (`/` stays `/`, `.` stays `.`): with one, `lstat`/`open`
/// resolve a final symlink even with `O_NOFOLLOW`.
String _trimTrailingSlashes(String path) {
  // Inspect both kinds of separator on Windows without rewriting the
  // caller's drive, UNC prefix or any interior path components.
  final minLength = Platform.isWindows && RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) ? 3 : 1;
  var out = path;
  while (out.length > minLength) {
    if (out.endsWith('/') || (Platform.isWindows && out.endsWith(r'\'))) {
      out = out.substring(0, out.length - 1);
    } else if (out.endsWith('/.') || (Platform.isWindows && out.endsWith(r'\.'))) {
      out = out.substring(0, max(minLength, out.length - 2));
    } else {
      break;
    }
  }
  return out;
}

/// Creates a directory owned by this account with mode `0700` from creation; parent
/// directories are created as usual. An existing directory is left untouched; a
/// symlink or regular file at [path] is refused.
void makePrivateFolder(String path) {
  path = _trimTrailingSlashes(path);
  if (!Platform.isLinux) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.directory) return;
    if (type != FileSystemEntityType.notFound) {
      throw FileSystemException('mkdir', path, const OSError('File exists', 17));
    }
    Directory(path).createSync(recursive: true);
    return;
  }
  final there = FileSystemEntity.typeSync(path, followLinks: false);
  if (there == FileSystemEntityType.directory) return;
  if (there != FileSystemEntityType.notFound) {
    throw FileSystemException('mkdir', path, const OSError('File exists', 17));
  }
  Directory(File(path).parent.path).createSync(recursive: true);
  final libc = _Libc.instance;
  final name = _text(path);
  try {
    if (libc.mkdir(name, 0x1c0) != 0) {
      final error = _lastError(); // before any other call can change errno
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.directory) {
        throw FileSystemException('mkdir', path, error);
      }
    }
  } finally {
    libc.free(name.cast());
  }
}

/// Tests only: fail [PrivateFolder.writeNew] after writing this many bytes (simulates ENOSPC / I/O error).
int? debugFailWriteAfter;

/// Tests only: cap each `write(2)` call in [PrivateFolder.writeNew] to this many bytes (simulates short writes).
int? debugShortWrite;

/// Tests only: make `write(2)` in [PrivateFolder.writeNew] return 0 (nothing written, no errno).
bool debugWriteReturnsZero = false;

int _writeLength(String path, int offset, int remaining) {
  final limit = debugFailWriteAfter;
  if (limit != null) {
    if (offset >= limit) throw FileSystemException('write', path, const OSError('No space left on device', 28));
    remaining = min(remaining, limit - offset);
  }
  final short = debugShortWrite;
  return short != null && short > 0 ? min(short, remaining) : remaining;
}

/// A handle on a real directory (`O_NOFOLLOW|O_DIRECTORY`) owned by this account
/// and not writable by group or others (checked on the opened descriptor).
///
/// Files are created and renamed relative to the directory descriptor (`openat`,
/// `renameat`, `unlinkat`), so the directory cannot be swapped between check and write.
final class PrivateFolder {
  PrivateFolder._(this.path, this._fd);

  factory PrivateFolder.open(String path, {FileMessageFormatter? formatMessage}) {
    // a trailing '/' would make the kernel follow a final symlink despite O_NOFOLLOW
    path = _trimTrailingSlashes(path);
    makePrivateFolder(path);
    if (!Platform.isLinux) {
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.directory) {
        throw FileSystemException(
          _msg('not a private folder of yours', const [], formatMessage),
          path,
          const OSError('Permission denied', 13),
        );
      }
      return PrivateFolder._(path, -1);
    }
    final libc = _Libc.instance;
    final name = _text(path);
    int fd;
    OSError? error;
    try {
      fd = libc.open(name, _oDirectory | _oNofollow | _oCloexec, 0);
      if (fd < 0) error = _lastError(); // before free can change errno
    } finally {
      libc.free(name.cast());
    }
    if (fd < 0) throw FileSystemException('open', path, error);
    final info = fileIdentity('', fd: fd);
    if (info == null || info.mode & 0xf000 != 0x4000 || info.uid != fileOwnerUid || info.mode & 0x12 != 0) {
      libc.close(fd);
      throw FileSystemException(
        _msg('not a private folder of yours', const [], formatMessage),
        path,
        const OSError('Permission denied', 13),
      );
    }
    return PrivateFolder._(path, fd);
  }

  final String path;
  int _fd;

  static void _plain(String name) {
    if (name.isEmpty || name == '.' || name == '..' || name.contains('/') || name.contains('\x00') ||
        (Platform.isWindows && (name.contains(r'\') || name.contains(':') || name.endsWith('.') || name.endsWith(' ')))) {
      throw ArgumentError.value(name, 'name', 'not a plain file name');
    }
  }

  /// Sets the pinned folder's mode to `0700` (`fchmod` on its descriptor, never through a
  /// path that could have been swapped). Throws a [FileSystemException] when it fails.
  String _child(String name) => '$path${Platform.pathSeparator}$name';

  void restrictToOwner() {
    if (!Platform.isLinux) return;
    if (_Libc.instance.fchmod(_fd, 0x1c0) != 0) {
      throw FileSystemException('chmod', path, _lastError());
    }
  }

  /// [readOwnFile] of [name] in the pinned folder (`openat` on its descriptor).
  OwnFileRead readOwn(String name, {int maxBytes = 512 * 1024}) {
    _plain(name);
    if (!Platform.isLinux) return readOwnFile(_child(name), maxBytes: maxBytes);
    return _readOwnAt(_fd, name, maxBytes);
  }

  /// Runs [body] while holding an exclusive `flock` on the lock file [name] in the pinned
  /// folder (created `0600` with `openat`, never through a symlink, never waiting on a FIFO;
  /// it must be a regular file of this account with one hard link). [body] must be synchronous.
  T withLock<T>(String name, T Function() body) {
    _plain(name);
    if (!Platform.isLinux) return withFileLock(_child(name), body);
    final libc = _Libc.instance;
    final where = '$path/$name';
    final fd = _openLockAt(_fd, name, where);
    try {
      if (libc.flock(fd, _lockEx) != 0) throw FileSystemException('Could not lock', where, _lastError());
      final result = body();
      if (result is Future) throw ArgumentError('PrivateFolder.withLock requires a synchronous callback.');
      return result;
    } finally {
      libc.close(fd);
    }
  }

  /// Whether an entry of [name] already exists in the folder (including a dangling symlink).
  bool taken(String name) {
    _plain(name);
    if (!Platform.isLinux) return FileSystemEntity.typeSync(_child(name), followLinks: false) != FileSystemEntityType.notFound;
    return fileIdentity(name, fd: _fd) != null;
  }

  /// Creates a new `0600` file in the folder (`O_NOFOLLOW|O_EXCL`), writes [bytes]
  /// completely, and `fsync`s it — or unlinks it on any failure.
  ///
  /// Returns the new file's identity (taken from its open descriptor, so it is the file
  /// just written), for [removeIfSame]; `null` only if `statx` is unavailable.
  FileIdentity? writeNew(String name, List<int> bytes) {
    _plain(name);
    if (!Platform.isLinux) {
      final where = _child(name);
      if (Platform.isWindows) return _writeWindowsFile(where, bytes);
      writeNewPrivate(where, bytes);
      return fileIdentity(where, noFollow: true);
    }
    final libc = _Libc.instance;
    final where = '$path/$name';
    final cName = _text(name);
    try {
      final out = libc.openAt(_fd, cName, _oWronly | _oNofollow | _oCloexec | _oCreat | _oExcl, 0x180);
      if (out < 0) throw FileSystemException('open', where, _lastError());
      final buffer = _allocate(bytes.isEmpty ? 1 : bytes.length);
      var ok = false;
      try {
        buffer.asTypedList(bytes.length).setAll(0, bytes);
        var offset = 0;
        while (offset < bytes.length) {
          final want = _writeLength(where, offset, bytes.length - offset);
          final n = debugWriteReturnsZero ? 0 : libc.write(out, buffer + offset, want);
          if (n < 0) throw FileSystemException('write', where, _lastError());
          if (n == 0) throw FileSystemException('write', where, const OSError('Nothing was written', 5));
          offset += n;
        }
        if (libc.fsync(out) != 0) throw FileSystemException('fsync', where, _lastError());
        final written = fileIdentity('', fd: out);
        ok = true;
        return written;
      } finally {
        libc.free(buffer.cast());
        libc.close(out);
        if (!ok) libc.unlinkAt(_fd, cName, 0);
      }
    } finally {
      libc.free(cName.cast());
    }
  }

  /// The identity of the entry [name] in the folder, not followed (`null` when there is none).
  FileIdentity? identity(String name) {
    _plain(name);
    if (!Platform.isLinux) return fileIdentity(_child(name), noFollow: true);
    return fileIdentity(name, fd: _fd);
  }

  /// Removes the entry [name] from the folder (`unlinkat` on the pinned descriptor: never in
  /// another directory, and a symlink is removed itself, never its target). A directory is
  /// not removed. Throws a [FileSystemException] when it fails (also when [name] is missing).
  void unlink(String name) {
    _plain(name);
    if (!Platform.isLinux) {
      File(_child(name)).deleteSync();
      return;
    }
    final libc = _Libc.instance;
    final cName = _text(name);
    try {
      if (libc.unlinkAt(_fd, cName, 0) != 0) {
        throw FileSystemException('unlink', '$path/$name', _lastError());
      }
    } finally {
      libc.free(cName.cast());
    }
  }

  /// Removes [name] only while it is still the regular file [written] (same device and
  /// inode, e.g. from [writeNew]): a file someone put there meanwhile is left alone.
  /// Returns whether it was removed.
  bool removeIfSame(String name, FileIdentity? written) {
    if (written == null) return false;
    _plain(name);
    if (Platform.isWindows) return _removeWindowsFile(_child(name), written);
    if (!Platform.isLinux && written.inode == 0) return false;
    final now = identity(name);
    if (now == null || now.mode & 0xf000 != 0x8000 || now.device != written.device || now.inode != written.inode) {
      return false;
    }
    try {
      unlink(name);
      return true;
    } on FileSystemException {
      return false; // gone meanwhile
    }
  }

  /// Appends [bytes] to [name] in the folder, creating it `0600` when missing
  /// (`O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK|O_NOCTTY` relative to the pinned
  /// descriptor: never through a symlink, never waiting on a FIFO). Only a regular file of this
  /// account with one hard link is written; group/other permission bits are removed first.
  /// Throws a [FileSystemException] when the file is refused or a write fails.
  void append(String name, List<int> bytes) {
    _plain(name);
    if (!Platform.isLinux) {
      if (Platform.isWindows) {
        _writeWindowsFile(_child(name), bytes, append: true);
        return;
      }
      File(_child(name)).writeAsBytesSync(bytes, mode: FileMode.append, flush: true);
      return;
    }
    final libc = _Libc.instance;
    final where = '$path/$name';
    final cName = _text(name);
    int fd;
    OSError? error;
    try {
      fd = libc.openAt(_fd, cName, _oWronly | _oCreat | _oAppend | _oNofollow | _oCloexec | _oNonblock | _oNoctty, 0x180);
      if (fd < 0) error = _lastError(); // before free can change errno
    } finally {
      libc.free(cName.cast());
    }
    if (fd < 0) throw FileSystemException('open', where, error);
    final buffer = _allocate(bytes.isEmpty ? 1 : bytes.length);
    try {
      final info = fileIdentity('', fd: fd);
      if (info == null || info.mode & 0xf000 != 0x8000 || info.uid != fileOwnerUid || info.links != 1) {
        throw FileSystemException('not a private file of yours', where, const OSError('Permission denied', 13));
      }
      if (info.mode & 0x3f != 0 && libc.fchmod(fd, info.mode & 0x1c0) != 0) {
        throw FileSystemException('chmod', where, _lastError());
      }
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      var offset = 0;
      while (offset < bytes.length) {
        final n = libc.write(fd, buffer + offset, bytes.length - offset);
        if (n < 0) throw FileSystemException('write', where, _lastError());
        if (n == 0) throw FileSystemException('write', where, const OSError('Nothing was written', 5));
        offset += n;
      }
    } finally {
      libc.free(buffer.cast());
      libc.close(fd);
    }
  }

  /// Renames the entry [from] to [to] inside the folder (`renameat` on the pinned descriptor;
  /// an existing [to] is replaced atomically, a symlink is moved itself, never followed).
  /// Throws a [FileSystemException] when it fails (also when [from] is missing).
  void rename(String from, String to) {
    _plain(from);
    _plain(to);
    if (!Platform.isLinux) {
      File(_child(from)).renameSync(_child(to));
      return;
    }
    final libc = _Libc.instance;
    final cFrom = _text(from);
    final cTo = _text(to);
    try {
      if (libc.renameAt(_fd, cFrom, _fd, cTo) != 0) {
        throw FileSystemException('rename', '$path/$from', _lastError());
      }
    } finally {
      libc.free(cFrom.cast());
      libc.free(cTo.cast());
    }
  }

  /// Atomically replaces [name] (or creates it) with [bytes]: writes a new `0600`
  /// sibling file and `renameat`s it into place. A symlink at [name] is replaced, never followed.
  void replace(String name, List<int> bytes) {
    _plain(name);
    if (!Platform.isLinux) {
      atomicPrivateWriteBytes(_child(name), bytes);
      return;
    }
    final libc = _Libc.instance;
    final temp = '.$name.${_tempSuffix()}.tmp';
    writeNew(temp, bytes);
    final from = _text(temp);
    final to = _text(name);
    try {
      if (libc.renameAt(_fd, from, _fd, to) != 0) {
        final error = _lastError();
        libc.unlinkAt(_fd, from, 0);
        throw FileSystemException('rename', '$path/$name', error);
      }
    } finally {
      libc.free(from.cast());
      libc.free(to.cast());
    }
  }

  void close() {
    if (_fd >= 0) {
      _Libc.instance.close(_fd);
      _fd = -1;
    }
  }
}
