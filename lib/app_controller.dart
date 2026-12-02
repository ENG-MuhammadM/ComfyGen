import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'comfy/comfy_client.dart';
import 'comfy/recipes.dart';
import 'comfy/workflow.dart';

enum ConnectionStatus { notConfigured, connecting, connected, failed }

class GeneratedImage {
  GeneratedImage({
    required this.bytes,
    required this.prompt,
    required this.filename,
    required this.createdAt,
    this.seed,
    this.took,
  });
  final int? seed;
  final Duration? took;

  String get tookLabel {
    final t = took;
    if (t == null) return '';
    final m = t.inMinutes;
    final sec = t.inSeconds % 60;
    return '${(t.inMilliseconds / 60000).toStringAsFixed(2)} min ($m:${sec.toString().padLeft(2, '0')})';
  }

  final Uint8List bytes;
  bool get isVideo => RegExp(r'\.(mp4|webm|mov|mkv)$', caseSensitive: false).hasMatch(filename);
  final String prompt;
  final String filename;
  final DateTime createdAt;
}

/// Holds settings, the server connection and generation state.
class AppController extends ChangeNotifier {
  late SharedPreferences _prefs;

  // Settings (persisted)
  String serverAddress = '';
  String helperKey = '';

  void setHelperKey(String k) {
    helperKey = k.trim();
    _prefs.setString('helperKey', helperKey);
  }

  String? checkpoint;
  AspectChoice aspect = AspectChoice.square;
  String negativePrompt = '';
  int? stepsOverride;
  double? cfgOverride;
  bool useCustomWorkflow = false;
  String customWorkflowJson = '';
  String lastPrompt = '';
  bool fixedSeed = false;
  int seedValue = 42;
  double sidePanelWidth = 400;
  bool videoMode = false;
  double? megapixels; // null = model default
  double videoSeconds = 3;
  String? _imageModel;
  String? _videoModel;

  // Connection
  ComfyClient? _client;
  ComfyClient? get client => _client;
  Set<String> serverFileNames = {};
  ServerFiles serverFiles = ServerFiles();
  Map<String, List<String>> serverFolders = {};
  ConnectionStatus status = ConnectionStatus.notConfigured;
  String? connectionError;
  ServerInfo? serverInfo;
  List<String> checkpoints = const []; // models for the current mode
  List<String> imageModels = const [];
  List<String> videoModels = const [];
  ServerAssets assets = const ServerAssets();
  String vae = 'auto';
  List<String> samplers = const [];
  List<String> schedulers = const [];

