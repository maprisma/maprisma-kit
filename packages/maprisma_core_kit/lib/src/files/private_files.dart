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

const _oRdonly = 0;
const _oWronly = 1;
const _oRdwr = 2;
const _oCreat = 0x40;
const _oExcl = 0x80;
const _oNoctty = 0x100;
const _oNonblock = 0x800;
const _oDirectory = 0x10000;
const _oNofollow = 0x20000;
const _oCloexec = 0x80000;

/// Lazy Linux libc handle so importing this library never fails on non-Linux.
final class _Libc {
  _Libc._() {
    if (!Platform.isLinux) {
      throw UnsupportedError('maprisma_core_kit private file primitives require Linux.');
    }
    _lib = DynamicLibrary.open('libc.so.6');
    malloc = _lib.lookupFunction<Pointer<Void> Function(IntPtr), Pointer<Void> Function(int)>('malloc');
    free = _lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('free');
    mkdtemp = _lib
        .lookupFunction<Pointer<Uint8> Function(Pointer<Uint8>), Pointer<Uint8> Function(Pointer<Uint8>)>('mkdtemp');
    open = _lib
        .lookupFunction<Int32 Function(Pointer<Uint8>, Int32, Uint32), int Function(Pointer<Uint8>, int, int)>('open');
    openAt = _lib
        .lookupFunction<Int32 Function(Int32, Pointer<Uint8>, Int32, Uint32), int Function(int, Pointer<Uint8>, int, int)>(
          'openat',
        );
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
  if (ptr.address == 0) throw StateError('Cannot allocate a file buffer.');
  return ptr;
}

Pointer<Uint8> _text(String text) {
  final bytes = utf8.encode(text);
  if (bytes.contains(0)) throw ArgumentError('Invalid file path.');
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

/// Effective UID of the current process (`getuid(2)`).
int get fileOwnerUid => _Libc.instance.getuid();

/// Owner, link count, mode, inode, device and size from Linux `statx(2)`.
///
/// `statx` has a stable ABI layout on every supported Linux architecture.
({int uid, int links, int mode, int inode, int device, int size})? fileIdentity(
  String path, {
  int fd = -100,
  bool noFollow = true,
}) {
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

/// Whether [path] is executable by the current user (`access(path, X_OK) == 0`).
bool executableByUser(String path) {
  if (path.isEmpty || path.contains('\x00')) return false;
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
  final libc = _Libc.instance;
  final name = _text(path);
  try {
    return libc.chmod(name, mode) == 0;
  } finally {
    libc.free(name.cast());
  }
}

/// Finds the first executable, non-directory [program] on `PATH` (like `shutil.which`).
String? whichCommand(String program, [Map<String, String>? environment]) {
  if (program.isEmpty || program.contains('\x00')) return null;
  if (program.contains('/')) {
    return executableByUser(program) && !FileSystemEntity.isDirectorySync(program) ? program : null;
  }
  final env = environment ?? Platform.environment;
  final path = env['PATH'] ?? '/bin:/usr/bin';
  for (final dir in path.split(':')) {
    final candidate = '${dir.isEmpty ? '.' : dir}/$program';
    if (FileSystemEntity.typeSync(candidate) != FileSystemEntityType.notFound &&
        !FileSystemEntity.isDirectorySync(candidate) &&
        executableByUser(candidate)) {
      return candidate;
    }
  }
  return null;
}

/// Runs [body] while holding an exclusive `flock(LOCK_EX)` on [lockPath].
///
/// The lock file is opened with `O_WRONLY|O_CREAT|O_NOFOLLOW|O_CLOEXEC` at mode
/// `0600` and verified on the opened descriptor to be a regular file owned by
/// this user before locking.
T withFileLock<T>(String lockPath, T Function() body) {
  final libc = _Libc.instance;
  final name = _text(lockPath);
  int fd;
  try {
    fd = libc.open(name, _oWronly | _oCreat | _oNofollow | _oCloexec, 0x180);
  } finally {
    libc.free(name.cast());
  }
  if (fd < 0) throw FileSystemException('Could not open the lock', lockPath, _lastError());
  try {
    final info = fileIdentity('', fd: fd);
    if (info == null ||
        info.mode & 0xf000 != 0x8000 ||
        info.uid != fileOwnerUid ||
        libc.fchmod(fd, 0x180) != 0) {
      throw FileSystemException('Unsafe lock', lockPath);
    }
    if (libc.flock(fd, 2) != 0) {
      throw FileSystemException('Could not lock', lockPath, _lastError());
    }
    return body();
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

/// Verifies [path] is a real (non-symlink) directory owned by this account with exact mode `0700`.
void requirePrivateFolder(String path) {
  final s = fileIdentity(path);
  if (s == null || s.uid != fileOwnerUid || s.mode & 0xf000 != 0x4000 || s.mode & 0xfff != 0x1c0) {
    throw FileSystemException('Expected own private 0700 folder', path);
  }
}

/// Creates an empty private temporary directory with mode `0700` set atomically by `mkdtemp(3)`.
Directory createPrivateTempDirectory({String prefix = 'maprisma-'}) {
  if (prefix.contains('/') || prefix.contains('\u0000')) {
    throw ArgumentError('Invalid temporary folder prefix.');
  }
  final libc = _Libc.instance;
  final template = '${Directory.systemTemp.path}/${prefix}XXXXXX';
  final ptr = _text(template);
  try {
    if (libc.mkdtemp(ptr).address == 0) {
      throw FileSystemException('Cannot create a private temporary folder.', template, _lastError());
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
  if (maxBytes < 0) throw ArgumentError('Invalid file size limit.');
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

/// Bounded configuration read without following a final symlink. `O_NONBLOCK`
/// also prevents a replaced FIFO from blocking the isolate. Returns `''` when
/// the file is missing, not a regular file, fails ownership checks, or exceeds [maxBytes].
String readRegularNoFollow(String path, {int maxBytes = 512 * 1024, bool requireOwner = false}) {
  final bytes = readRegularBytes(path, maxBytes: maxBytes, follow: false, requireOwner: requireOwner);
  return bytes == null ? '' : utf8.decode(bytes, allowMalformed: true);
}

/// Own regular `O_NOFOLLOW` descriptor; an exclusive non-blocking advisory lock
/// survives until [close].
class StagingFile {
  StagingFile(String path, {bool resume = true, bool exclusive = false, int mode = 0x180}) : path = path {
    final libc = _Libc.instance;
    final name = _text(path);
    try {
      fd = libc.open(name, _oRdwr | _oNofollow | _oCloexec | _oNonblock | _oCreat | _oExcl, mode);
      if (fd < 0 && !exclusive) {
        fd = libc.open(name, _oRdwr | _oNofollow | _oCloexec | _oNonblock, mode);
      }
    } finally {
      libc.free(name.cast());
    }
    if (fd < 0) throw FileSystemException('Cannot open staging file', path, _lastError());
    final info = fileIdentity('', fd: fd);
    if (info == null || info.uid != fileOwnerUid || info.links != 1 || info.mode & 0xf000 != 0x8000) {
      close();
      throw FileSystemException(
        "${File(path).uri.pathSegments.last} is not this account's own regular file; remove it and try again",
        path,
      );
    }
    if (libc.fchmod(fd, info.mode & mode & 0x1ff) != 0) {
      close();
      throw FileSystemException('Cannot set private file permissions', path, _lastError());
    }
    inode = info.inode;
    device = info.device;
    if (libc.flock(fd, 2 | 4) != 0) {
      close();
      throw StateError('${File(path).uri.pathSegments.last} is locked by another process');
    }
    if (!resume) truncate();
  }

  final String path;
  late int fd;
  late int inode;
  late int device;

  int get size => fileIdentity('', fd: fd)!.size;

  void truncate() {
    if (_Libc.instance.ftruncate(fd, 0) != 0) {
      throw FileSystemException('Cannot empty staging file', path, _lastError());
    }
  }

  void add(List<int> bytes) {
    if (bytes.isEmpty) return;
    final libc = _Libc.instance;
    final buffer = _allocate(bytes.length);
    try {
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      var offset = 0;
      while (offset < bytes.length) {
        final n = libc.write(fd, buffer + offset, bytes.length - offset);
        if (n <= 0) throw FileSystemException('Cannot write staging file', path, _lastError());
        offset += n;
      }
    } finally {
      libc.free(buffer.cast());
    }
  }

  void seekEnd() {
    if (_Libc.instance.lseek(fd, 0, 2) < 0) {
      throw FileSystemException('Cannot resume staging file', path, _lastError());
    }
  }

  void publish(String target) {
    final now = fileIdentity(path);
    if (_Libc.instance.fsync(fd) != 0 || now?.inode != inode || now?.device != device) {
      throw StateError('$path was replaced while writing; nothing was kept');
    }
    File(path).renameSync(target);
  }

  void close() {
    if (fd >= 0) {
      _Libc.instance.close(fd);
      fd = -1;
    }
  }
}

/// Exclusive `O_NOFOLLOW` temporary file (`0600` before the first byte), fsynced, then atomically renamed.
void atomicPrivateWriteBytes(String path, List<int> bytes, {bool privateFolder = false}) {
  final dir = Directory(File(path).parent.path);
  if (!dir.existsSync()) {
    makePrivateFolder(dir.path);
  }
  if (privateFolder) requirePrivateFolder(dir.path);
  final temp = '${dir.path}/.${File(path).uri.pathSegments.last}.$pid.${DateTime.now().microsecondsSinceEpoch}';
  final output = StagingFile(temp, exclusive: true);
  try {
    output.add(bytes);
    output.publish(path);
  } finally {
    output.close();
    if (File(temp).existsSync()) File(temp).deleteSync();
  }
}

/// Exclusive `O_NOFOLLOW` temporary UTF-8 file (`0600` before the first byte), fsynced, then atomically renamed.
void atomicPrivateWrite(String path, String text, {bool privateFolder = false}) =>
    atomicPrivateWriteBytes(path, utf8.encode(text), privateFolder: privateFolder);

/// Creates a new file only its owner can read (`0600` from the first byte): never
/// through a symlink (`O_NOFOLLOW`) and never over an existing file (`O_EXCL`).
/// Synced on success; unlinked on write failure so nothing half-written remains.
void writeNewPrivate(String path, List<int> bytes) {
  final libc = _Libc.instance;
  final name = _text(path);
  int fd;
  try {
    fd = libc.open(name, _oWronly | _oNofollow | _oCloexec | _oCreat | _oExcl, 0x180);
  } finally {
    libc.free(name.cast());
  }
  if (fd < 0) throw FileSystemException('open', path, _lastError());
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

/// Creates a directory owned by this account with mode `0700` from creation; parent
/// directories are created as usual. An existing directory is left untouched; a
/// symlink or regular file at [path] is refused.
void makePrivateFolder(String path) {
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

/// A handle on a real directory (`O_NOFOLLOW|O_DIRECTORY`) owned by this account
/// and not writable by group or others (checked on the opened descriptor).
///
/// Files are created and renamed relative to the directory descriptor (`openat`,
/// `renameat`, `unlinkat`), so the directory cannot be swapped between check and write.
final class PrivateFolder {
  PrivateFolder._(this.path, this._fd);

  factory PrivateFolder.open(String path) {
    makePrivateFolder(path);
    final libc = _Libc.instance;
    final name = _text(path);
    int fd;
    try {
      fd = libc.open(name, _oDirectory | _oNofollow | _oCloexec, 0);
    } finally {
      libc.free(name.cast());
    }
    if (fd < 0) throw FileSystemException('open', path, _lastError());
    final info = fileIdentity('', fd: fd);
    if (info == null || info.mode & 0xf000 != 0x4000 || info.uid != fileOwnerUid || info.mode & 0x12 != 0) {
      libc.close(fd);
      throw FileSystemException('not a private folder of yours', path, const OSError('Permission denied', 13));
    }
    return PrivateFolder._(path, fd);
  }

  final String path;
  int _fd;

  static void _plain(String name) {
    if (name.isEmpty || name == '.' || name == '..' || name.contains('/')) {
      throw ArgumentError.value(name, 'name', 'not a plain file name');
    }
  }

  /// Whether an entry of [name] already exists in the folder (including a dangling symlink).
  bool taken(String name) {
    _plain(name);
    return fileIdentity(name, fd: _fd) != null;
  }

  /// Creates a new `0600` file in the folder (`O_NOFOLLOW|O_EXCL`), writes [bytes]
  /// completely, and `fsync`s it — or unlinks it on any failure.
  void writeNew(String name, List<int> bytes) {
    _plain(name);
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
          final limit = debugFailWriteAfter;
          if (limit != null && offset >= limit) {
            throw FileSystemException('write', where, const OSError('No space left on device', 28));
          }
          var want = bytes.length - offset;
          if (limit != null) want = want.clamp(1, limit - offset);
          final short = debugShortWrite;
          if (short != null && short > 0 && want > short) want = short;
          final n = debugWriteReturnsZero ? 0 : libc.write(out, buffer + offset, want);
          if (n < 0) throw FileSystemException('write', where, _lastError());
          if (n == 0) throw FileSystemException('write', where, const OSError('Nothing was written', 5));
          offset += n;
        }
        if (libc.fsync(out) != 0) throw FileSystemException('fsync', where, _lastError());
        ok = true;
      } finally {
        libc.free(buffer.cast());
        libc.close(out);
        if (!ok) libc.unlinkAt(_fd, cName, 0);
      }
    } finally {
      libc.free(cName.cast());
    }
  }

  /// Atomically replaces [name] (or creates it) with [bytes]: writes a new `0600`
  /// sibling file and `renameat`s it into place. A symlink at [name] is replaced, never followed.
  void replace(String name, List<int> bytes) {
    _plain(name);
    final libc = _Libc.instance;
    final temp = '.$name.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp';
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
