import 'dart:convert';
import 'dart:typed_data';

import 'cleaner.dart';

const _exifHead = [0x45, 0x78, 0x69, 0x66, 0, 0]; // "Exif\0\0"

Never _bad() => throw CleanException('Image file is corrupt or truncated');

String _latin(Uint8List b, int from, int to) =>
    latin1.decode(b.sublist(from, to > b.length ? b.length : to));

int _be32(Uint8List b, int at) => ByteData.sublistView(b).getUint32(at);
int _le32(Uint8List b, int at) =>
    ByteData.sublistView(b).getUint32(at, Endian.little);

// ---------------------------------------------------------------- EXIF

/// TIFF terkecil yang hanya berisi orientasi, supaya foto tidak jadi miring.
Uint8List _orientationTiff(int orientation) => Uint8List.fromList([
      0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8, // header big-endian, IFD0 di offset 8
      0, 1, // satu entri
      0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0,
      0, 0, 0, 0, // tidak ada IFD berikutnya
    ]);

/// Mencatat isi EXIF ke [found]; mengembalikan TIFF pengganti, atau null.
Uint8List? _reduceExif(Uint8List tiff, Set<String> found) {
  var orientation = 1;
  var gps = false;
  if (tiff.length >= 8) {
    final d = ByteData.sublistView(tiff);
    final e = tiff[0] == 0x49 ? Endian.little : Endian.big;
    final ifd = d.getUint32(4, e);
    if (ifd + 2 <= tiff.length) {
      final n = d.getUint16(ifd, e);
      for (var i = 0; i < n && ifd + 14 + i * 12 <= tiff.length; i++) {
        final at = ifd + 2 + i * 12;
        final tag = d.getUint16(at, e);
        if (tag == 0x0112) orientation = d.getUint16(at + 8, e);
        if (tag == 0x8825) gps = true;
      }
    }
  }
  final keep = orientation >= 2 && orientation <= 8
      ? _orientationTiff(orientation)
      : null;
  if (keep != null && _same(keep, tiff)) return keep;
  found.add('EXIF (camera, time, software)');
  if (gps) found.add('GPS location');
  return keep;
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// ---------------------------------------------------------------- JPEG

Uint8List cleanJpeg(Uint8List b, Set<String> found) {
  final out = BytesBuilder(copy: false)..add([0xFF, 0xD8]);
  var p = 2;
  while (true) {
    if (p + 2 > b.length || b[p] != 0xFF) _bad();
    while (p + 1 < b.length && b[p + 1] == 0xFF) {
      p++; // byte pengisi
    }
    if (p + 1 >= b.length) _bad();
    final m = b[p + 1];
    if (m == 0xD9) {
      out.add([0xFF, 0xD9]);
      if (p + 2 < b.length) {
        found.add('Extra data at end of file');
      }
      return out.toBytes();
    }
    if (m == 0x01 || (m >= 0xD0 && m <= 0xD7)) {
      out.add([0xFF, m]);
      p += 2;
      continue;
    }
    if (p + 4 > b.length) _bad();
    final end = p + 2 + (b[p + 2] << 8 | b[p + 3]);
    if (end > b.length || end < p + 4) _bad();

    if ((m >= 0xE0 && m <= 0xEF) || m == 0xFE) {
      final keep = _jpegApp(b, m, p, end, found);
      if (keep != null) out.add(keep);
      p = end;
      continue;
    }
    out.add(Uint8List.sublistView(b, p, end));
    p = end;
    if (m == 0xDA) {
      // Data piksel terkompresi: lewati sampai marker berikutnya.
      final start = p;
      while (p + 1 < b.length &&
          !(b[p] == 0xFF &&
              b[p + 1] != 0 &&
              b[p + 1] != 0xFF &&
              !(b[p + 1] >= 0xD0 && b[p + 1] <= 0xD7))) {
        p++;
      }
      if (p + 1 >= b.length) _bad();
      out.add(Uint8List.sublistView(b, start, p));
    }
  }
}

List<int>? _jpegApp(Uint8List b, int m, int p, int end, Set<String> found) {
  final whole = Uint8List.sublistView(b, p, end);
  final id = _latin(b, p + 4, p + 4 + 40 < end ? p + 4 + 40 : end);
  switch (m) {
    case 0xE0 when id.startsWith('JFIF\x00'):
      // Simpan header saja, buang thumbnail di dalamnya.
      if (whole.length == 18 || whole.length < 18) return whole;
      found.add('Embedded thumbnail');
      final h = Uint8List.fromList(whole.sublist(0, 18));
      h[3] = 16;
      h[2] = 0;
      h[16] = 0;
      h[17] = 0;
      return h;
    case 0xE2 when id.startsWith('ICC_PROFILE\x00'):
    case 0xEE when id.startsWith('Adobe'):
      return whole; // dibutuhkan agar warna tetap benar
    case 0xE1 when id.startsWith('Exif\x00'):
      final tiff = end >= p + 10 ? b.sublist(p + 10, end) : Uint8List(0);
      final keep = _reduceExif(tiff, found);
      if (keep == null) return null;
      final len = 2 + _exifHead.length + keep.length;
      return [0xFF, 0xE1, len >> 8, len & 255, ..._exifHead, ...keep];
    case 0xE1 when id.startsWith('http://ns.adobe.com/'):
      found.add('XMP');
    case 0xEB:
      found.add('C2PA / Content Credentials');
    case 0xED:
      found.add('IPTC / Photoshop');
    case 0xFE:
      found.add('Comment');
    default:
      found.add('Application data (APP${m - 0xE0})');
  }
  return null;
}

// ---------------------------------------------------------------- PNG

const _pngKeep = {
  'IHDR', 'PLTE', 'IDAT', 'IEND', 'tRNS', 'gAMA', 'cHRM', 'sRGB', 'iCCP', //
  'sBIT', 'bKGD', 'pHYs', 'cICP', 'mDCV', 'cLLI', 'acTL', 'fcTL', 'fdAT',
};

Uint8List cleanPng(Uint8List b, Set<String> found) {
  final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(b, 0, 8));
  var p = 8;
  while (true) {
    if (p + 12 > b.length) _bad();
    final len = _be32(b, p);
    final end = p + 12 + len;
    if (end > b.length) _bad();
    final type = _latin(b, p + 4, p + 8);
    if (_pngKeep.contains(type)) {
      out.add(Uint8List.sublistView(b, p, end));
    } else if (type == 'eXIf') {
      final keep = _reduceExif(b.sublist(p + 8, end - 4), found);
      if (keep != null) out.add(_pngChunk('eXIf', keep));
    } else {
      found.add(_pngLabel(type, b, p + 8, end - 4));
    }
    p = end;
    if (type == 'IEND') {
      if (p < b.length) found.add('Extra data at end of file');
      return out.toBytes();
    }
  }
}

