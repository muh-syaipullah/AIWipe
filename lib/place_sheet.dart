import 'package:flutter/material.dart';

import 'places.dart';

/// The user's choice; a null [place] means "No location".
class PlaceChoice {
  const PlaceChoice(this.place, {this.keepCamera = false});
  final Place? place;
  final bool keepCamera;
}

class PlaceSheet extends StatefulWidget {
  const PlaceSheet(
      {super.key,
      required this.countries,
      this.cameras = const {},
      this.keepCamera = false});

  final List<Country> countries;

  /// Whether the camera switch starts on.
  final bool keepCamera;

  /// Cameras found in the original photos; empty hides the option.
  final Set<String> cameras;

  @override
  State<PlaceSheet> createState() => _PlaceSheetState();
}

class _PlaceSheetState extends State<PlaceSheet> {
  String _query = '';
  late bool _keepCamera = widget.keepCamera;
  Country? _country;

  void _choose(Place? place) =>
      Navigator.pop(context, PlaceChoice(place, keepCamera: _keepCamera));

  void _open(Country? c) => setState(() {
        _country = c;
        _query = '';
      });

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final country = _country;
    final countries = widget.countries
        .where((x) => x.name.toLowerCase().contains(q))
        .toList();
    final regions = country == null
        ? const <Place>[]
        : country.regions
            .where((x) => x.name.toLowerCase().contains(q))
            .toList();
    final empty = country == null ? countries.isEmpty : regions.isEmpty;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(children: [
        if (widget.cameras.isNotEmpty)
          SwitchListTile(
            secondary: const Icon(Icons.photo_camera_outlined),
            title: const Text('Keep original camera data'),
            subtitle: Text(widget.cameras.join(', ')),
            value: _keepCamera,
            onChanged: (v) => setState(() => _keepCamera = v),
          ),
        Row(children: [
          if (country != null)
            IconButton(
                tooltip: 'Back to countries',
                onPressed: () => _open(null),
                icon: const Icon(Icons.arrow_back)),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(left: country == null ? 16 : 0),
              child: Text(
                  country == null ? 'Choose a country' : country.name,
                  style: Theme.of(context).textTheme.titleLarge),
            ),
          ),
        ]),
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            key: ValueKey(country?.code),
            onChanged: (v) => setState(() => _query = v),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: country == null ? 'Search country' : 'Search region',
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.location_off_outlined),
          title: const Text('No location'),
          subtitle: const Text('Best for privacy'),
          onTap: () => _choose(null),
        ),
        const Divider(height: 1),
        Expanded(
          child: empty
              ? Center(
                  child: Text(country == null
                      ? 'Country not found'
                      : 'Place not found'))
              : country == null
                  ? ListView.builder(
                      itemCount: countries.length,
                      itemBuilder: (_, i) => ListTile(
                        leading: Text(countries[i].flag,
                            style: const TextStyle(fontSize: 24)),
                        title: Text(countries[i].name),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _open(countries[i]),
                      ),
                    )
                  : ListView.builder(
                      itemCount: regions.length,
                      itemBuilder: (_, i) => ListTile(
                        leading: const Icon(Icons.place_outlined),
                        title: Text(regions[i].name),
                        onTap: () => _choose(regions[i]),
                      ),
                    ),
        ),
      ]),
    );
  }
}
