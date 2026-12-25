import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'device_profile.dart';
import 'engine/images.dart';
import 'engine/jobs.dart';
import 'place_sheet.dart';
import 'places.dart';

final _aboutUrl = Uri.parse('https://github.com/muh-syaipullah/');

const _videoExt = {'mp4', 'mov', 'm4v', '3gp', 'webm', 'mkv'};
const _imageExt = {
  'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'heif', 'avif', //
};

enum PickSource { gallery, files }

/// Mengembalikan path salinan file yang dipilih pengguna.
typedef PickMedia = Future<List<String>> Function(PickSource source);

Future<List<String>> pickMedia(PickSource source) async {
  if (source == PickSource.gallery) {
    // Tanpa batas ukuran/kualitas, jadi file tidak dikompresi ulang.
    final files = await ImagePicker().pickMultipleMedia();
    return [for (final f in files) f.path];
  }
  final files = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: [..._imageExt, ..._videoExt],
  );
  return [for (final f in files) ?f.path];
}

void main() => runApp(const CleanerApp());

class CleanerApp extends StatelessWidget {
  const CleanerApp({super.key, this.pick = pickMedia});
  final PickMedia pick;

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF00796B), brightness: b),
          appBarTheme: const AppBarTheme(centerTitle: true),
        );
    return MaterialApp(
      title: 'AIWipe',
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: HomePage(pick: pick),
    );
  }
}

enum Status { scanning, ready, cleaning, cleaned, failed }

class MediaItem {
  MediaItem(this.path);
  final String path;
  Status status = Status.scanning;
  Set<String> found = {};
  String? error;
  String? output;
  String? camera;
  /// Pilihan lokasi yang sudah disimpan, agar tidak tersimpan dua kali.
  final savedAs = <String>{};