String _pngLabel(String type, Uint8List b, int from, int to) {
  switch (type) {
    case 'caBX':
      return 'C2PA / Content Credentials';
    case 'tIME':
      return 'Modification time';
    case 'tEXt' || 'zTXt' || 'iTXt':
      final key = _latin(b, from, to < from + 80 ? to : from + 80)
          .split('\x00')
          .first;
      if (key == 'XML:com.adobe.xmp') return 'XMP';
      if (const {'parameters', 'prompt', 'workflow'}
          .contains(key.toLowerCase())) {
        return 'AI generator parameters';
      }
      return 'Text "$key"';
    default:
      return 'Chunk $type';
  }
}

Uint8List _pngChunk(String type, Uint8List data) {
  final body = Uint8List.fromList([...ascii.encode(type), ...data]);
  final r = Uint8List(body.length + 8);
  ByteData.sublistView(r)
    ..setUint32(0, data.length)
    ..setUint32(4 + body.length, _crc32(body));
  r.setRange(4, 4 + body.length, body);
  return r;
}

int _crc32(Uint8List b) {
  var c = 0xFFFFFFFF;
  for (final x in b) {
    c ^= x;
    for (var k = 0; k < 8; k++) {
      c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
  }
  return c ^ 0xFFFFFFFF;
}

// ---------------------------------------------------------------- WebP

const _webpKeep = {'VP8 ', 'VP8L', 'VP8X', 'ALPH', 'ANIM', 'ANMF', 'ICCP'};

Uint8List cleanWebp(Uint8List b, Set<String> found) {
  final body = BytesBuilder(copy: false);
  final riffEnd = 8 + _le32(b, 4);
  if (riffEnd > b.length) _bad();
  if (riffEnd + (riffEnd & 1) < b.length) {
    found.add('Extra data at end of file');
  }
  Uint8List? vp8x;
  var hasExif = false;
  var p = 12;
  while (p + 8 <= riffEnd) {
    final type = _latin(b, p, p + 4);
    final dataEnd = p + 8 + _le32(b, p + 4);
    if (dataEnd > riffEnd) _bad();
    var end = dataEnd + (dataEnd & 1);
    if (end > b.length) end = b.length;
    if (type == 'VP8X') {
      vp8x = Uint8List.fromList(b.sublist(p, end));
      body.add(vp8x); // tanpa salin: flag diperbarui di bawah
    } else if (_webpKeep.contains(type)) {
      body.add(Uint8List.sublistView(b, p, end));
      if ((end - p).isOdd) body.add([0]);
    } else if (type == 'EXIF') {
      var tiff = b.sublist(p + 8, dataEnd);
      if (tiff.length > 6 && _same(tiff.sublist(0, 6), _exifHead)) {
        tiff = tiff.sublist(6);
      }
      final keep = _reduceExif(tiff, found);
      if (keep != null && vp8x != null) {
        hasExif = true;
        body.add([...ascii.encode('EXIF'), keep.length, 0, 0, 0, ...keep]);
      }
    } else {
      found.add(switch (type) {
        'XMP ' => 'XMP',
        'C2PA' => 'C2PA / Content Credentials',
        _ => 'Chunk $type',
      });
    }
    p = end;
  }
  if (vp8x != null) {
    vp8x[8] = (vp8x[8] & ~0x0C) | (hasExif ? 0x08 : 0);
  }
  final data = body.toBytes();
  final size = Uint8List(4);
  ByteData.sublistView(size).setUint32(0, data.length + 4, Endian.little);
  return Uint8List.fromList(
      [...ascii.encode('RIFF'), ...size, ...ascii.encode('WEBP'), ...data]);
}

// ---------------------------------------------------------------- GIF

Uint8List cleanGif(Uint8List b, Set<String> found) {
  int table(int flags) => flags & 0x80 != 0 ? 3 << ((flags & 7) + 1) : 0;
  int skipBlocks(int p) {
    while (b[p] != 0) {
      p += b[p] + 1;
    }
    return p + 1;
  }

  var p = 13 + table(b[10]);
  final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(b, 0, p));
  while (true) {
    final start = p;
    switch (b[p]) {
      case 0x3B:
        out.add([0x3B]);
        if (p + 1 < b.length) found.add('Extra data at end of file');
        return out.toBytes();
      case 0x2C:
        p = skipBlocks(p + 10 + table(b[p + 9]) + 1);
        out.add(Uint8List.sublistView(b, start, p));
      case 0x21:
        final label = b[p + 1];
        final id = label == 0xFF ? _latin(b, p + 3, p + 14) : '';
        p = skipBlocks(p + 2);
        if (label == 0xFE) {
          found.add('Comment');
        } else if (label == 0xFF &&
            !const {'NETSCAPE2.0', 'ANIMEXTS1.0', 'ICCRGBG1012'}.contains(id)) {
          found.add(id.startsWith('XMP')
              ? 'XMP'
              : id.startsWith('C2PA')
                  ? 'C2PA / Content Credentials'
                  : 'Application data ($id)');
        } else {
          out.add(Uint8List.sublistView(b, start, p));
        }
      default:
        _bad();
    }
  }
}

