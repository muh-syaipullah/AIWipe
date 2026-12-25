import 'dart:isolate';

import 'cleaner.dart';
import 'images.dart';

// Closure untuk Isolate.run sengaja dibuat di fungsi tingkat atas. Jika dibuat
// di dalam State, closure ikut membawa objek tampilan yang tidak bisa dikirim
// ke isolate lain.

Future<Set<String>> scanInBackground(String path) =>
    Isolate.run(() => scanFile(path));

Future<String?> cameraInBackground(String path) =>
    Isolate.run(() => cameraName(path));

Future<CameraData?> profileInBackground(String path) =>
    Isolate.run(() => cameraProfile(path));

Future<Set<String>> cleanInBackground(String input, String output) =>
    Isolate.run(() => cleanFile(input, output));

Future<bool> addDataInBackground(
        String original, String cleaned, String output,
        {double? lat,
            double? lon,
            bool keepCamera = false,
            CameraData? profile}) =>
    Isolate.run(() => addChosenData(original, cleaned, output,
        lat: lat, lon: lon, keepCamera: keepCamera, profile: profile));
