import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aiwipe/engine/cleaner.dart';
import 'package:aiwipe/main.dart';

void main() {
  testWidgets('halaman awal menawarkan galeri dan file', (tester) async {
    await tester.pumpWidget(const CleanerApp());
    expect(find.text('Choose from gallery'), findsOneWidget);
    expect(find.text('Choose from files'), findsOneWidget);
    expect(find.text('Save'), findsNothing);
  });

  // Alur penuh memakai isolate sungguhan; hanya dialog dan galeri yang ditiru.
  testWidgets('pilih, bersihkan, lalu simpan video dan foto', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('alur');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final saved = <String, Set<String>>{};
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => tmp.path);
    m.setMockMethodCallHandler(const MethodChannel('gal'), (call) async {
      if (call.method == 'putVideo' || call.method == 'putImage') {
        saved[call.method] = scanFile((call.arguments as Map)['path']);
      }
      return true;
    });

    Future<void> tapUntil(String button, Finder expected) =>
        tester.runAsync(() async {
          // Tombol nonaktif sesaat sampai pekerjaan sebelumnya benar-benar usai.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await tester.pump();
          await tester.tap(find.text(button));
          for (var i = 0; i < 100; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await tester.pump(const Duration(milliseconds: 50));
            if (expected.evaluate().isNotEmpty) return;
          }
          fail('Tidak muncul setelah "$button": $expected\n'
              '${find.byType(Text).evaluate().map((e) => e.widget).join('\n')}');
        });

    PickSource? source;
    await tester.pumpWidget(CleanerApp(pick: (s) async {
      source = s;
      return ['test/fixtures/video.mp4', 'test/fixtures/kamera.jpg'];
    }));
    await tapUntil('Choose from gallery', find.text('Next'));
    expect(source, PickSource.gallery);
    // Step 2: the location is chosen before anything is cleaned or saved.
    await tapUntil('Next', find.text('Location (optional)'));
    await tapUntil('Location (optional)', find.text('No location'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'indonesia');
    await tester.pump();
    await tester.tap(find.text('Indonesia'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'banda aceh');
    await tester.pump();
    await tapUntil('Banda Aceh (Aceh)', find.text('Banda Aceh (Aceh), Indonesia'));
    // Step 3: phone profile, skipped. Step 4: clean, then save.
    await tapUntil('Next', find.text('Skip'));
    await tapUntil('Skip', find.text('Remove metadata (2 files)'));
    await tapUntil('Remove metadata (2 files)', find.text('Save'));
    await tapUntil('Save',
        find.text('2 file(s) saved to the gallery with location Banda Aceh (Aceh).'));
    expect(saved.keys, unorderedEquals(['putVideo', 'putImage']));
    expect(saved['putImage'], contains('GPS location'));
  });
}
