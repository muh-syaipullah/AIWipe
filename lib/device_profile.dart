import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'engine/images.dart';
import 'engine/jobs.dart';

/// Phones that can be recorded as the capturing device. Optional: while
/// tidak dipilih, aplikasi tidak menambahkan data kamera apa pun.
const phonePresets = [
  ('Samsung', 'Galaxy S24'),
  ('Samsung', 'Galaxy A54 5G'),
  ('Apple', 'iPhone 15 Pro'),
  ('Apple', 'iPhone 13'),
  ('Google', 'Pixel 8'),
  ('Xiaomi', '23127PN0CG'),
  ('OPPO', 'CPH2557'),
  ('vivo', 'V2318'),
  ('realme', 'RMX3771'),
  ('Motorola', 'moto g84 5G'),
];

/// Menyimpan profil agar tetap berlaku setelah aplikasi ditutup.
class ProfileStore {
  Future<File> _file() async => File(p.join(
      (await getApplicationSupportDirectory()).path, 'profil_ponsel.json'));

  Future<CameraData?> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return null;
      return CameraData.fromJson(jsonDecode(await f.readAsString()));
    } catch (_) {
      return null; // file rusak: anggap belum ada profil
    }
  }

  Future<void> save(CameraData? profile) async {
    final f = await _file();
    if (profile == null) {
      if (await f.exists()) await f.delete();
    } else {
      await f.writeAsString(jsonEncode(profile.toJson()));
    }
  }
}

/// Mengambil foto contoh dari kamera atau galeri; mengembalikan path-nya.
typedef PickSample = Future<String?> Function({required bool camera});

Future<String?> pickSample({required bool camera}) async {
  final f = await ImagePicker().pickImage(
      source: camera ? ImageSource.camera : ImageSource.gallery);
  return f?.path;
}

/// Hasil sheet: [clear] berarti profil dimatikan; null berarti dibatalkan.
class ProfileChoice {
  const ProfileChoice(this.profile);
  final CameraData? profile;
}

class ProfileSheet extends StatefulWidget {
  const ProfileSheet({super.key, this.current, this.pick = pickSample});
  final CameraData? current;
  final PickSample pick;

  @override
  State<ProfileSheet> createState() => _ProfileSheetState();
}

class _ProfileSheetState extends State<ProfileSheet> {
  String? _error;
  bool _busy = false;

  Future<void> _sample({required bool camera}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final path = await widget.pick(camera: camera);
      if (path == null) return;
      final data = await profileInBackground(path);
      if (!mounted) return;
      if (data == null) {
        setState(() => _error = 'This photo has no camera make/model. '
            'Try another photo, or pick from the list.');
      } else {
        Navigator.pop(context, ProfileChoice(data));
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    return SingleChildScrollView(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('Phone profile', style: Theme.of(context).textTheme.titleLarge),
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 8, 24, 8),
          child: Text(
              'Optional. Take one photo with your phone or pick an existing '
              'profile. That phone\'s make and model is written to every '
              'photo and video (MP4, MOV, M4V, 3GP) you save afterwards.',
              textAlign: TextAlign.center),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(_error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        if (current != null)
          ListTile(
            leading: const Icon(Icons.phone_android),
            title: Text('Active: ${current.label}'),
            trailing: TextButton(
                onPressed: () => Navigator.pop(context, const ProfileChoice(null)),
                child: const Text('Turn off')),
          ),
        ListTile(
          enabled: !_busy,
          leading: const Icon(Icons.photo_camera_outlined),
          title: const Text('Take a photo with this phone'),
          onTap: () => _sample(camera: true),
        ),
        ListTile(
          enabled: !_busy,
          leading: const Icon(Icons.photo_library_outlined),
          title: const Text('Pick an existing photo'),
          subtitle: const Text('An original photo that still has camera data'),
          onTap: () => _sample(camera: false),
        ),
        const Divider(height: 1),
        for (final (make, model) in phonePresets)
          ListTile(
            leading: const Icon(Icons.smartphone_outlined),
            title: Text('$make $model'),
            onTap: () => Navigator.pop(
                context, ProfileChoice(CameraData.preset(make, model))),
          ),
      ]),
    );
  }
}
