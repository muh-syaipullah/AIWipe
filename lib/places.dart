import 'dart:convert';

import 'package:flutter/services.dart';

/// A region's centre point, not an exact address.
class Place {
  const Place(this.name, this.country, this.lat, this.lon);
  final String name, country;
  final double lat, lon;
}

class Country {
  const Country(this.name, this.code, this.regions);
  final String name, code;
  final List<Place> regions;

  /// Flag emoji built from the ISO 3166 alpha-2 code.
  String get flag => code.length != 2
      ? ''
      : String.fromCharCodes(
          code.toUpperCase().codeUnits.map((c) => 0x1F1E6 + c - 0x41));
}

/// Parses the compact list in `assets/places.json`:
/// `[name, iso2, lat, lon, [[region, lat, lon], ...]]`.
List<Country> parseCountries(String source) => [
      for (final c in jsonDecode(source) as List)
        Country(c[0] as String, c[1] as String, [
          for (final r in c[4] as List)
            Place(r[0] as String, c[0] as String, (r[1] as num).toDouble(),
                (r[2] as num).toDouble()),
        ]),
    ];

Future<List<Country>> loadCountries() async =>
    parseCountries(await rootBundle.loadString('assets/places.json'));