// ---------------------------------------------------------------- Data pilihan pengguna

/// Satu entri TIFF; [data] selalu big-endian.
class ExifEntry {
  const ExifEntry(this.tag, this.type, this.count, this.data);
  final int tag, type, count;
  final Uint8List data;
}

/// Data kamera yang memang tercatat di foto asli. Nomor seri, waktu, lokasi,
/// dan nama software sengaja tidak ikut dibaca.
class CameraData {
  const CameraData(this.label, this.main, this.detail);
  final String label;
  final List<ExifEntry> main, detail;

  String? get make => _text(0x010F);
  String? get model => _text(0x0110);

  String? _text(int tag) {
    for (final x in main) {
      if (x.tag == tag && x.type == 2) {
        final t = latin1.decode(x.data).split('\x00').first.trim();
        return t.isEmpty ? null : t;
      }
    }
    return null;
  }

  /// Profil ponsel dari merek dan model pilihan pengguna (tanpa data detail).
  factory CameraData.preset(String make, String model) {
    ExifEntry text(int tag, String v) {
      final data = Uint8List.fromList([...ascii.encode(v), 0]);
      return ExifEntry(tag, 2, data.length, data);
    }

    return CameraData('$make $model'.trim(),
        [text(0x010F, make), text(0x0110, model)], const []);
  }

