import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

class ComfyException implements Exception {
  ComfyException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// What the server told us about itself.
class ServerInfo {
  ServerInfo({required this.version, required this.device});
  final String version;
  final String device;
}

/// One image produced by ComfyUI.
class ComfyImage {
  ComfyImage({required this.filename, required this.bytes, this.subfolder = '', this.type = 'output'});
  final String filename;
  final String subfolder;
  final String type;
  final Uint8List bytes;
}

/// Events emitted while a prompt runs.
sealed class GenerationEvent {}

class QueuedEvent extends GenerationEvent {
  QueuedEvent(this.promptId);
  final String promptId;
}

class StageEvent extends GenerationEvent {
  StageEvent(this.label);
  final String label;
}

class ProgressEvent extends GenerationEvent {
  ProgressEvent(this.value, this.max);
  final int value;
  final int max;
  double get fraction => max == 0 ? 0 : value / max;
}

class PreviewEvent extends GenerationEvent {
  PreviewEvent(this.bytes);
  final Uint8List bytes;
}

class DoneEvent extends GenerationEvent {
  DoneEvent(this.images);
  final List<ComfyImage> images;
}

/// Small client for the ComfyUI HTTP + websocket API.
class ComfyClient {
  ComfyClient(this.baseUri, {http.Client? httpClient}) : _http = httpClient ?? http.Client(), clientId = _newClientId();

  final Uri baseUri;
  final String clientId;
  final http.Client _http;
  String? _runningPromptId;

  static const _timeout = Duration(seconds: 15);