  String get name => p.basename(path);
  bool get isVideo =>
      _videoExt.contains(p.extension(path).replaceFirst('.', '').toLowerCase());
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.pick});
  final PickMedia pick;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _items = <MediaItem>[];
  bool _busy = false;
  final _store = ProfileStore();
  CameraData? _profile;

  @override
  void initState() {
    super.initState();
    _store.load().then((v) {
      if (mounted) setState(() => _profile = v);
    });
  }

  Future<void> _chooseProfile() async {
    final choice = await showModalBottomSheet<ProfileChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => ProfileSheet(current: _profile),
    );
    if (choice == null) return;
    await _store.save(choice.profile);
    if (!mounted) return;
    setState(() => _profile = choice.profile);
    _message(choice.profile == null
        ? 'Phone profile turned off.'
        : 'Profile ${choice.profile!.label} will be used for saved files.');
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// Menjalankan satu pekerjaan pada satu waktu dan menampilkan kegagalannya.
  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } on GalException catch (e) {
      _message(e.type == GalExceptionType.permissionDenied
          ? 'Permission to save to the gallery was denied'
          : 'Could not save to the gallery: ${e.type.name}');
    } catch (e) {
      _message('Failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick(PickSource source) => _run(() async {
        final added = <MediaItem>[];
        for (final path in await widget.pick(source)) {
          if (_items.any((i) => i.path == path)) continue;
          added.add(MediaItem(path));
        }
        if (!mounted) return;
        setState(() => _items.addAll(added));
        for (final item in added) {
          final path = item.path;
          try {
            item.found = await scanInBackground(path);
            item.camera = await cameraInBackground(path);
            item.status = Status.ready;
          } catch (e) {
            item.error = '$e';
            item.status = Status.failed;
          }
          if (mounted) setState(() {});
        }
      });

  Future<void> _clean() => _run(() async {
        final root = await getTemporaryDirectory();
        for (final item in _items.where((i) => i.status == Status.ready)) {
          setState(() => item.status = Status.cleaning);
          try {
            final dir = await Directory(p.join(root.path, 'clean'))
                .create(recursive: true)
                .then((d) => d.createTemp());
            final input = item.path;
            final output = p.join(
                dir.path,
                '${p.basenameWithoutExtension(input)}_clean'
                '${p.extension(input).toLowerCase()}');
            item.found = await cleanInBackground(input, output);
            item.output = output;
            item.status = Status.cleaned;
          } catch (e) {
            item.error = '$e';
            item.status = Status.failed;
          }
          if (mounted) setState(() {});
        }
      });

  List<MediaItem> get _done =>
      _items.where((i) => i.status == Status.cleaned).toList();

  /// Chosen before saving; saving then writes it without asking again.
  PlaceChoice _choice = const PlaceChoice(null);

  Future<void> _chooseLocation() async {
    final countries = await loadCountries();
    if (!mounted) return;
    final choice = await showModalBottomSheet<PlaceChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => PlaceSheet(
          countries: countries,
          cameras: {for (final i in _items) ?i.camera},
          keepCamera: _choice.keepCamera),
    );
    if (choice != null && mounted) setState(() => _choice = choice);
  }

  Future<void> _save() => _run(() => _saveWith(_choice));

  Future<void> _saveWith(PlaceChoice choice) async {
    final place = choice.place;
    var count = 0;
    final skipped = <String>[];
    for (final item in _done) {
      final profile = _profile;
      final keepCamera =
          profile == null && choice.keepCamera && item.camera != null;
      final key =
          '${place?.name}, ${place?.country}, $keepCamera, ${profile?.label}';
      if (item.savedAs.contains(key)) continue;
      final cleaned = item.output!;
      var path = cleaned;
      if (place != null || keepCamera || profile != null) {
        final dir = await Directory(p.dirname(cleaned)).createTemp();
        final tagged = p.join(dir.path, p.basename(cleaned));
        final original = item.path;
        final lat = place?.lat, lon = place?.lon;
        if (!await addDataInBackground(original, cleaned, tagged,
            lat: lat, lon: lon, keepCamera: keepCamera, profile: profile)) {
          skipped.add(item.name);
          continue;
        }
        path = tagged;
      }
      await (item.isVideo ? Gal.putVideo(path) : Gal.putImage(path));
      if (path != cleaned) await File(path).delete();
      item.savedAs.add(key);
      count++;
    }
    final where = place == null ? '' : ' with location ${place.name}';
    _message([
      if (count > 0) '$count file(s) saved to the gallery$where.',
      if (skipped.isNotEmpty)
        'Not saved because the format does not support the chosen data: '
            '${skipped.join(', ')}. Choose "No location" to save them.',
      if (count == 0 && skipped.isEmpty) 'All files are already saved.',
    ].join(' '));
  }

  Future<void> _share() => _run(() async {
        await SharePlus.instance.share(
            ShareParams(files: [for (final i in _done) XFile(i.output!)]));
      });

  Future<void> _reset() => _run(() async {
        final paths = [for (final i in _items) i.path];
        setState(_items.clear);
        final cache = (await getTemporaryDirectory()).path;
        // Hanya salinan di cache aplikasi yang dihapus, bukan file asli.
        for (final path in paths.where((x) => p.isWithin(cache, x))) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
        final dir = Directory(p.join(cache, 'clean'));
        if (await dir.exists()) await dir.delete(recursive: true);
      });

  void _remove(MediaItem item) => setState(() => _items.remove(item));

  /// Wizard position: 0 files, 1 location, 2 phone profile, 3 save.
  int _step = 0;

  void _go(int step) => setState(() => _step = step);

  bool get _scanning => _items.any((i) => i.status == Status.scanning);

  @override
  Widget build(BuildContext context) {
    final ready = _items.where((i) => i.status == Status.ready).length;
    final usable = _items.any(
        (i) => i.status == Status.ready || i.status == Status.cleaned);
    final step = _items.isEmpty ? 0 : _step;
    return Scaffold(
      appBar: AppBar(
        title: const Text('AIWipe'),
        actions: [
          if (_items.isNotEmpty) ...[
            PopupMenuButton<PickSource>(
              tooltip: 'Add files',
              enabled: !_busy,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              onSelected: _pick,
              itemBuilder: (_) => const [
                PopupMenuItem(
                    value: PickSource.gallery, child: Text('From gallery')),
                PopupMenuItem(value: PickSource.files, child: Text('From files')),
              ],
            ),
            IconButton(
                tooltip: 'Clear list',
                onPressed: _busy
                    ? null
                    : () {
                        _go(0);
                        _reset();
                      },
                icon: const Icon(Icons.delete_sweep_outlined)),
          ],
        ],
      ),
      body: Column(children: [
        _Steps(current: step),
        Expanded(
          child: switch (step) {
            0 => _items.isEmpty ? _empty(context) : _fileList(),
            1 => _stepPage(
                context,
                title: 'Add a location',
                text: 'Optional. Choose a country and region to write into '
                    'your saved files, or skip to save them without one.',
                card: _locationCard(context)),
            2 => _stepPage(
                context,
                title: 'Choose a phone',
                text: 'Optional. Pick the phone that captured your content. '
                    'Its make and model are written to saved photos and '
                    'videos. Skip to add nothing.',
                card: _profileCard(context)),
            _ => _reviewPage(context),
          },
        ),
      ]),
      bottomNavigationBar: Material(
        elevation: 8,
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_items.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: _bottomBar(step, ready, usable),
              ),
            TextButton(
              onPressed: () => launchUrl(_aboutUrl,
                  mode: LaunchMode.externalApplication),
              child: const Text('About'),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _bottomBar(int step, int ready, bool usable) {
    Widget back() => OutlinedButton.icon(
        style: _bigButton,
        onPressed: _busy ? null : () => _go(step - 1),
        icon: const Icon(Icons.arrow_back),
        label: const Text('Back'));
    Widget next(String label) => FilledButton(
        style: _bigButton,
        onPressed: _busy || _scanning || !usable ? null : () => _go(step + 1),
        child: Text(label));
    Widget row(Widget a, Widget b) => Row(children: [
          Expanded(child: a),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: b),
        ]);
    switch (step) {
      case 0:
        return next('Next');
      case 1:
        final set = _choice.place != null || _choice.keepCamera;
        return row(back(), next(set ? 'Next' : 'Skip'));
      case 2:
        return row(back(), next(_profile != null ? 'Next' : 'Skip'));
    }
    if (ready > 0) {
      return row(
          back(),
          FilledButton.icon(
              style: _bigButton,
              onPressed: _busy ? null : _clean,
              icon: const Icon(Icons.cleaning_services_outlined),
              label: Text('Remove metadata ($ready files)')));
    }
    return row(
        OutlinedButton.icon(
            style: _bigButton,
            onPressed: _busy || _done.isEmpty ? null : _share,
            icon: const Icon(Icons.share_outlined),
            label: const Text('Share')),
        FilledButton.icon(
            style: _bigButton,
            onPressed: _busy || _done.isEmpty ? null : _save,
            icon: const Icon(Icons.download_outlined),
            label: const Text('Save')));
  }

  static final _bigButton = FilledButton.styleFrom(
      minimumSize: const Size.fromHeight(52),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)));

  Widget _fileList() => ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        itemCount: _items.length,
        itemBuilder: (_, i) => _ItemCard(
            item: _items[i],
            onRemove: _busy ? null : () => _remove(_items[i])),
      );

  Widget _stepPage(BuildContext context,
      {required String title, required String text, required Widget card}) {
    final theme = Theme.of(context).textTheme;
    return ListView(padding: const EdgeInsets.all(24), children: [
      Text(title, style: theme.headlineSmall),
      const SizedBox(height: 8),
      Text(text),
      const SizedBox(height: 24),
      card,
    ]);
  }

  /// Last step: a summary of the choices, then the files and their results.
  Widget _reviewPage(BuildContext context) {
    final place = _choice.place;
    final theme = Theme.of(context);
    Widget line(IconData icon, String label, String value, int step) =>
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(icon),
          title: Text(label),
          subtitle: Text(value),
          trailing: TextButton(
              onPressed: _busy ? null : () => _go(step), child: const Text('Edit')),
        );
    return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), children: [
      Card(
        elevation: 0,
        color: theme.colorScheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(children: [
            line(
                Icons.place_outlined,
                'Location',
                place != null
                    ? '${place.name}, ${place.country}'
                    : _choice.keepCamera
                        ? 'None (original camera data kept)'
                        : 'None',
                1),
            line(Icons.phone_android_outlined, 'Phone profile',
                _profile?.label ?? 'None', 2),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      for (final item in _items)
        _ItemCard(
            item: item, onRemove: _busy ? null : () => _remove(item)),
    ]);
  }

  Widget _locationCard(BuildContext context) {
    final place = _choice.place;
    return _settingCard(context,
        on: place != null || _choice.keepCamera,
        icon: Icons.place,
        offIcon: Icons.place_outlined,
        title: 'Location (optional)',
        subtitle: place != null
            ? '${place.name}, ${place.country}'
            : _choice.keepCamera
                ? 'No location. Original camera data is kept'
                : 'Off. Tap to choose a country and region',
        onTap: _chooseLocation);
  }

  Widget _profileCard(BuildContext context) => _settingCard(context,
      on: _profile != null,
      icon: Icons.phone_android,
      offIcon: Icons.phone_android_outlined,
      title: 'Phone profile (optional)',
      subtitle: _profile != null
          ? '${_profile!.label} is used for saved photos and videos'
          : 'Off. Tap to choose a phone',
      onTap: _chooseProfile);

  Widget _settingCard(BuildContext context,
      {required bool on,
      required IconData icon,
      required IconData offIcon,
      required String title,
      required String subtitle,
      required VoidCallback onTap}) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: on ? colors.primaryContainer : colors.surfaceContainerHigh,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        enabled: !_busy,
        leading: Icon(on ? icon : offIcon,
            color: on ? colors.onPrimaryContainer : null),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }

  Widget _empty(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(children: [
          Icon(Icons.shield_outlined,
              size: 72, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 16),
          Text('Clean your photos and videos',
              style: text.headlineSmall, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          const Text(
            'Removes EXIF, GPS location, XMP, IPTC, and C2PA without reducing '
            'quality. Files are processed on this device and originals are never changed.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
              style: _bigButton,
              onPressed: _busy ? null : () => _pick(PickSource.gallery),
              icon: const Icon(Icons.photo_library_outlined),
              label: const Text('Choose from gallery')),
          const SizedBox(height: 8),
          OutlinedButton.icon(
              style: _bigButton,
              onPressed: _busy ? null : () => _pick(PickSource.files),
              icon: const Icon(Icons.folder_open_outlined),
              label: const Text('Choose from files')),
        ]),
      ),
    );
  }
}

