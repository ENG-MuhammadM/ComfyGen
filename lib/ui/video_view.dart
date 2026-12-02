import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Plays a generated video (looping, with controls).
class VideoView extends StatefulWidget {
  const VideoView({super.key, required this.bytes, required this.filename});
  final Uint8List bytes;
  final String filename;

  @override
  State<VideoView> createState() => _VideoViewState();
}

class _VideoViewState extends State<VideoView> {
  late final Player _player = Player();
  late final VideoController _controller = VideoController(_player);

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final dir = await Directory.systemTemp.createTemp('comfygen');
    final file = File('${dir.path}${Platform.pathSeparator}${widget.filename}');
    await file.writeAsBytes(widget.bytes);
    await _player.setPlaylistMode(PlaylistMode.single);
    await _player.open(Media(file.uri.toString()));
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Video(controller: _controller, fit: BoxFit.contain);
}