  /// Turns what a person types ("100.64.0.5", "mypc.tailnet.ts.net:8188",
  /// "http://mypc:8188/") into a base URI. Port defaults to 8188.
  static Uri parseAddress(String input) {
    var text = input.trim();
    if (text.isEmpty) throw ComfyException('Enter the server address.');
    if (!text.contains('://')) text = 'http://$text';
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) {
      throw ComfyException('"$input" is not a valid address.');
    }
    final hasPort =
        RegExp(r'^[a-z]+://[^/]*:\d+', caseSensitive: false).hasMatch(text) ||
        RegExp(r'^[a-z]+://\[[^\]]+\]:\d+', caseSensitive: false).hasMatch(text);
    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 8188),
      path: path,
    );
  }

  Uri _api(String path, [Map<String, String>? query]) {
    final q = path.indexOf('?');
    if (q >= 0) {
      query = {...Uri.splitQueryString(path.substring(q + 1)), ...?query};
      path = path.substring(0, q);
    }
    return baseUri.replace(path: '${baseUri.path}$path', queryParameters: query);
  }

  Uri get _wsUri => baseUri.replace(
    scheme: baseUri.scheme == 'https' ? 'wss' : 'ws',
    path: '${baseUri.path}/ws',
    queryParameters: {'clientId': clientId},
  );

  Future<dynamic> _getJson(String path) async {
    final http.Response res;
    try {
      res = await _http.get(_api(path)).timeout(_timeout);
    } on TimeoutException {
      throw ComfyException('The server did not answer in time. Is the PC on and Tailscale connected?');
    } catch (e) {
      throw ComfyException('Could not reach the server ($e). Check the address and that Tailscale is connected.');
    }
    if (res.statusCode != 200) {
      throw ComfyException('Server returned ${res.statusCode} for $path');
    }
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  /// Checks the connection and returns basic info.
  Future<ServerInfo> ping() async {
    final stats = await _getJson('/system_stats') as Map<String, dynamic>;
    final system = (stats['system'] as Map?) ?? const {};
    final devices = (stats['devices'] as List?) ?? const [];
    final device = devices.isNotEmpty ? '${(devices.first as Map)['name'] ?? ''}' : '';
    return ServerInfo(
      version: '${system['comfyui_version'] ?? 'unknown'}',
      device: device.replaceFirst(RegExp(r'^cuda:\d+\s*'), '').replaceAll(RegExp(r'\s*:\s*cudaMallocAsync'), ''),
    );
  }

  /// The values a combo input accepts, e.g. all checkpoint file names.
  Future<List<String>> comboOptions(String nodeClass, String input) async {
    final info = await _getJson('/object_info/$nodeClass') as Map<String, dynamic>;
    final node = info[nodeClass] as Map<String, dynamic>?;
    if (node == null) return const [];
    final inputs = node['input'] as Map<String, dynamic>? ?? const {};
    final spec = (inputs['required'] as Map?)?[input] ?? (inputs['optional'] as Map?)?[input];
    return parseComboSpec(spec);
  }

  /// Handles both the classic `[[a, b, c]]` and newer `["COMBO", {"options": [...]}]` forms.
  static List<String> parseComboSpec(Object? spec) {
    if (spec is! List || spec.isEmpty) return const [];
    final first = spec.first;
    if (first is List) return first.map((e) => '$e').toList();
    if (first == 'COMBO' && spec.length > 1 && spec[1] is Map) {
      final opts = (spec[1] as Map)['options'];
      if (opts is List) return opts.map((e) => '$e').toList();
    }
    return const [];
  }

  Future<List<String>> checkpoints() => comboOptions('CheckpointLoaderSimple', 'ckpt_name');

  /// Queues [workflow] and reports progress until images are ready.
  Stream<GenerationEvent> generate(Map<String, dynamic> workflow) {
    final controller = StreamController<GenerationEvent>();
    _run(workflow, controller).then(
      (_) => controller.close(),
      onError: (Object e, StackTrace st) {
        controller.addError(e is ComfyException ? e : ComfyException('$e'), st);
        controller.close();
      },
    );
    return controller.stream;
  }

  Future<void> _run(Map<String, dynamic> workflow, StreamController<GenerationEvent> out) async {
    WebSocketChannel? ws;
    StreamSubscription? wsSub;
    Timer? poller;
    final finished = Completer<void>();
    String? promptId;
    final earlyMessages = <Object?>[];

    void fail(String msg) {
      if (!finished.isCompleted) finished.completeError(ComfyException(msg));
    }

    void succeed() {
      if (!finished.isCompleted) finished.complete();
    }

    void handleWs(Object? message) {
      if (promptId == null) {
        earlyMessages.add(message);
        return;
      }
      if (message is List<int>) {
        final bytes = Uint8List.fromList(message);
        // Binary frame: 4-byte event type (1 = preview), 4-byte format, image.
        if (bytes.length > 8 && ByteData.sublistView(bytes).getUint32(0) == 1) {
          out.add(PreviewEvent(Uint8List.sublistView(bytes, 8)));
        }
        return;
      }
      if (message is! String) return;
      final Map<String, dynamic> msg;
      try {
        msg = jsonDecode(message) as Map<String, dynamic>;
      } catch (_) {
        return;
      }
      final data = (msg['data'] as Map?)?.cast<String, dynamic>() ?? const {};
      final forUs = data['prompt_id'] == null || data['prompt_id'] == promptId;
      switch (msg['type']) {
        case 'progress' when forUs:
          out.add(ProgressEvent((data['value'] as num).toInt(), (data['max'] as num).toInt()));
        case 'executing' when data['prompt_id'] == promptId:
          final node = data['node'];
          if (node == null) {
            succeed();
          } else {
            out.add(StageEvent(_stageLabel(workflow, '$node')));
          }
        case 'execution_success' when data['prompt_id'] == promptId:
          succeed();
        case 'execution_error' when data['prompt_id'] == promptId:
          fail('ComfyUI error in ${data['node_type'] ?? 'a node'}: ${data['exception_message'] ?? 'unknown error'}');
        case 'execution_interrupted' when data['prompt_id'] == promptId:
          fail('Cancelled.');
      }
    }

    try {
      // 1. Websocket for live progress (optional: we also poll /history).
      try {
        ws = WebSocketChannel.connect(_wsUri);
        await ws.ready.timeout(const Duration(seconds: 6));
        wsSub = ws.stream.listen(handleWs, onError: (_) {}, cancelOnError: false);
      } catch (_) {
        ws = null;
      }

      // 2. Queue the prompt.
      out.add(StageEvent('Sending to server'));
      final http.Response res;
      try {
        res = await _http
            .post(
              _api('/prompt'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'prompt': workflow, 'client_id': clientId}),
            )
            .timeout(_timeout);
      } on TimeoutException {
        throw ComfyException('The server did not answer in time.');
      }
      final body = _tryJson(res.bodyBytes);
      if (res.statusCode != 200) {
        throw ComfyException(_describePromptError(body, res.statusCode));
      }
      final id = '${(body as Map)['prompt_id']}';
      promptId = id;
      _runningPromptId = id;
      out.add(QueuedEvent(id));
      out.add(StageEvent('Waiting in queue'));
      earlyMessages.forEach(handleWs);
      earlyMessages.clear();

      // 3. Poll history as a safety net (and as the only signal without ws).
      poller = Timer.periodic(Duration(milliseconds: ws == null ? 1000 : 2500), (_) async {
        try {
          final entry = await _historyEntry(id);
          if (entry == null) return;
          final status = (entry['status'] as Map?) ?? const {};
          if (status['status_str'] == 'error') {
            fail(_historyError(status));
          } else if (status['completed'] == true || ((entry['outputs'] as Map?)?.isNotEmpty ?? false)) {
            succeed();
          }
        } catch (_) {
          /* transient; keep polling */
        }
      });

      await finished.future;

      // 4. Collect output images.
      out.add(StageEvent('Downloading image'));
      final entry = await _historyEntry(id);
      if (entry == null) throw ComfyException('Finished, but the server has no record of the result.');
      final images = await _downloadOutputs(entry);
      if (images.isEmpty) {
        throw ComfyException('The workflow finished but produced no image. Does it end with a Save Image node?');
      }
      out.add(DoneEvent(images));
    } finally {
      _runningPromptId = null;
      poller?.cancel();
      await wsSub?.cancel();
      await ws?.sink.close();
    }
  }

  Future<Map<String, dynamic>?> _historyEntry(String promptId) async {
    final hist = await _getJson('/history/$promptId');
    if (hist is Map && hist[promptId] is Map) return (hist[promptId] as Map).cast<String, dynamic>();
    return null;
  }

  Future<List<ComfyImage>> _downloadOutputs(Map<String, dynamic> entry) async {
    final outputs = (entry['outputs'] as Map?) ?? const {};
    final refs = <Map>[];
    for (final o in outputs.values) {
      final imgs = (o as Map?)?['images'];
      if (imgs is List) refs.addAll(imgs.whereType<Map>());
    }
    // Prefer saved outputs; fall back to temp previews.
    final saved = refs.where((r) => r['type'] == 'output').toList();
    final chosen = saved.isNotEmpty ? saved : refs;
    final result = <ComfyImage>[];
    for (final r in chosen) {
      final filename = '${r['filename']}';
      final subfolder = '${r['subfolder'] ?? ''}';
      final type = '${r['type'] ?? 'output'}';
      final res = await _http
          .get(_api('/view', {'filename': filename, 'subfolder': subfolder, 'type': type}))
          .timeout(const Duration(seconds: 60));
      if (res.statusCode == 200) {
        result.add(ComfyImage(filename: filename, subfolder: subfolder, type: type, bytes: res.bodyBytes));
      }
    }
    return result;
  }

  /// Paths (relative to the output folder) of every ComfyGen image and video, newest first.
  Future<List<String>> listGenerated() async {
    bool mine(String p) =>
        p.split('/').last.startsWith('ComfyGen') &&
        RegExp(r'\.(png|jpe?g|webp|mp4|webm)$', caseSensitive: false).hasMatch(p);
    try {
      final list = await _getJson('/internal/files/output');
      if (list is List) return [for (final p in list) '$p'.replaceAll('\\', '/')].where(mine).toList();
    } catch (_) {}
    // Older servers: fall back to the job history.
    final h = await _getJson('/history?max_items=500');
    final out = <String>[];
    if (h is Map) {
      for (final job in h.values.toList().reversed) {
        final outputs = (job as Map?)?['outputs'] as Map? ?? const {};
        for (final o in outputs.values.whereType<Map>()) {
          for (final key in ['images', 'gifs', 'videos']) {
            for (final r in (o[key] as List? ?? const []).whereType<Map>()) {
              if (r['type'] != 'output') continue;
              final sub = '${r['subfolder'] ?? ''}';
              out.add(sub.isEmpty ? '${r['filename']}' : '$sub/${r['filename']}');
            }
          }
        }
      }
    }
    return out.where(mine).toList();
  }

  /// ComfyGen outputs from ComfyUI's asset list (shared with the Mac app).
  /// Returns path -> (asset id, tags). Paths are relative to the output folder, with "/".
  Future<Map<String, (String, Set<String>)>> galleryAssets() async {
    final out = <String, (String, Set<String>)>{};
    String? after;
    for (var page = 0; page < 20; page++) {
      final q = {'include_tags': 'output', 'name_contains': 'ComfyGen', 'limit': '500', 'after': ?after};
      final j = await _getJson('/api/assets?${Uri(queryParameters: q).query}');
      final list = (j is Map ? (j['assets'] ?? j['items'] ?? j['data']) : j) as List? ?? const [];
      for (final a in list.whereType<Map>()) {
        var p = '${a['loader_path'] ?? a['name'] ?? ''}'.replaceAll('\\', '/');
        if (p.startsWith('output/')) p = p.substring(7);
        if (p.isEmpty) continue;
        out[p] = ('${a['id']}', {for (final t in a['tags'] as List? ?? const []) '$t'});
      }
      after = j is Map ? j['next_cursor'] as String? : null;
      if (after == null || after.isEmpty) break;
    }
    return out;
  }

  /// One asset record (metadata, user_metadata, job_id…).
  Future<Map<String, dynamic>> asset(String id) async {
    final j = await _getJson('/api/assets/$id');
    return j is Map<String, dynamic> ? j : {};
  }

  /// Saves ComfyGen's generation details on the asset of [filename] made by [promptId].
  /// Retries for a few seconds because the asset record may appear a little after the job ends.
  Future<bool> saveGenerationInfo(String filename, String promptId, Map<String, dynamic> info) async {
    for (var i = 0; i < 8; i++) {
      try {
        final j = await _getJson(
          '/api/assets?${Uri(queryParameters: {'include_tags': 'output', 'name_contains': filename}).query}',
        );
        final list = (j is Map ? (j['assets'] ?? j['items'] ?? j['data']) : j) as List? ?? const [];
        final hit = list.whereType<Map>().where((a) {
          final name = '${a['loader_path'] ?? a['name'] ?? ''}'.replaceAll('\\', '/').split('/').last;
          return name == filename && '${a['job_id']}' == promptId;
        }).firstOrNull;
        if (hit != null) {
          final full = await asset('${hit['id']}');
          final um = Map<String, dynamic>.from((full['user_metadata'] ?? hit['user_metadata'] ?? {}) as Map);
          um['comfygen'] = info;
          final res = await _http
              .put(
                _api('/api/assets/${hit['id']}'),
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({'user_metadata': um}),
              )
              .timeout(_timeout);
          return res.statusCode < 300;
        }
      } catch (_) {}
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return false;
  }

  /// Job timing in seconds from /api/jobs, if the server still has it.
  Future<double?> jobSeconds(String jobId) async {
    try {
      final j = await _getJson('/api/jobs/$jobId');
      final m = j is Map ? (j['job'] ?? j) as Map : const {};
      final a = m['execution_start_time'] as num?;
      final b = m['execution_end_time'] as num?;
      if (a != null && b != null && b > a) return (b - a) / 1000;
    } catch (_) {}
    return null;
  }

  /// First bytes of an output file (for the workflow embedded in videos).
  Future<Uint8List> outputHead(String path, {int bytes = 256 * 1024}) async {
    final i = path.lastIndexOf('/');
    final res = await _http
        .get(
          _api('/view', {
            'filename': path.substring(i + 1),
            'subfolder': i < 0 ? '' : path.substring(0, i),
            'type': 'output',
          }),
          headers: {'Range': 'bytes=0-${bytes - 1}'},
        )
        .timeout(const Duration(seconds: 60));
    if (res.statusCode != 200 && res.statusCode != 206) throw ComfyException('Server returned ${res.statusCode}');
    return res.bodyBytes;
  }

  /// Adds (or with [remove], removes) a tag on an asset: comfygen-pinned / comfygen-deleted.
  Future<void> tagAsset(String id, String tag, {bool remove = false}) async {
    final req = http.Request(remove ? 'DELETE' : 'POST', _api('/api/assets/$id/tags'))
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode({
        'tags': [tag],
      });
    final res = await http.Response.fromStream(await _http.send(req)).timeout(_timeout);
    if (res.statusCode >= 300) throw ComfyException('Server returned ${res.statusCode} for tag $tag');
  }

  /// Downloads one file from the output folder.
  Future<Uint8List> outputFile(String path) async {
    final i = path.lastIndexOf('/');
    final res = await _http
        .get(
          _api('/view', {
            'filename': path.substring(i + 1),
            'subfolder': i < 0 ? '' : path.substring(0, i),
            'type': 'output',
          }),
        )
        .timeout(const Duration(seconds: 120));
    if (res.statusCode != 200) throw ComfyException('Server returned ${res.statusCode} for $path');
    return res.bodyBytes;
  }

  /// Uploads an input image (for image-to-video). Returns the name to use in LoadImage.
  Future<String> uploadImage(Uint8List bytes, String filename) async {
    final req = http.MultipartRequest('POST', _api('/upload/image'))
      ..fields['type'] = 'input'
      ..fields['overwrite'] = 'true'
      ..files.add(http.MultipartFile.fromBytes('image', bytes, filename: filename));
    final res = await http.Response.fromStream(await _http.send(req).timeout(const Duration(seconds: 60)));
    if (res.statusCode != 200) throw ComfyException('Image upload failed (HTTP ${res.statusCode})');
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    final name = '${body['name']}';
    final sub = '${body['subfolder'] ?? ''}';
    return sub.isEmpty ? name : '$sub/$name';
  }

  /// GET helper for other server APIs (e.g. ComfyUI-Manager).
  Future<dynamic> getJson(String path) => _getJson(path);

  /// POST JSON helper; returns decoded body (or raw text) and throws on HTTP errors.
  Future<dynamic> postJson(String path, Object body) async {
    final res = await _http
        .post(_api(path), headers: {'Content-Type': 'application/json'}, body: jsonEncode(body))
        .timeout(_timeout);
    if (res.statusCode >= 300) throw ComfyException('Server returned ${res.statusCode} for $path: ${res.body}');
    return _tryJson(res.bodyBytes);
  }

  /// Calls the ComfyGen download helper add-on. Returns (status code, decoded body).
  Future<(int, dynamic)> helper(String path, String key, [Object? body]) async {
    final headers = {'X-ComfyGen-Key': key, 'Content-Type': 'application/json'};
    final res = body == null
        ? await _http.get(_api(path), headers: headers).timeout(_timeout)
        : await _http.post(_api(path), headers: headers, body: jsonEncode(body)).timeout(_timeout);
    return (res.statusCode, _tryJson(res.bodyBytes));
  }

  /// Stops the running job (and removes it from the queue if not started).
  Future<void> cancel() async {
    final id = _runningPromptId;
    try {
      if (id != null) {
        await _http.post(
          _api('/queue'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'delete': [id],
          }),
        );
      }
      await _http.post(_api('/interrupt'));
    } catch (_) {}
  }

  void close() => _http.close();

  static String _stageLabel(Map<String, dynamic> wf, String nodeId) {
    final type = '${(wf[nodeId] as Map?)?['class_type'] ?? ''}';
    if (type.contains('Loader')) return 'Loading model';
    if (type.contains('TextEncode')) return 'Reading prompt';
    if (type.contains('Sampler')) return 'Generating';
    if (type.contains('VAEDecode')) return 'Decoding';
    if (type.contains('Save') || type.contains('Preview')) return 'Saving';
    return 'Running $type';
  }

  static Object? _tryJson(List<int> bytes) {
    try {
      return jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return utf8.decode(bytes, allowMalformed: true);
    }
  }

  static String _describePromptError(Object? body, int code) {
    if (body is Map) {
      final parts = <String>[];
      final err = body['error'];
      if (err is Map) parts.add('${err['message'] ?? ''} ${err['details'] ?? ''}'.trim());
      final nodeErrors = body['node_errors'];
      if (nodeErrors is Map) {
        for (final ne in nodeErrors.values.whereType<Map>()) {
          final errs = ne['errors'];
          if (errs is List) {
            for (final e in errs.whereType<Map>()) {
              parts.add('${ne['class_type']}: ${e['message']} ${e['details'] ?? ''}'.trim());
            }
          }
        }
      }
      if (parts.isNotEmpty) return 'Server rejected the job: ${parts.join('; ')}';
    }
    return 'Server rejected the job (HTTP $code).';
  }

  static String _historyError(Map status) {
    final msgs = status['messages'];
    if (msgs is List) {
      for (final m in msgs) {
        if (m is List && m.length > 1 && m[0] == 'execution_error' && m[1] is Map) {
          final d = m[1] as Map;
          return 'ComfyUI error in ${d['node_type'] ?? 'a node'}: ${d['exception_message'] ?? 'unknown error'}';
        }
      }
    }
    return 'ComfyUI reported an error while running the job.';
  }

  static String _newClientId() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}