/// Wizard indicator: Files → Location → Phone → Finish.
class _Steps extends StatelessWidget {
  const _Steps({required this.current});
  final int current;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const labels = ['Files', 'Location', 'Phone', 'Finish'];
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
      child: Row(children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0)
            Expanded(
                child: Divider(
                    color: i <= current ? colors.primary : colors.outlineVariant)),
          CircleAvatar(
            radius: 12,
            backgroundColor:
                i <= current ? colors.primary : colors.surfaceContainerHighest,
            child: i < current
                ? Icon(Icons.check, size: 14, color: colors.onPrimary)
                : Text('${i + 1}',
                    style: TextStyle(
                        fontSize: 12,
                        color: i == current
                            ? colors.onPrimary
                            : colors.onSurfaceVariant)),
          ),
          if (i == current) ...[
            const SizedBox(width: 6),
            Text(labels[i],
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(fontWeight: FontWeight.bold)),
          ],
          if (i < labels.length - 1) const SizedBox(width: 6),
        ],
      ]),
    );
  }
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({required this.item, this.onRemove});
  final MediaItem item;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final none = item.found.isEmpty;
    final label = switch (item.status) {
      Status.scanning => 'Scanning…',
      Status.cleaning => 'Cleaning…',
      Status.failed => item.error ?? 'Failed',
      Status.ready =>
        none ? 'No known metadata found' : 'Metadata found:',
      Status.cleaned => none
          ? 'Already clean'
          : 'Metadata removed${item.savedAs.isNotEmpty ? ' and file saved' : ''}:',
    };
    final showChips =
        !none && (item.status == Status.ready || item.status == Status.cleaned);
    final removable =
        item.status == Status.ready || item.status == Status.failed;
    return Card(
      elevation: 0,
      color: item.status == Status.cleaned
          ? colors.primaryContainer.withValues(alpha: 0.5)
          : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox.square(
              dimension: 64,
              child: item.isVideo
                  ? _icon(colors, Icons.movie_outlined)
                  : Image.file(File(item.path),
                      fit: BoxFit.cover,
                      cacheWidth: 192,
                      errorBuilder: (_, _, _) =>
                          _icon(colors, Icons.image_outlined)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(label,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color:
                          item.status == Status.failed ? colors.error : null)),
              if (showChips) ...[
                const SizedBox(height: 8),
                Wrap(spacing: 6, runSpacing: 4, children: [
                  for (final f in item.found)
                    Chip(
                      label: Text(f),
                      visualDensity: VisualDensity.compact,
                      labelStyle: Theme.of(context).textTheme.bodySmall,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                ]),
              ],
            ]),
          ),
          const SizedBox(width: 8),
          switch (item.status) {
            Status.scanning || Status.cleaning => const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2)),
            Status.cleaned => Icon(Icons.check_circle, color: colors.primary),
            _ => removable
                ? InkResponse(
                    onTap: onRemove,
                    radius: 20,
                    child: Icon(Icons.close, color: colors.onSurfaceVariant))
                : const SizedBox.shrink(),
          },
        ]),
      ),
    );
  }

  Widget _icon(ColorScheme c, IconData i) => ColoredBox(
      color: c.surfaceContainerHighest,
      child: Icon(i, color: c.onSurfaceVariant));
}
