import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:aiwipe/engine/cleaner.dart';
import 'package:aiwipe/engine/images.dart';
import 'package:path/path.dart' as p;

/// Semua metadata di test/fixtures mengandung kata RAHASIA.
void main() {
  // Isi OUT_DIR untuk menyimpan hasil agar bisa diperiksa dengan alat lain.
  final keep = Platform.environment['OUT_DIR'];
  final dir = keep == null
      ? Directory.systemTemp.createTempSync('clean')
      : (Directory(keep)..createSync(recursive: true));
  tearDownAll(() {
    if (keep == null) dir.deleteSync(recursive: true);
  });

  final files = Directory('test/fixtures').listSync().whereType<File>().toList();
  test('fixture tersedia', () => expect(files.length, greaterThan(8)));

  for (final f in files) {
    final name = p.basename(f.path);
    test('$name bersih dan file asli utuh', () {
      final before = f.readAsBytesSync();
      expect(latin1.decode(before), contains('RAHASIA'));
      final out = p.join(dir.path, name);
      expect(scanFile(f.path), isNotEmpty);
      final found = cleanFile(f.path, out);
      printOnFailure('$found');
      final after = latin1.decode(File(out).readAsBytesSync());
      expect(after, isNot(contains('RAHASIA')));
      expect(after.toLowerCase(), isNot(contains('c2pa')));
      expect(scanFile(out), isEmpty);
      expect(f.readAsBytesSync(), before);
    });

    test('$name terpotong ditolak tanpa sisa file', () {
      final b = f.readAsBytesSync();
      final cut = File(p.join(dir.path, 'cut_$name'))
        ..writeAsBytesSync(b.sublist(0, b.length ~/ 2));
      final out = p.join(dir.path, 'cutout_$name');
      expect(() => cleanFile(cut.path, out), throwsA(isA<CleanException>()));
      expect(File(out).existsSync(), isFalse);
      cut.deleteSync();
    });
  }

  const noGps = {'animasi.gif', 'gambar.avif', 'fragmen.mp4', 'video.webm', //
      'siaran.webm', 'video.mkv'};
  for (final f in files) {
    final name = p.basename(f.path);
    test('$name lokasi pilihan', () {
      final clean = p.join(dir.path, 'c_$name');
      final out = p.join(dir.path, 'gps_$name');
      cleanFile(f.path, clean);
      final ok = addChosenData(f.path, clean, out, lat: -6.914, lon: 107.610);
      expect(ok, !noGps.contains(name));
      expect(File(out).existsSync(), ok);
      if (ok) {
        // Lokasi bisa dibaca lalu dihapus lagi oleh pemindai yang sama.
        expect(scanFile(out), isNotEmpty);
        cleanFile(out, '$out.2');
        File('$out.2').deleteSync();
      }
      File(clean).deleteSync();
    });
  }

  for (final name in ['kamera.jpg', 'kamera.png', 'kamera.webp']) {
    test('$name memakai profil ponsel pilihan', () {
      final src = 'test/fixtures/$name';
      final clean = p.join(dir.path, 'pr_$name');
      final out = p.join(dir.path, 'prof_$name');
      cleanFile(src, clean);
      final profile = CameraData.preset('Samsung', 'Galaxy S24');
      expect(addChosenData(src, clean, out, profile: profile), isTrue);
      expect(cameraName(out), 'Samsung Galaxy S24');
      // Profil bisa disimpan lalu dibaca kembali.
      final again = CameraData.fromJson(profile.toJson());
      expect(again.label, profile.label);
    });
  }

  for (final name in ['video.mp4', 'video.mov']) {
    test('$name memakai profil ponsel pilihan', () {
      final src = 'test/fixtures/$name';
      final clean = p.join(dir.path, 'pv_$name');
      final out = p.join(dir.path, 'profv_$name');
      cleanFile(src, clean);
      final profile = CameraData.preset('Samsung', 'Galaxy S24');
      expect(addChosenData(src, clean, out, profile: profile), isTrue);
      final bytes = latin1.decode(File(out).readAsBytesSync());
      expect(bytes, contains('Samsung'));
      expect(bytes, contains('Galaxy S24'));
      // Hasilnya tetap bisa dibersihkan lagi.
      expect(scanFile(out), isNotEmpty);
      cleanFile(out, '$out.2');
      expect(latin1.decode(File('$out.2').readAsBytesSync()),
          isNot(contains('Samsung')));
    });
  }

  for (final name in ['kamera.jpg', 'kamera.png', 'kamera.webp']) {
    test('$name mempertahankan kamera asli saja', () {
      final src = 'test/fixtures/$name';
      final clean = p.join(dir.path, 'k_$name');
      final out = p.join(dir.path, 'cam_$name');
      cleanFile(src, clean);
      expect(cameraName(src), 'Motorola moto uji');
      expect(cameraName(clean), isNull);
      expect(addChosenData(src, clean, out, keepCamera: true), isTrue);
      expect(cameraName(out), 'Motorola moto uji');
      expect(latin1.decode(File(out).readAsBytesSync()),
          isNot(contains('RAHASIA')));
      expect(scanFile(out), isNot(contains('GPS location')));
    });
  }

  test('format lain ditolak', () {
    final t = File(p.join(dir.path, 'a.jpg'))..writeAsStringSync('bukan gambar');
    expect(() => scanFile(t.path), throwsA(isA<CleanException>()));
    t.deleteSync();
  });
}