  factory CameraData.fromJson(Map<String, dynamic> j) {
    List<ExifEntry> list(String k) => [
          for (final x in j[k] as List)
            ExifEntry(x['tag'] as int, x['type'] as int, x['count'] as int,
                Uint8List.fromList(base64Decode(x['data'] as String))),
        ];
    return CameraData(j['label'] as String, list('main'), list('detail'));
  }

  Map<String, dynamic> toJson() {
    List<Map<String, dynamic>> list(List<ExifEntry> l) => [
          for (final x in l)
            {
              'tag': x.tag,
              'type': x.type,
              'count': x.count,
              'data': base64Encode(x.data),
            },
        ];
    return {'label': label, 'main': list(main), 'detail': list(detail)};
  }
}

const _cameraMain = {0x010F, 0x0110}; // Make, Model
const _cameraDetail = {
  0x829A, 0x829D, 0x8822, 0x8827, 0x8830, 0x9201, 0x9202, 0x9203, 0x9204, //
  0x9205, 0x9207, 0x9209, 0x920A, 0xA402, 0xA403, 0xA404, 0xA405, 0xA433,
  0xA434,
};
// Ukuran tiap tipe TIFF, dan ukuran satuan yang perlu dibalik urutannya.
const _typeSize = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8};
const _swapSize = {3: 2, 4: 4, 5: 4, 9: 4, 10: 4};

/// Null jika foto tidak punya merek atau model kamera.
CameraData? readCamera(Uint8List b) {
  final tiff = _findExif(b);
  if (tiff == null || tiff.length < 8) return null;
  final d = ByteData.sublistView(tiff);
  final e = tiff[0] == 0x49 ? Endian.little : Endian.big;
  var detailAt = 0;

  List<ExifEntry> read(int ifd, Set<int> wanted) {
    final list = <ExifEntry>[];
    if (ifd < 8 || ifd + 2 > tiff.length) return list;
    final n = d.getUint16(ifd, e);
    for (var i = 0; i < n && ifd + 14 + i * 12 <= tiff.length; i++) {
      final at = ifd + 2 + i * 12;
      final tag = d.getUint16(at, e), type = d.getUint16(at + 2, e);
      if (tag == 0x8769) detailAt = d.getUint32(at + 8, e);
      final unit = _typeSize[type];
      final count = d.getUint32(at + 4, e);
      if (!wanted.contains(tag) || unit == null || count > 1024) continue;
      final size = unit * count;
      final from = size <= 4 ? at + 8 : d.getUint32(at + 8, e);
      if (from + size > tiff.length) continue;
      var data = tiff.sublist(from, from + size);
      final swap = _swapSize[type];
      if (e == Endian.little && swap != null) {
        data = Uint8List.fromList([
          for (var k = 0; k < size; k += swap)
            ...data.sublist(k, k + swap).reversed,
        ]);
      }
      list.add(ExifEntry(tag, type, count, data));
    }
    return list;
  }

  final main = read(d.getUint32(4, e), _cameraMain);
  final label = main
      .where((x) => x.type == 2)
      .map((x) => latin1.decode(x.data).split('\x00').first.trim())
      .where((t) => t.isNotEmpty)
      .join(' ');
  if (label.isEmpty) return null;
  return CameraData(label, main, read(detailAt, _cameraDetail));
}

