import 'dart:io';
import 'dart:typed_data';

import 'bmff.dart';
import 'ebml.dart';
import 'images.dart';

/// File tidak didukung atau strukturnya rusak.
class CleanException implements Exception {
  CleanException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Mencari metadata tanpa mengubah file. Hasilnya nama-nama jenis metadata.
Set<String> scanFile(String path) => _process(path, null);

/// Menulis salinan [input] tanpa metadata ke [output], lalu memindai hasilnya.
/// File asli tidak disentuh. Mengembalikan jenis metadata yang dihapus.
Set<String> cleanFile(String input, String output) {
  if (File(input).absolute.path == File(output).absolute.path) {
    throw CleanException('Output file must not overwrite the original');
  }
  try {
    final found = _process(input, output);
    final left = scanFile(output);
    if (left.isNotEmpty) {
      throw CleanException('Still left: ${left.join(', ')}');
    }
    return found;
  } catch (_) {
    final f = File(output);
    if (f.existsSync()) f.deleteSync();
    rethrow;
  }
}

/// Nama kamera yang tercatat di foto, atau null (termasuk untuk video).
String? cameraName(String path) {
  if (_imageCleaner(_readHead(path)) == null) return null;
  try {
    return readCamera(File(path).readAsBytesSync())?.label;
  } on RangeError {
    return null;
  }
}

/// Data kamera lengkap dari foto contoh, atau null jika tidak ada.
CameraData? cameraProfile(String path) {
  if (_imageCleaner(_readHead(path)) == null) return null;
  try {
    return readCamera(File(path).readAsBytesSync());
  } on RangeError {
    return null;
  }
}

/// Menyalin [cleaned] (hasil [cleanFile]) ke [output] dengan lokasi pilihan
/// pengguna dan/atau data kamera yang disalin dari [original].
/// False, tanpa membuat file, jika formatnya tidak mendukung.
bool addChosenData(String original, String cleaned, String output,
    {double? lat, double? lon, bool keepCamera = false, CameraData? profile}) {
  final head = _readHead(cleaned);
  if (_imageCleaner(head) != null) {
    // Profil ponsel pilihan pengguna didahulukan dari data kamera asli.
    final camera = profile ??
        (keepCamera ? readCamera(File(original).readAsBytesSync()) : null);
    final tagged = tagImage(File(cleaned).readAsBytesSync(),
        ImageTags(lat: lat, lon: lon, camera: camera));
    if (tagged == null) return false;
    File(output).writeAsBytesSync(tagged, flush: true);
    return true;
  }
  final hasLocation = lat != null && lon != null;
  if (head[0] == 0x1A || (!hasLocation && profile == null)) return false;
  File(cleaned).copySync(output);
  var ok = false;
  final raf = File(output).openSync(mode: FileMode.append);
  try {
    ok = tagBmff(raf,
        lat: lat, lon: lon, make: profile?.make, model: profile?.model);
    raf.flushSync();
  } finally {
    raf.closeSync();
    if (!ok) File(output).deleteSync();
  }
  return ok;
}

Set<String> _process(String input, String? output) {
  final found = <String>{};
  try {
    final head = _readHead(input);
    final image = _imageCleaner(head);
    if (image != null) {
      final cleaned = image(File(input).readAsBytesSync(), found);
      if (output != null) File(output).writeAsBytesSync(cleaned, flush: true);
      return found;
    }
    final isBmff = _ascii(head, 4, 'ftyp') ||
        ['moov', 'mdat', 'wide', 'free', 'skip'].any((t) => _ascii(head, 4, t));
    final isEbml = head.length >= 4 &&
        head[0] == 0x1A && head[1] == 0x45 && head[2] == 0xDF && head[3] == 0xA3;
    if (!isBmff && !isEbml) {
      throw CleanException('File format is not supported');
    }
    // Video diedit di tempat pada salinannya, jadi file besar tidak dimuat ke RAM.
    if (output != null) File(input).copySync(output);
    final raf = File(output ?? input)
        .openSync(mode: output == null ? FileMode.read : FileMode.append);
    try {
      final edit = FileEditor(raf, write: output != null);
      isBmff ? cleanBmff(edit, found) : cleanEbml(edit, found);
      if (output != null) raf.flushSync();
    } finally {
      raf.closeSync();
    }
    return found;
  } on RangeError {
    throw CleanException('File is corrupt or truncated');
  }
}

Uint8List Function(Uint8List, Set<String>)? _imageCleaner(Uint8List h) {
  if (h.length >= 3 && h[0] == 0xFF && h[1] == 0xD8 && h[2] == 0xFF) {
    return cleanJpeg;
  }
  if (_ascii(h, 1, 'PNG')) return cleanPng;
  if (_ascii(h, 0, 'RIFF') && _ascii(h, 8, 'WEBP')) return cleanWebp;
  if (_ascii(h, 0, 'GIF8')) return cleanGif;
  return null;
}

Uint8List _readHead(String path) {
  final raf = File(path).openSync();
  try {
    return raf.readSync(16);
  } finally {
    raf.closeSync();
  }
}

bool _ascii(Uint8List b, int at, String s) {
  if (at + s.length > b.length) return false;
  for (var i = 0; i < s.length; i++) {
    if (b[at + i] != s.codeUnitAt(i)) return false;
  }
  return true;
}

/// Akses acak ke file. Pada mode pindai, [write] tidak melakukan apa pun.
class FileEditor {
  FileEditor(this._f, {required this._write})
      : length = _f.lengthSync();
  final RandomAccessFile _f;
  final bool _write;
  final int length;

  Uint8List read(int at, int n) {
    if (n < 0 || at < 0 || at + n > length) {
      throw CleanException('File is corrupt or truncated');
    }
    _f.setPositionSync(at);
    final b = _f.readSync(n);
    if (b.length != n) throw CleanException('File is corrupt or truncated');
    return b;
  }

  void write(int at, List<int> bytes) {
    if (!_write || bytes.isEmpty) return;
    if (at < 0 || at + bytes.length > length) {
      throw CleanException('File is corrupt or truncated');
    }
    _f.setPositionSync(at);
    _f.writeFromSync(bytes);
  }

  /// Menimpa rentang dengan nol. True jika sebelumnya ada isi selain nol.
  bool zero(int at, int n) {
    const chunk = 1 << 20;
    var dirty = false;
    for (var done = 0; done < n; done += chunk) {
      final size = n - done < chunk ? n - done : chunk;
      if (read(at + done, size).any((b) => b != 0)) {
        dirty = true;
        write(at + done, Uint8List(size));
      }
    }
    return dirty;
  }
}
