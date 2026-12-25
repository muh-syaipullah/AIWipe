import 'cleaner.dart';

/// MKV / WebM. Elemen metadata diganti elemen `Void` berukuran sama.
class _El {
  _El(this.id, this.start, this.body, this.end, this.unknown);
  final int id, start, body, end;
  final bool unknown;
}

const _segment = 0x18538067, _cluster = 0x1F43B675;
const _info = 0x1549A966, _tracks = 0x1654AE6B, _seekHead = 0x114D9B74;
const _tags = 0x1254C367, _attachments = 0x1941A469;
const _void = 0xEC, _crc = 0xBF;

_El _readEl(FileEditor f, int at, int limit) {
  int width(int first) {
    var n = 1;
    for (var mask = 0x80; mask != 0 && first & mask == 0; mask >>= 1) {
      n++;
    }
    if (n > 8) throw CleanException('Video structure is corrupt');
    return n;
  }

  final idLen = width(f.read(at, 1)[0]);
  final id = f.read(at, idLen).fold(0, (v, b) => v << 8 | b);
  final first = f.read(at + idLen, 1)[0];
  final n = width(first);
  final raw = f.read(at + idLen, n);
  var size = raw[0] & (0xFF >> n);
  var ones = size == (0xFF >> n);
  for (final b in raw.skip(1)) {
    size = size << 8 | b;
    ones = ones && b == 0xFF;
  }
  final body = at + idLen + n;
  final end = ones ? limit : body + size;
  if (end > limit) throw CleanException('Video structure is corrupt');
  return _El(id, at, body, end, ones);
}

Iterable<_El> _children(FileEditor f, int from, int to) sync* {
  var p = from;
  while (p < to) {
    final e = _readEl(f, p, to);
    yield e;
    // Cluster siaran langsung tanpa ukuran: lanjutkan ke isinya.
    p = e.unknown ? e.body : e.end;
  }
}

void _blank(FileEditor f, _El e, String? label, Set<String> found) {
  final total = e.end - e.start;
  final head = total >= 9 ? 9 : 2;
  final size = total - head;
  f.write(e.start, [
    _void,
    if (head == 2)
      0x80 | size
    else ...[
      0x01,
      for (var s = 48; s >= 0; s -= 8) size >> s & 0xFF,
    ],
  ]);
  f.zero(e.start + head, size);
  if (label != null) found.add(label);
}

void cleanEbml(FileEditor f, Set<String> found) {
  for (final root in _children(f, 0, f.length)) {
    if (root.id != _segment) {
      if (root.unknown) return;
      continue;
    }
    for (final e in _children(f, root.body, root.end)) {
      switch (e.id) {
        case _tags:
          _blank(f, e, 'Tags (title, software, C2PA)', found);
        case _attachments:
          _blank(f, e, 'Embedded attachments', found);
        case _void:
          if (f.zero(e.body, e.end - e.body)) {
            found.add('Hidden leftover data');
          }
        case _info:
          _cleanInfo(f, e, found);
        case _tracks:
          for (final t in _children(f, e.body, e.end)) {
            if (t.id == _crc) _blank(f, t, null, found);
            if (t.id != 0xAE) continue;
            for (final x in _children(f, t.body, t.end)) {
              // Name, CodecName
              if (x.id == 0x536E || x.id == 0x258688) {
                _blank(f, x, 'Track name', found);
              }
            }
          }
        case _seekHead:
          _cleanSeekHead(f, e, found);
        case _cluster:
          break;
      }
    }
    if (root.unknown) return;
  }
}

void _cleanInfo(FileEditor f, _El info, Set<String> found) {
  for (final x in _children(f, info.body, info.end)) {
    switch (x.id) {
      case 0x4461:
        _blank(f, x, 'Recording time', found);
      case 0x7BA9 || 0x7384 || 0x73A4 || 0x3CB923 || 0x3EB923 || 0x3C83AB ||
            0x3E83BB:
        _blank(f, x, 'Title / file ID', found);
      case _crc:
        _blank(f, x, null, found);
      case 0x4D80 || 0x5741:
        // MuxingApp dan WritingApp wajib ada, jadi isinya saja yang dikosongkan.
        if (f.zero(x.body, x.end - x.body)) found.add('Creator software name');
    }
  }
}

/// Membuang penunjuk ke Tags/Attachments yang sudah tidak ada.
void _cleanSeekHead(FileEditor f, _El head, Set<String> found) {
  for (final s in _children(f, head.body, head.end)) {
    if (s.id == _crc) _blank(f, s, null, found);
    if (s.id != 0x4DBB) continue;
    for (final x in _children(f, s.body, s.end)) {
      if (x.id != 0x53AB) continue;
      final target = f.read(x.body, x.end - x.body).fold(0, (v, b) => v << 8 | b);
      if (target == _tags || target == _attachments) {
        _blank(f, s, null, found);
        break;
      }
    }
  }
}