Uint8List? _findExif(Uint8List b) {
  if (b[0] == 0xFF && b[1] == 0xD8) {
    for (var p = 2; p + 10 <= b.length && b[p] == 0xFF && b[p + 1] != 0xDA;) {
      final end = p + 2 + (b[p + 2] << 8 | b[p + 3]);
      if (end > b.length) return null;
      if (b[p + 1] == 0xE1 && _latin(b, p + 4, p + 9) == 'Exif\x00') {
        return b.sublist(p + 10, end);
      }
      p = end;
    }
  } else if (_latin(b, 1, 4) == 'PNG') {
    for (var p = 8; p + 12 <= b.length;) {
      final end = p + 12 + _be32(b, p);
      if (end > b.length) return null;
      if (_latin(b, p + 4, p + 8) == 'eXIf') return b.sublist(p + 8, end - 4);
      p = end;
    }
  } else if (_latin(b, 8, 12) == 'WEBP') {
    for (var p = 12; p + 8 <= b.length;) {
      final size = _le32(b, p + 4);
      if (p + 8 + size > b.length) return null;
      if (_latin(b, p, p + 4) == 'EXIF') {
        final t = b.sublist(p + 8, p + 8 + size);
        return t.length > 6 && _same(t.sublist(0, 6), _exifHead)
            ? t.sublist(6)
            : t;
      }
      p += 8 + size + (size & 1);
    }
  }
  return null;
}

/// Data yang dipilih pengguna untuk ditulis ke gambar bersih.
class ImageTags {
  const ImageTags({this.lat, this.lon, this.camera});
  final double? lat, lon;
  final CameraData? camera;
}

Uint8List _u32s(List<int> v) {
  final d = ByteData(v.length * 4);
  for (var i = 0; i < v.length; i++) {
    d.setUint32(i * 4, v[i]);
  }
  return d.buffer.asUint8List();
}

Uint8List _dms(double v) {
  final total = (v.abs() * 3600 * 100).round(); // seperseratus detik
  return _u32s([total ~/ 360000, 1, total ~/ 6000 % 60, 1, total % 6000, 100]);
}

Uint8List _buildTiff(int orientation, ImageTags tags) {
  final lat = tags.lat, lon = tags.lon;
  // `MANUAL`: nilai standar EXIF untuk lokasi yang diisi pengguna.
  final method = ascii.encode('ASCII\x00\x00\x00MANUAL');
  final gps = lat == null || lon == null
      ? const <ExifEntry>[]
      : [
          ExifEntry(0, 1, 4, Uint8List.fromList([2, 3, 0, 0])),
          ExifEntry(1, 2, 2, ascii.encode(lat < 0 ? 'S\x00' : 'N\x00')),
          ExifEntry(2, 5, 3, _dms(lat)),
          ExifEntry(3, 2, 2, ascii.encode(lon < 0 ? 'W\x00' : 'E\x00')),
          ExifEntry(4, 5, 3, _dms(lon)),
          ExifEntry(27, 7, method.length, method),
        ];
  final detail = tags.camera?.detail ?? const <ExifEntry>[];
  int sizeOf(int n) => n == 0 ? 0 : 6 + 12 * n;
  final mainCount = (tags.camera?.main.length ?? 0) +
      (orientation == 1 ? 0 : 1) +
      (detail.isEmpty ? 0 : 1) +
      (gps.isEmpty ? 0 : 1);
  final detailAt = 8 + sizeOf(mainCount);
  final gpsAt = detailAt + sizeOf(detail.length);
  final dataAt = gpsAt + sizeOf(gps.length);
  final main = [
    ...?tags.camera?.main,
    if (orientation != 1)
      ExifEntry(0x0112, 3, 1, Uint8List.fromList([0, orientation])),
    if (detail.isNotEmpty) ExifEntry(0x8769, 4, 1, _u32s([detailAt])),
    if (gps.isNotEmpty) ExifEntry(0x8825, 4, 1, _u32s([gpsAt])),
  ];

  final head = BytesBuilder()..add([0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8]);
  final data = BytesBuilder();
  for (final ifd in [main, detail, gps]) {
    if (ifd.isEmpty) continue;
    head.add([ifd.length >> 8, ifd.length & 255]);
    for (final x in [...ifd]..sort((a, b) => a.tag - b.tag)) {
      head.add([x.tag >> 8, x.tag & 255, 0, x.type, ..._u32s([x.count])]);
      if (x.data.length <= 4) {
        head.add(Uint8List(4)..setRange(0, x.data.length, x.data));
      } else {
        head.add(_u32s([dataAt + data.length]));
        data.add(x.data);
        if (x.data.length.isOdd) data.addByte(0);
      }
    }
    head.add([0, 0, 0, 0]);
  }
  return (head..add(data.toBytes())).toBytes();
}