  // Generation
  bool generating = false;
  String stage = '';
  double? progress; // null = indeterminate
  Uint8List? preview;
  String? generationError;
  final List<GeneratedImage> results = [];
  GeneratedImage? selected;

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    serverAddress = _prefs.getString('server') ?? '';
    helperKey = _prefs.getString('helperKey') ?? '';
    _imageModel = _prefs.getString('checkpoint');
    _videoModel = _prefs.getString('videoModel');
    videoMode = _prefs.getBool('videoMode') ?? false;
    megapixels = _prefs.getDouble('megapixels');
    videoSeconds = _prefs.getDouble('videoSeconds') ?? 3;
    checkpoint = videoMode ? _videoModel : _imageModel;
    aspect = AspectChoice.values[(_prefs.getInt('aspect') ?? 0).clamp(0, AspectChoice.values.length - 1)];
    negativePrompt = _prefs.getString('negative') ?? '';
    stepsOverride = _prefs.getInt('steps');
    cfgOverride = _prefs.getDouble('cfg');
    useCustomWorkflow = _prefs.getBool('useCustom') ?? false;
    customWorkflowJson = _prefs.getString('customJson') ?? '';
    lastPrompt = _prefs.getString('lastPrompt') ?? '';
    vae = _prefs.getString('vae') ?? 'auto';
    fixedSeed = _prefs.getBool('fixedSeed') ?? false;
    seedValue = _prefs.getInt('seedValue') ?? 42;
    sidePanelWidth = _prefs.getDouble('panelWidth') ?? 400;
    if (serverAddress.isNotEmpty) unawaited(connect());
  }

  ModelPreset? get preset {
    final r = checkpoint == null ? null : recipeFor(checkpoint!);
    if (r != null) {
      return ModelPreset(family: r.label, baseSize: 1024, steps: r.steps, cfg: r.cfg, sampler: '', scheduler: '');
    }
    return _classicPreset;
  }

  /// Width × height the next job will use.
  (int, int) get outputSize {
    final r = checkpoint == null ? null : recipeFor(checkpoint!);
    if (r != null) return aspect.size(megapixels ?? r.megapixels);
    return (preset ?? ModelPreset.forCheckpoint('')).sizeFor(aspect, megapixels);
  }

  bool get usingRecipe => checkpoint != null && recipeFor(checkpoint!) != null;

  ModelPreset? get _classicPreset => checkpoint == null
      ? null
      : ModelPreset.forCheckpoint(checkpoint!.startsWith(unetPrefix) ? 'flux ${checkpoint!}' : checkpoint!);

  /// Connects to the server and discovers models / samplers.
  Future<bool> connect([String? address]) async {
    if (address != null) {
      serverAddress = address.trim();
      await _prefs.setString('server', serverAddress);
    }
    _client?.close();
    _client = null;
    connectionError = null;
    serverInfo = null;
    if (serverAddress.isEmpty) {
      status = ConnectionStatus.notConfigured;
      notifyListeners();
      return false;
    }
    status = ConnectionStatus.connecting;
    notifyListeners();
    try {
      final client = ComfyClient(ComfyClient.parseAddress(serverAddress));
      serverInfo = await client.ping();
      final results = await Future.wait([
        client.checkpoints(),
        client.comboOptions('KSampler', 'sampler_name'),
        client.comboOptions('KSampler', 'scheduler'),
        client.comboOptions('UNETLoader', 'unet_name'),
        client.comboOptions('VAELoader', 'vae_name'),
        client.comboOptions('CLIPLoader', 'clip_name'),
        client.comboOptions('LoraLoaderModelOnly', 'lora_name'),
        client.comboOptions('CLIPVisionLoader', 'clip_name'),
        client.comboOptions('UpscaleModelLoader', 'model_name'),
        client.comboOptions('LatentUpscaleModelLoader', 'model_name'),
      ]);
      serverFolders = {
        'checkpoints': results[0],
        'diffusion_models': results[3],
        'vae': results[4],
        'text_encoders': results[5],
        'loras': results[6],
        'clip_vision': results[7],
        'upscale_models': results[8],
        'latent_upscale_models': results[9],
      };
      final files = serverFiles = ServerFiles(
        ckpt: results[0],
        unet: results[3],
        vae: results[4],
        clip: results[5],
        lora: results[6],
      );
      serverFileNames = {
        for (final l in [results[0], ...results.skip(3)]) ...l.map((f) => f.split(RegExp(r'[\\/]')).last),
      };
      final ready = recipes.where((r) => r.availableOn(files)).toList();
      final used = ServerFiles.usedBy(ready);
      assets = ServerAssets(vaes: results[4], textEncoders: results[5]);
      final usable = results[0].where((c) => isImageGenerationModel(c) && !used.contains(c)).toList()
        ..sort((a, b) => modelLabel(a).toLowerCase().compareTo(modelLabel(b).toLowerCase()));
      final fluxUnets = results[3]
          .where((u) => u.toLowerCase().contains('flux1') && !used.contains(u))
          .map((u) => '$unetPrefix$u');
      // Tested recipes first, then any classic checkpoints.
      imageModels = [...ready.where((r) => !r.video).map((r) => r.modelId), ...usable, ...fluxUnets];
      videoModels = ready.where((r) => r.video).map((r) => r.modelId).toList();
      _applyMode();
      samplers = results[1];
      schedulers = results[2];
      _client = client;
      status = ConnectionStatus.connected;
      notifyListeners();
      return true;
    } catch (e) {
      status = ConnectionStatus.failed;
      connectionError = '$e';
      notifyListeners();
      return false;
    }
  }

  void setCheckpoint(String? value) {
    checkpoint = value;
    if (value != null) {
      if (videoMode) {
        _videoModel = value;
        _prefs.setString('videoModel', value);
      } else {
        _imageModel = value;
        _prefs.setString('checkpoint', value);
      }
    }
    notifyListeners();
  }

  /// Optional start image for image-to-video.
  Uint8List? startImage;
  String? startImageName;

  void setStartImage(Uint8List? bytes, String? name) {
    startImage = bytes;
    startImageName = name;
    _applyMode();
    notifyListeners();
  }

  void _applyMode() {
    checkpoints = videoMode
        ? videoModels.where((m) => (recipeFor(m)?.needsImage ?? false) == (startImage != null)).toList()
        : imageModels;
    final wanted = videoMode ? _videoModel : _imageModel;
    checkpoint = wanted != null && checkpoints.contains(wanted)
        ? wanted
        : (checkpoints.isEmpty ? null : checkpoints.first);
  }

  void setVideoMode(bool video) {
    videoMode = video;
    _prefs.setBool('videoMode', video);
    _applyMode();
    notifyListeners();
  }

  void setMegapixels(double? mp) {
    megapixels = mp;
    mp == null ? _prefs.remove('megapixels') : _prefs.setDouble('megapixels', mp);
    notifyListeners();
  }

  void setVideoSeconds(double s) {
    videoSeconds = s.clamp(1, 20);
    _prefs.setDouble('videoSeconds', videoSeconds);
  }

  void setSeedMode({required bool fixed, int? value}) {
    fixedSeed = fixed;
    if (value != null) seedValue = value;
    _prefs.setBool('fixedSeed', fixed);
    _prefs.setInt('seedValue', seedValue);
    notifyListeners();
  }

  void setPanelWidth(double w, {bool save = false}) {
    sidePanelWidth = w.clamp(300, 700);
    if (save) _prefs.setDouble('panelWidth', sidePanelWidth);
    notifyListeners();
  }

  void setVae(String value) {
    vae = value;
    _prefs.setString('vae', value);
    notifyListeners();
  }

  /// Which VAE "Auto" will use for the current model, for display.
  String get autoVaeLabel {
    final ck = checkpoint;
    if (ck == null) return '';
    final r = GenerationRequest(checkpoint: ck, prompt: '');
    if (ck.startsWith(unetPrefix)) return 'Flux ae';
    return resolveVae(r, ModelPreset.forCheckpoint(ck), assets.vaes) ?? 'built into model';
  }

  void setAspect(AspectChoice value) {
    aspect = value;
    _prefs.setInt('aspect', value.index);
    notifyListeners();
  }

  void setNegative(String value) {
    negativePrompt = value;
    _prefs.setString('negative', value);
  }

  void setSteps(int? value) {
    stepsOverride = value;
    value == null ? _prefs.remove('steps') : _prefs.setInt('steps', value);
    notifyListeners();
  }

  void setCfg(double? value) {
    cfgOverride = value;
    value == null ? _prefs.remove('cfg') : _prefs.setDouble('cfg', value);
    notifyListeners();
  }

  /// Saves a custom API workflow. Returns an error message or null.
  String? setCustomWorkflow({required bool enabled, required String json}) {
    if (enabled) {
      try {
        validateApiWorkflow(jsonDecode(json));
      } on FormatException {
        return 'That is not valid JSON.';
      } on WorkflowFormatException catch (e) {
        return e.message;
      }
    }
    useCustomWorkflow = enabled;
    customWorkflowJson = json;
    _prefs.setBool('useCustom', enabled);
    _prefs.setString('customJson', json);
    notifyListeners();
    return null;
  }

  bool get canGenerate =>
      status == ConnectionStatus.connected && !generating && ((useCustomWorkflow && !videoMode) || checkpoint != null);

  Future<void> generate(String prompt) async {
    final client = _client;
    if (client == null || generating) return;
    prompt = prompt.trim();
    if (prompt.isEmpty) {
      generationError = 'Type a prompt first.';
      notifyListeners();
      return;
    }
    lastPrompt = prompt;
    _prefs.setString('lastPrompt', prompt);

    generating = true;
    browsing = false;
    generationError = null;
    preview = null;
    progress = null;
    stage = 'Preparing';
    notifyListeners();

    final started = DateTime.now();
    final seed = fixedSeed ? seedValue : GenerationRequest.randomSeed();
    try {
      final Map<String, dynamic> workflow;
      final recipe = checkpoint == null ? null : recipeFor(checkpoint!);
      if ((videoMode || !useCustomWorkflow) && recipe != null) {
        workflow = recipe.build(
          prompt: prompt,
          negative: negativePrompt,
          aspect: aspect,
          steps: stepsOverride,
          cfg: cfgOverride,
          seed: seed,
          seconds: videoSeconds,
          megapixels: megapixels,
          imageName: recipe.needsImage && startImage != null
              ? await client.uploadImage(
                  startImage!,
                  'comfygen_${DateTime.now().millisecondsSinceEpoch}_${startImageName ?? 'start.png'}',
                )
              : null,
        );
      } else if (useCustomWorkflow) {
        workflow = patchCustomWorkflow(
          jsonDecode(customWorkflowJson) as Map<String, dynamic>,
          prompt: prompt,
          seed: seed,
        );
      } else {
        workflow = buildTxt2ImgWorkflow(
          GenerationRequest(
            checkpoint: checkpoint!,
            prompt: prompt,
            negative: negativePrompt,
            aspect: aspect,
            steps: stepsOverride,
            cfg: cfgOverride,
            vae: vae,
            seed: seed,
            megapixels: megapixels,
          ),
          samplers: samplers,
          schedulers: schedulers,
          assets: assets,
        );
      }
      serverFiles.resolveNames(workflow);
      String? jobId;
      await for (final event in client.generate(workflow)) {
        switch (event) {
          case QueuedEvent(:final promptId):
            jobId = promptId;
          case StageEvent(:final label):
            stage = label;
            if (label != 'Generating') progress = null;
          case ProgressEvent():
            stage = 'Generating';
            progress = event.fraction;
          case PreviewEvent(:final bytes):
            preview = bytes;
          case DoneEvent(:final images):
            for (final img in images) {
              final g = GeneratedImage(
                bytes: img.bytes,
                prompt: prompt,
                filename: img.filename,
                createdAt: DateTime.now(),
                seed: seed,
                took: DateTime.now().difference(started),
              );
              results.insert(0, g);
              selected = g;
              browsing = false;
            }
            if (jobId != null) {
              final (w, h) = outputSize;
              final p = useCustomWorkflow && !videoMode ? null : preset;
              final info = <String, dynamic>{
                'v': 1,
                'app': 'windows',
                'took_seconds': DateTime.now().difference(started).inMilliseconds / 1000,
                'prompt': prompt,
                'negative': negativePrompt,
                'seed': seed,
                'start_image': videoMode && startImage != null,
                'custom_workflow': useCustomWorkflow && !videoMode,
                if (!(useCustomWorkflow && !videoMode)) ...{
                  if (checkpoint != null) 'model': modelLabel(checkpoint!),
                  'aspect': aspect.label,
                  if (p != null) 'steps': stepsOverride ?? p.steps,
                  if (p != null) 'cfg': cfgOverride ?? p.cfg,
                  'megapixels': ?megapixels,
                  'width': w,
                  'height': h,
                  if (videoMode) 'seconds': videoSeconds,
                },
              };
              for (final img in images) {
                unawaited(client.saveGenerationInfo(img.filename, jobId, info));
              }
            }
        }
        notifyListeners();
      }
    } catch (e) {
      generationError = '$e';
      // The connection may have dropped; re-check quietly.
      if (e is ComfyException && e.message.contains('reach')) unawaited(connect());
    } finally {
      generating = false;
      preview = null;
      progress = null;
      stage = '';
      notifyListeners();
    }
  }

  Future<void> cancel() async => _client?.cancel();

  /// True while the user looks at an older result during a generation.
  bool browsing = false;

  void select(GeneratedImage img) {
    selected = img;
    browsing = generating;
    notifyListeners();
  }

  void showProgress() {
    browsing = false;
    notifyListeners();
  }
}
