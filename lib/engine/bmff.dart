import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'cleaner.dart';

/// MP4 / MOV / 3GP / HEIC / AVIF.
///
/// Metadata ditimpa nol di tempat dan kotaknya diubah menjadi `free`, sehingga
/// posisi data gambar/video tidak bergeser dan tidak perlu kompresi ulang.
class _Box {
  _Box(this.type, this.start, this.body, this.end);
  final String type;
  final int start, body, end;
}

const _topKeep = {
  'ftyp', 'styp', 'moov', 'moof', 'mdat', 'mfra', 'sidx', 'ssix', 'pdin', 'wide',
};
const _containers = {
  'moov', 'trak', 'mdia', 'minf', 'stbl', 'moof', 'traf', 'mvex', 'edts',
};

const _c2paUuid = [
  0xD8, 0xFE, 0xC3, 0xD6, 0x1B, 0x0E, 0x48, 0x3C, //
  0x92, 0x97, 0x58, 0x28, 0x87, 0x7E, 0xC4, 0x81,
];

int _u(FileEditor f, int at, int n) =>
    f.read(at, n).fold(0, (v, b) => v << 8 | b);

List<_Box> _boxes(FileEditor f, int from, int to) {
  final list = <_Box>[];
  var p = from;
  while (p + 8 <= to) {
    var size = _u(f, p, 4);
    // Udta QuickTime boleh diakhiri 4 byte nol; di level lain 0 = sampai akhir.
    final type = latin1.decode(f.read(p + 4, 4));
    var body = p + 8;
    if (size == 1) {
      size = _u(f, p + 8, 8);
      body = p + 16;
    } else if (size == 0) {
      size = to - p;
    }
    if (p + size > to || p + size < body) {
      throw CleanException('Video/image structure is corrupt');
    }
    list.add(_Box(type, p, body, p + size));
    p += size;
  }
  return list;
}

void _blank(FileEditor f, _Box b, String label, Set<String> found) {
  final isFree = b.type == 'free' || b.type == 'skip';
  if (!isFree) f.write(b.start + 4, ascii.encode('free'));
  final dirty = f.zero(b.body, b.end - b.body);
  if (dirty || !isFree) found.add(label);
}

String _uuidLabel(FileEditor f, _Box b) {
  if (b.end - b.body < 16) return 'uuid data';
  final id = f.read(b.body, 16);
  for (var i = 0; i < 16; i++) {
    if (id[i] != _c2paUuid[i]) return 'XMP / uuid data';
  }
  return 'C2PA / Content Credentials';
}

void cleanBmff(FileEditor f, Set<String> found) {
  final top = _boxes(f, 0, f.length);
  final hasMovie = top.any((b) => b.type == 'moov');
  if (!hasMovie &&
      !top.any((b) => b.type == 'meta' && _isPicture(f, b))) {
    throw CleanException('File contains no video or image');
  }
  for (final b in top) {
    if (b.type == 'uuid') {
      _blank(f, b, _uuidLabel(f, b), found);
    } else if (b.type == 'meta' && _isPicture(f, b)) {
      _cleanItems(f, b, found);
    } else if (!_topKeep.contains(b.type)) {
      _blank(f, b, _label(b.type), found);
    } else if (_containers.contains(b.type)) {
      _cleanContainer(f, b, found);
    }
  }
}

String _label(String type) => switch (type) {
      'udta' || 'meta' || 'ilst' => 'File info (device, location, software)',
      'free' || 'skip' => 'Hidden leftover data',
      _ => 'Extra data ($type)',
    };

void _cleanContainer(FileEditor f, _Box parent, Set<String> found) {
  for (final b in _boxes(f, parent.body, parent.end)) {
    switch (b.type) {
      case 'uuid':
        _blank(f, b, _uuidLabel(f, b), found);
      case 'udta' || 'meta' || 'free' || 'skip':
        _blank(f, b, _label(b.type), found);
      case 'mvhd' || 'tkhd' || 'mdhd':
        final wide = f.read(b.body, 1)[0] == 1;
        if (f.zero(b.body + 4, wide ? 16 : 8)) found.add('Recording time');
      case 'hdlr':
        // Nama bebas dari aplikasi pembuat; jenis handler tetap utuh.
        if (f.zero(b.body + 24, b.end - b.body - 24)) {
          found.add('Creator software name');
        }
      case 'stsd':
        _cleanSampleEntries(f, b, found);
      case 'trak' when _handler(f, b) == 'meta':
        // Trek sensor/GPS (iPhone, GoPro): hapus isi sampelnya juga.
        _zeroSamples(f, b);
        _blank(f, b, 'Sensor / GPS track', found);
      default:
        if (_containers.contains(b.type)) _cleanContainer(f, b, found);
    }
  }
}