/// Menulis [t] ke gambar yang SUDAH dibersihkan. EXIF di dalamnya, jika
/// ada, selalu [_orientationTiff]. Null jika format ini tidak didukung.
Uint8List? tagImage(Uint8List b, ImageTags t) {
  if (b[0] == 0xFF && b[1] == 0xD8) return _tagJpeg(b, t);
  if (_latin(b, 1, 4) == 'PNG') return _tagPng(b, t);
  if (_latin(b, 8, 12) == 'WEBP') return _tagWebp(b, t);
  return null;
}

const _orientationByte = 19; // posisi nilai orientasi di _orientationTiff

Uint8List _tagJpeg(Uint8List b, ImageTags t) {
  int next(int p) => p + 2 + (b[p + 2] << 8 | b[p + 3]);
  var p = 2;
  if (b[p + 1] == 0xE0) p = next(p);
  var rest = p, orientation = 1;
  if (b[p + 1] == 0xE1) {
    orientation = b[p + 10 + _orientationByte];
    rest = next(p);
  }
  final tiff = _buildTiff(orientation, t);
  final len = 8 + tiff.length;
  return (BytesBuilder()
        ..add(Uint8List.sublistView(b, 0, p))
        ..add([0xFF, 0xE1, len >> 8, len & 255, ..._exifHead, ...tiff])
        ..add(Uint8List.sublistView(b, rest)))
      .toBytes();
}

Uint8List _tagPng(Uint8List b, ImageTags t) {
  final chunks = <Uint8List>[];
  var orientation = 1;
  for (var p = 8; p < b.length;) {
    final end = p + 12 + _be32(b, p);
    if (_latin(b, p + 4, p + 8) == 'eXIf') {
      orientation = b[p + 8 + _orientationByte];
    } else {
      chunks.add(Uint8List.sublistView(b, p, end));
    }
    p = end;
  }
  chunks.insert(1, _pngChunk('eXIf', _buildTiff(orientation, t)));
  final out = BytesBuilder()..add(b.sublist(0, 8));
  chunks.forEach(out.add);
  return out.toBytes();
}

Uint8List _tagWebp(Uint8List b, ImageTags t) {
  final body = BytesBuilder();
  var orientation = 1;
  for (var p = 12; p + 8 <= b.length;) {
    final type = _latin(b, p, p + 4);
    final size = _le32(b, p + 4);
    final end = p + 8 + size + (size & 1);
    if (type == 'EXIF') {
      orientation = b[p + 8 + _orientationByte];
    } else if (type == 'VP8X') {
      body.add(b.sublist(p, end)..[8] |= 0x08);
    } else {
      if (p == 12) body.add(_makeVp8x(b, type));
      body.add(Uint8List.sublistView(b, p, end));
    }
    p = end;
  }
  final tiff = _buildTiff(orientation, t);
  body.add([
    ...ascii.encode('EXIF'), tiff.length & 255, tiff.length >> 8, 0, 0, //
    ...tiff,
  ]);
  if (tiff.length.isOdd) body.addByte(0);
  final data = body.toBytes();
  final head = Uint8List(12)
    ..setRange(0, 4, ascii.encode('RIFF'))
    ..setRange(8, 12, ascii.encode('WEBP'));
  ByteData.sublistView(head).setUint32(4, data.length + 4, Endian.little);
  return Uint8List.fromList([...head, ...data]);
}

/// WebP sederhana belum punya header VP8X, padahal EXIF mensyaratkannya.
List<int> _makeVp8x(Uint8List b, String type) {
  int w, h, flags = 0x08;
  if (type == 'VP8L') {
    final bits = _le32(b, 21);
    w = bits & 0x3FFF;
    h = bits >> 14 & 0x3FFF;
    if (bits >> 28 & 1 == 1) flags |= 0x10; // punya transparansi
  } else {
    w = ((b[26] | b[27] << 8) & 0x3FFF) - 1;
    h = ((b[28] | b[29] << 8) & 0x3FFF) - 1;
  }
  return [
    ...ascii.encode('VP8X'), 10, 0, 0, 0, flags, 0, 0, 0, //
    w & 255, w >> 8, 0, h & 255, h >> 8, 0,
  ];
}
