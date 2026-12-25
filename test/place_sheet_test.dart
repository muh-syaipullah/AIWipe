import 'dart:io';

import 'package:aiwipe/place_sheet.dart';
import 'package:aiwipe/places.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the bundled world list is complete and valid', () {
    final all = parseCountries(File('assets/places.json').readAsStringSync());
    expect(all.length, greaterThan(200));
    for (final c in all) {
      expect(c.regions, isNotEmpty, reason: c.name);
      for (final r in c.regions) {
        expect(r.lat, inInclusiveRange(-90, 90), reason: '${c.name}/${r.name}');
        expect(r.lon, inInclusiveRange(-180, 180),
            reason: '${c.name}/${r.name}');
      }
    }
    final names = all.map((c) => c.name);
    expect(names, containsAll(['Indonesia', 'Japan', 'Brazil', 'Kenya']));
    expect(all.firstWhere((c) => c.code == 'ID').flag, '🇮🇩');
  });

  testWidgets('pick a country, then a region', (tester) async {
    PlaceChoice? choice;
    const countries = [
      Country('Indonesia', 'ID', [
        Place('Bandung (Jawa Barat)', 'Indonesia', -6.914, 107.610),
        Place('Medan (Sumatera Utara)', 'Indonesia', 3.595, 98.672),
      ]),
      Country('Japan', 'JP', [Place('Tokyo', 'Japan', 35.68, 139.69)]),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () async => choice = await showModalBottomSheet(
                context: c,
                isScrollControlled: true,
                builder: (_) => const PlaceSheet(
                    countries: countries, cameras: {'Motorola test'})),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('No location'), findsOneWidget);
    expect(find.text('Japan'), findsOneWidget);
    await tester.tap(find.text('Keep original camera data'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'indo');
    await tester.pump();
    expect(find.text('Japan'), findsNothing);
    await tester.tap(find.text('Indonesia'));
    await tester.pumpAndSettle();
    expect(find.text('Medan (Sumatera Utara)'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'bandung');
    await tester.pump();
    expect(find.text('Medan (Sumatera Utara)'), findsNothing);
    await tester.tap(find.text('Bandung (Jawa Barat)'));
    await tester.pumpAndSettle();
    expect(choice?.place?.country, 'Indonesia');
    expect(choice?.place?.lat, closeTo(-6.914, 0.001));
    expect(choice?.keepCamera, isTrue);
  });
}