_Box? _find(FileEditor f, _Box parent, List<String> path) {
  _Box? cur = parent;
  for (final t in path) {
    final kids = _boxes(f, cur!.body, cur.end).where((b) => b.type == t);
    if (kids.isEmpty) return null;
    cur = kids.first;
  }
  return cur;
}

String _handler(FileEditor f, _Box trak) {
  final h = _find(f, trak, ['mdia', 'hdlr']);
  return h == null ? '' : latin1.decode(f.read(h.body + 8, 4));
}

void _cleanSampleEntries(FileEditor f, _Box stsd, Set<String> found) {
  // Entri video menyimpan nama encoder 32 byte pada offset tetap.
  const visual = {
    'avc1', 'avc3', 'hvc1', 'hev1', 'dvh1', 'dvhe', 'av01', 'vp08', 'vp09', //
    'mp4v', 's263', 'encv', 'apch', 'apcn', 'apcs', 'apco', 'ap4h', 'jpeg',
  };
  for (final e in _boxes(f, stsd.body + 8, stsd.end)) {
    if (visual.contains(e.type) && e.end - e.start >= 86) {
      final vendor = f.zero(e.start + 20, 4); // kode vendor QuickTime
      final encoder = f.zero(e.start + 50, 32);
      if (vendor || encoder) found.add('Creator software name');
    }
  }
}

void _zeroSamples(FileEditor f, _Box trak) {
  final stbl = _find(f, trak, ['mdia', 'minf', 'stbl']);
  if (stbl == null) return;
  final kids = {for (final b in _boxes(f, stbl.body, stbl.end)) b.type: b};
  final sz = kids['stsz'], sc = kids['stsc'];
  final co = kids['stco'] ?? kids['co64'];
  if (sz == null || sc == null || co == null) return;

  final szData = f.read(sz.body, sz.end - sz.body);
  final scData = f.read(sc.body, sc.end - sc.body);
  final coData = f.read(co.body, co.end - co.body);
  final s = ByteData.sublistView(szData);
  final c = ByteData.sublistView(scData);
  final o = ByteData.sublistView(coData);
  final fixed = s.getUint32(4), samples = s.getUint32(8);
  final runs = c.getUint32(4), chunks = o.getUint32(4);

  var sample = 0, run = 0;
  for (var i = 0; i < chunks && sample < samples && runs > 0; i++) {
    while (run + 1 < runs && c.getUint32(8 + (run + 1) * 12) <= i + 1) {
      run++;
    }
    final perChunk = c.getUint32(8 + run * 12 + 4);
    var bytes = 0;
    for (var k = 0; k < perChunk && sample < samples; k++, sample++) {
      bytes += fixed != 0 ? fixed : s.getUint32(12 + sample * 4);
    }
    f.zero(
        co.type == 'co64' ? o.getUint64(8 + i * 8) : o.getUint32(8 + i * 4),
        bytes);
  }
}

// ---------------------------------------------------------------- HEIC / AVIF

bool _isPicture(FileEditor f, _Box meta) {
  if (meta.end - meta.body < 12) return false;
  // `meta` di sini adalah full box: 4 byte versi sebelum isinya.
  if (latin1.decode(f.read(meta.body + 8, 4)) != 'hdlr') return false;
  return latin1.decode(f.read(meta.body + 20, 4)) == 'pict';
}

void _cleanItems(FileEditor f, _Box meta, Set<String> found) {
  final kids = {for (final b in _boxes(f, meta.body + 4, meta.end)) b.type: b};
  final hdlr = kids['hdlr']!;
  if (f.zero(hdlr.body + 24, hdlr.end - hdlr.body - 24)) {
    found.add('Creator software name');
  }
  for (final b in _boxes(f, meta.body + 4, meta.end)) {
    if (const {'uuid', 'udta', 'free', 'skip'}.contains(b.type)) {
      _blank(f, b, b.type == 'uuid' ? _uuidLabel(f, b) : _label(b.type), found);
    }
  }
  final iinf = kids['iinf'], iloc = kids['iloc'];
  if (iinf == null || iloc == null) return;

  final types = <int, String>{};
  final v = f.read(iinf.body, 1)[0];
  for (final e in _boxes(f, iinf.body + (v == 0 ? 6 : 8), iinf.end)) {
    if (e.type != 'infe') continue;
    final ver = f.read(e.body, 1)[0];
    if (ver < 2) continue;
    final idSize = ver == 2 ? 2 : 4;
    final id = _u(f, e.body + 4, idSize);
    types[id] = latin1.decode(f.read(e.body + 4 + idSize + 2, 4));
  }

  final d = f.read(iloc.body, iloc.end - iloc.body);
  var p = 0;
  int take(int n) {
    var r = 0;
    for (var i = 0; i < n; i++) {
      r = r << 8 | d[p++];
    }
    return r;
  }

  final ver = take(1);
  take(3);
  final a = take(1), b2 = take(1);
  final offSize = a >> 4, lenSize = a & 15, baseSize = b2 >> 4;
  final idxSize = ver == 0 ? 0 : b2 & 15;
  final count = take(ver < 2 ? 2 : 4);
  for (var i = 0; i < count; i++) {
    final id = take(ver < 2 ? 2 : 4);
    final method = ver == 0 ? 0 : take(2) & 15;
    take(2);
    final base = take(baseSize);
    final extents = take(2);
    for (var k = 0; k < extents; k++) {
      take(idxSize);
      final off = take(offSize), len = take(lenSize);
      final type = types[id];
      if (type != 'Exif' && type != 'mime' && type != 'uri ') continue;
      var at = base + off;
      if (method == 1) {
        final idat = kids['idat'];
        if (idat == null) continue;
        at += idat.body;
      } else if (method != 0) {
        continue;
      }
      _overwriteItem(f, at, len, type!, k == 0, found);
    }
  }
}

