import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:gal/gal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

String _mimeFor(String filename) => filename.toLowerCase().endsWith('.webp')
    ? 'image/webp'
    : filename.toLowerCase().endsWith('.jpg')
    ? 'image/jpeg'
    : 'image/png';

/// Saves to Photos on iPhone/iPad, or asks for a location on desktop.
/// Returns a short message for the user, or null if cancelled.
Future<String?> saveImage(Uint8List bytes, String filename) async {
  if (Platform.isIOS || Platform.isAndroid) {
    if (!await Gal.hasPermission() && !await Gal.requestPermission()) {
      return 'Allow photo access in Settings to save images.';
    }
    await Gal.putImageBytes(bytes, name: filename.replaceAll(RegExp(r'\.\w+$'), ''));
    return 'Saved to Photos';
  }
  final location = await getSaveLocation(
    suggestedName: filename,
    acceptedTypeGroups: const [
      XTypeGroup(label: 'Images', extensions: ['png', 'jpg', 'webp']),
    ],
  );
  if (location == null) return null;
  await File(location.path).writeAsBytes(bytes);
  return 'Saved to ${location.path}';
}

Future<void> shareImage(BuildContext context, Uint8List bytes, String filename) async {
  final box = context.findRenderObject() as RenderBox?;
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile.fromData(bytes, name: filename, mimeType: _mimeFor(filename))],
      fileNameOverrides: [filename],
      sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    ),
  );
}