/// Isi item diganti data kosong yang valid agar pembaca gambar tidak error.
/// Orientasi HEIC disimpan terpisah (`irot`/`imir`), jadi tidak ikut hilang.
void _overwriteItem(FileEditor f, int at, int len, String type, bool first,
    Set<String> found) {
  final fill = Uint8List(len);
  if (type == 'Exif') {
    const empty = [0, 0, 0, 0, 0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0];
    if (first && len >= empty.length) fill.setRange(0, empty.length, empty);
  } else {
    fill.fillRange(0, len, 0x20);
  }
  final old = f.read(at, len);
  for (var i = 0; i < len; i++) {
    if (old[i] != fill[i]) {
      found.add(type == 'Exif' ? 'EXIF (camera, time, location)' : 'XMP');
      f.write(at, fill);
      return;
    }
  }
}

// ---------------------------------------------------------------- Lokasi

/// Menambahkan lokasi ke MP4/MOV yang SUDAH dibersihkan. `moov` baru ditulis di
/// akhir file, jadi posisi data video tidak bergeser. False jika tidak didukung.
bool tagBmff(RandomAccessFile raf,
    {double? lat, double? lon, String? make, String? model}) {
  final f = FileEditor(raf, write: true);
  final top = _boxes(f, 0, f.length);
  final movies = top.where((b) => b.type == 'moov');
  // Video terfragmentasi mengharuskan moov berada di depan.
  if (movies.isEmpty || top.any((b) => b.type == 'moof')) return false;
  final moov = movies.first;

  String part(double v, int width) =>
      (v < 0 ? '-' : '+') + v.abs().toStringAsFixed(4).padLeft(width, '0');
  List<int> box(List<int> type, List<int> data) {
    final head = ByteData(4)..setUint32(0, data.length + 8);
    return [...head.buffer.asUint8List(), ...type, ...data];
  }

  // Atom teks QuickTime: panjang, kode bahasa, lalu teks.
  List<int> atom(List<int> type, String value) {
    final text = ascii.encode(value);
    return box(type, [0, text.length, 0x15, 0xC7, ...text]);
  }

  final tags = [
    if (lat != null && lon != null)
      ...atom([0xA9, 0x78, 0x79, 0x7A],
          '${part(lat, 7)}${part(lon, 8)}/'), // ISO 6709
    if (make != null) ...atom([0xA9, 0x6D, 0x61, 0x6B], make), // ©mak
    if (model != null) ...atom([0xA9, 0x6D, 0x6F, 0x64], model), // ©mod
  ];
  if (tags.isEmpty) return false;
  final udta = box(ascii.encode('udta'), tags);
  final content = f.read(moov.body, moov.end - moov.body);
  final fresh = box(ascii.encode('moov'), [...content, ...udta]);

  if (identical(moov, top.last)) {
    raf.truncateSync(moov.start);
  } else {
    final last = top.last;
    if (_u(f, last.start, 4) == 0) {
      // Ukuran 0 berarti "sampai akhir file"; isi ukuran sebenarnya.
      final size = last.end - last.start;
      if (size > 0xFFFFFFFF) return false;
      f.write(last.start, (ByteData(4)..setUint32(0, size)).buffer.asUint8List());
    }
    f.write(moov.start + 4, ascii.encode('free'));
    f.zero(moov.body, moov.end - moov.body);
  }
  raf.setPositionSync(raf.lengthSync());
  raf.writeFromSync(fresh);
  return true;
}
