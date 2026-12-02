import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../comfy/workflow.dart';
import 'gallery_screen.dart';
import 'glass.dart';
import 'models_screen.dart';
import 'save_image.dart';
import 'video_view.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final TextEditingController _prompt = TextEditingController(text: widget.controller.lastPrompt);
  late final TextEditingController _negative = TextEditingController(text: widget.controller.negativePrompt);
  bool _showMore = false;
  int _mpEpoch = 0;

  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    if (c.serverAddress.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openSettings(firstRun: true));
    }
  }

  @override
  void dispose() {
    _prompt.dispose();
    _negative.dispose();
    super.dispose();
  }

  void _openSettings({bool firstRun = false}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(controller: c, firstRun: firstRun),
        fullscreenDialog: firstRun,
      ),
    );
  }

  void _generate() {
    FocusScope.of(context).unfocus();
    c.generate(_prompt.text);
  }

  Widget _startImagePicker(BuildContext context) {
    final img = c.startImage;
    return OutlinedButton(
      onPressed: c.generating ? null : _pickStartImage,
      style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(8), alignment: Alignment.centerLeft),
      child: Row(
        children: [
          if (img != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.memory(img, width: 56, height: 56, fit: BoxFit.cover, cacheWidth: 168),
            )
          else
            const SizedBox(width: 56, height: 56, child: Icon(Icons.add_photo_alternate_outlined)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              img == null ? 'Start image (optional): animate a picture' : 'Image → Video from ${c.startImageName}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (img != null)
            IconButton(
              tooltip: 'Remove start image',
              icon: const Icon(Icons.close),
              onPressed: () => c.setStartImage(null, null),
            ),
        ],
      ),
    );
  }

  Future<void> _pickStartImage() async {
    final options = <String, Future<void> Function()>{
      if (c.selected != null && !c.selected!.isVideo)
        'Use the current result': () async => c.setStartImage(c.selected!.bytes, c.selected!.filename),
      'Choose from the Gallery…': () async {
        final picked = await Navigator.of(
          context,
        ).push<(Uint8List, String)>(MaterialPageRoute(builder: (_) => GalleryScreen(controller: c, pickImage: true)));
        if (picked != null) c.setStartImage(picked.$1, picked.$2);
      },
      'Choose a file…': () async {
        final f = await openFile(
          acceptedTypeGroups: const [
            XTypeGroup(label: 'Images', extensions: ['png', 'jpg', 'jpeg', 'webp']),
          ],
        );
        if (f != null) c.setStartImage(await f.readAsBytes(), f.name);
      },
    };
    if (options.length == 1) return options.values.first();
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [for (final k in options.keys) ListTile(title: Text(k), onTap: () => Navigator.pop(ctx, k))],
        ),
      ),
    );
    if (choice != null) await options[choice]!();
  }

  Future<void> _refreshModels() async {
    final before = {...c.imageModels, ...c.videoModels};
    final ok = await c.connect();
    if (!mounted) return;
    if (!ok) {
      _toast('Could not reach the server');
      return;
    }
    final now = {...c.imageModels, ...c.videoModels};
    final added = now.difference(before).map(modelLabel).toList();
    _toast(
      added.isEmpty
          ? 'Models up to date: ${c.imageModels.length} image, ${c.videoModels.length} video'
          : 'New: ${added.join(', ')}',
    );
  }

  void _toast(String msg) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () => c.canGenerate ? _generate() : null,
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): () => c.canGenerate ? _generate() : null,
      },
      child: ListenableBuilder(
        listenable: c,
        builder: (context, _) => Scaffold(
          appBar: AppBar(
            title: const Text('ComfyGen', style: TextStyle(fontWeight: FontWeight.w600, letterSpacing: 0.3)),
            actions: [
              _connectionChip(context),
              IconButton(
                tooltip: 'Gallery',
                icon: const Icon(Icons.photo_library_outlined),
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => GalleryScreen(controller: c))),
              ),
              IconButton(
                tooltip: 'Get new models',
                icon: const Icon(Icons.cloud_download_outlined),
                onPressed: c.status == ConnectionStatus.connected
                    ? () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ModelsScreen(controller: c)))
                    : null,
              ),
              IconButton(
                tooltip: 'Refresh models from the server',
                icon: const Icon(Icons.refresh),
                onPressed: c.status == ConnectionStatus.connecting || c.generating ? null : _refreshModels,
              ),
              IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings_outlined), onPressed: _openSettings),
              const SizedBox(width: 4),
            ],
          ),
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= 860;
                if (wide) {
                  final panel = c.sidePanelWidth.clamp(300.0, box.maxWidth - 360);
                  return Stack(
                    children: [
                      // Soft sand backdrop with a warm glow, so the glass has something to blur.
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: const Alignment(0.6, -0.4),
                              radius: 1.2,
                              colors: [glowOf(context), backdropOf(context)],
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: panel + 36,
                        right: 20,
                        top: 4,
                        bottom: 128,
                        child: ClipRRect(borderRadius: BorderRadius.circular(28), child: _viewer(context)),
                      ),
                      Positioned(
                        left: 20,
                        top: 4,
                        bottom: 20,
                        width: panel,
                        child: Glass(
                          child: SingleChildScrollView(padding: const EdgeInsets.all(20), child: _composer(context)),
                        ),
                      ),
                      Positioned(
                        left: panel + 20,
                        top: 4,
                        bottom: 20,
                        width: 16,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onHorizontalDragUpdate: (d) => c.setPanelWidth(c.sidePanelWidth + d.delta.dx),
                            onHorizontalDragEnd: (_) => c.setPanelWidth(c.sidePanelWidth, save: true),
                          ),
                        ),
                      ),
                      Positioned(
                        left: panel + 36,
                        right: 20,
                        bottom: 20,
                        height: 96,
                        child: Glass(padding: const EdgeInsets.symmetric(horizontal: 8), child: _historyStrip()),
                      ),
                    ],
                  );
                }
                return Column(
                  children: [
                    Expanded(child: _viewer(context)),
                    _historyStrip(),
                    Material(
                      elevation: 3,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: box.maxHeight * 0.6),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                          child: _composer(context),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _connectionChip(BuildContext context) {
    final (color, label) = switch (c.status) {
      ConnectionStatus.connected => (goodOf(context), 'Connected'),
      ConnectionStatus.connecting => (warningOf(context), 'Connecting'),
      ConnectionStatus.failed => (Theme.of(context).colorScheme.error, 'Offline'),
      ConnectionStatus.notConfigured => (Colors.grey, 'Not set up'),
    };
    return TextButton.icon(
      onPressed: c.status == ConnectionStatus.connected ? null : () => c.connect(),
      icon: Icon(Icons.circle, size: 10, color: color),
      label: Text(c.status == ConnectionStatus.failed ? 'Offline · retry' : label),
    );
  }

  Widget _composer(BuildContext context) {
    final theme = Theme.of(context);
    final preset = c.preset;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (c.videoModels.isNotEmpty) ...[
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Image'), icon: Icon(Icons.image_outlined)),
              ButtonSegment(value: true, label: Text('Video'), icon: Icon(Icons.movie_outlined)),
            ],
            selected: {c.videoMode},
            onSelectionChanged: c.generating ? null : (v) => c.setVideoMode(v.first),
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _prompt,
          minLines: 2,
          maxLines: 5,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: c.videoMode
                ? 'Describe the video… e.g. a red fox running through snow, cinematic'
                : 'Describe the image… e.g. a cozy cabin in snowy mountains at sunset',
            suffixIcon: _prompt.text.isEmpty
                ? null
                : IconButton(icon: const Icon(Icons.clear), onPressed: () => setState(_prompt.clear)),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        if ((c.videoMode || !c.useCustomWorkflow) && c.checkpoints.isNotEmpty) ...[
          DropdownButtonFormField<String>(
            isExpanded: true,
            key: ValueKey('model-${c.checkpoint}-${c.checkpoints.length}'),
            initialValue: c.checkpoint,
            decoration: const InputDecoration(
              labelText: 'Model',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.memory),
            ),
            items: [
              for (final ck in c.checkpoints)
                DropdownMenuItem(
                  value: ck,
                  child: Text(modelLabel(ck), overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: c.generating ? null : c.setCheckpoint,
          ),
          const SizedBox(height: 12),
        ],
        if (c.videoMode || !c.useCustomWorkflow) ...[
          Row(
            children: [
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<AspectChoice>(
                  isExpanded: true,
                  key: ValueKey('aspect-${c.aspect}'),
                  initialValue: c.aspect,
                  decoration: const InputDecoration(labelText: 'Aspect ratio', border: OutlineInputBorder()),
                  items: [
                    for (final a in AspectChoice.values)
                      DropdownMenuItem(
                        value: a,
                        child: Text(a.label, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (a) => c.setAspect(a ?? AspectChoice.square),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextFormField(
                  key: ValueKey('mp-${c.videoMode}-$_mpEpoch'),
                  initialValue: c.megapixels?.toString() ?? '',
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
                  decoration: InputDecoration(
                    labelText: 'Megapixels',
                    hintText: 'Auto',
                    helperText: '0.1 – 32',
                    border: const OutlineInputBorder(),
                    suffixIcon: PopupMenuButton<double?>(
                      tooltip: 'Presets',
                      icon: const Icon(Icons.arrow_drop_down),
                      onSelected: (v) {
                        c.setMegapixels(v);
                        setState(() => _mpEpoch++);
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: null, child: Text('Auto')),
                        for (final mp in const [0.25, 0.5, 1.0, 2.0, 4.0, 8.0, 16.0, 32.0])
                          PopupMenuItem(value: mp, child: Text('$mp MP')),
                      ],
                    ),
                  ),
                  onChanged: (t) {
                    final v = double.tryParse(t);
                    c.setMegapixels(t.trim().isEmpty ? null : (v == null ? c.megapixels : v.clamp(0.1, 32).toDouble()));
                  },
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 4),
            child: Text(() {
              final (w, h) = c.outputSize;
              return 'Final resolution: $w × $h px';
            }(), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
          ),
          if (c.videoMode) ...[const SizedBox(height: 12), _startImagePicker(context)],
          if (c.videoMode) ...[
            const SizedBox(height: 12),
            TextFormField(
              key: ValueKey('secs-${c.checkpoint}'),
              initialValue: c.videoSeconds.toStringAsFixed(c.videoSeconds % 1 == 0 ? 0 : 1),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Duration (seconds)',
                helperText: 'Longer videos take more time and memory',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.timer_outlined),
              ),
              onChanged: (t) {
                final v = double.tryParse(t);
                if (v != null && v > 0) c.setVideoSeconds(v);
              },
            ),
          ],
          const SizedBox(height: 4),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => _showMore = !_showMore),
            icon: Icon(_showMore ? Icons.expand_less : Icons.tune),
            label: Text(_showMore ? 'Fewer options' : 'More options'),
          ),
        ),
        if (_showMore) ...[
          if (c.useCustomWorkflow)
            const Text('Using your custom workflow. Change it in Settings.')
          else ...[
            if (!c.usingRecipe)
              DropdownButtonFormField<String>(
                isExpanded: true,
                key: ValueKey('vae-${c.vae}-${c.checkpoint}'),
                initialValue: c.vae == 'auto' || c.vae == 'builtin' || c.assets.vaes.contains(c.vae) ? c.vae : 'auto',
                decoration: const InputDecoration(
                  labelText: 'VAE (fixes black or washed-out images)',
                  border: OutlineInputBorder(),
                ),
                items: [
                  DropdownMenuItem(
                    value: 'auto',
                    child: Text('Auto (${c.autoVaeLabel})', overflow: TextOverflow.ellipsis),
                  ),
                  const DropdownMenuItem(value: 'builtin', child: Text('Built into model')),
                  for (final v in c.assets.vaes)
                    DropdownMenuItem(
                      value: v,
                      child: Text(v, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: c.generating ? null : (v) => c.setVae(v ?? 'auto'),
              ),
            const SizedBox(height: 12),
            TextField(
              controller: _negative,
              minLines: 1,
              maxLines: 3,
              onChanged: c.setNegative,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: 'Avoid (negative prompt)',
                hintText: 'blurry, low quality, text, watermark',
              ),
            ),
            if (preset != null) ...[
              _sliderRow(
                label: 'Steps',
                value: (c.stepsOverride ?? preset.steps).toDouble(),
                min: 1,
                max: 60,
                divisions: 59,
                display: '${c.stepsOverride ?? preset.steps}',
                isAuto: c.stepsOverride == null,
                onChanged: (v) => c.setSteps(v.round()),
                onReset: () => c.setSteps(null),
              ),
              _sliderRow(
                label: 'Guidance',
                value: c.cfgOverride ?? preset.cfg,
                min: 1,
                max: 15,
                divisions: 28,
                display: (c.cfgOverride ?? preset.cfg).toStringAsFixed(1),
                isAuto: c.cfgOverride == null,
                onChanged: (v) => c.setCfg(double.parse(v.toStringAsFixed(1))),
                onReset: () => c.setCfg(null),
              ),
            ],
          ],
          const SizedBox(height: 8),
        ],
        Row(
          children: [
            const Text('Seed'),
            const SizedBox(width: 12),
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, label: Text('Random'), icon: Icon(Icons.casino_outlined)),
                ButtonSegment(value: true, label: Text('Fixed'), icon: Icon(Icons.push_pin_outlined)),
              ],
              selected: {c.fixedSeed},
              onSelectionChanged: (v) => c.setSeedMode(fixed: v.first),
            ),
            if (c.fixedSeed) ...[
              const SizedBox(width: 12),
              Expanded(
                child: TextFormField(
                  key: ValueKey('seed-${c.seedValue}'),
                  initialValue: '${c.seedValue}',
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                  onChanged: (t) {
                    final v = int.tryParse(t);
                    if (v != null) c.seedValue = v;
                  },
                  onFieldSubmitted: (t) => c.setSeedMode(fixed: true, value: int.tryParse(t)),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 52,
          child: c.generating
              ? OutlinedButton.icon(onPressed: c.cancel, icon: const Icon(Icons.stop), label: const Text('Cancel'))
              : CreateButton(
                  onPressed: c.canGenerate && _prompt.text.trim().isNotEmpty ? _generate : null,
                  icon: const Icon(Icons.auto_awesome),
                  label: const Text('Generate', style: TextStyle(fontSize: 17)),
                ),
        ),
        if (c.status == ConnectionStatus.connected && preset != null && !c.useCustomWorkflow) ...[
          const SizedBox(height: 8),
          Text(
            c.usingRecipe
                ? 'Tested setup: ${c.stepsOverride ?? preset.steps} steps · guidance ${(c.cfgOverride ?? preset.cfg).toStringAsFixed(1)}'
                : 'Auto settings: ${c.stepsOverride ?? preset.steps} steps · guidance ${(c.cfgOverride ?? preset.cfg).toStringAsFixed(1)} · '
                      '${preset.sampler}/${preset.scheduler} · VAE: ${c.vae == 'auto' ? c.autoVaeLabel : c.vae}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
        if (c.status == ConnectionStatus.failed && !c.generating) ...[
          const SizedBox(height: 8),
          Text('Can\'t reach the server: ${c.connectionError}', style: TextStyle(color: theme.colorScheme.error)),
        ],
        if (c.generationError != null) ...[
          const SizedBox(height: 8),
          SelectableText(c.generationError!, style: TextStyle(color: theme.colorScheme.error)),
        ],
      ],
    );
  }

  Widget _sliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String display,
    required bool isAuto,
    required ValueChanged<double> onChanged,
    required VoidCallback onReset,
  }) {
    return Row(
      children: [
        SizedBox(width: 72, child: Text(label)),
        Expanded(
          child: Slider(value: value.clamp(min, max), min: min, max: max, divisions: divisions, onChanged: onChanged),
        ),
        SizedBox(width: 36, child: Text(display, textAlign: TextAlign.end)),
        TextButton(onPressed: isAuto ? null : onReset, child: Text(isAuto ? 'Auto' : 'Reset')),
      ],
    );
  }

  Widget _viewer(BuildContext context) {
    final theme = Theme.of(context);
    Widget content;
    if (c.generating && !(c.browsing && c.selected != null)) {
      content = Column(
        children: [
          Expanded(
            child: c.preview != null
                ? Image.memory(c.preview!, fit: BoxFit.contain, gaplessPlayback: true)
                : c.selected != null && !c.selected!.isVideo
                ? Image.memory(c.selected!.bytes, fit: BoxFit.contain)
                : const SizedBox(),
          ),
          Card(
            margin: const EdgeInsets.all(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 220,
                    child: LinearProgressIndicator(
                      value: c.progress,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(c.progress == null ? '${c.stage}…' : '${c.stage} ${(c.progress! * 100).round()}%'),
                ],
              ),
            ),
          ),
        ],
      );
    } else if (c.selected != null) {
      final img = c.selected!;
      content = Column(
        children: [
          Expanded(
            child: InteractiveViewer(
              maxScale: 6,
              child: Center(
                child: img.isVideo
                    ? VideoView(key: ValueKey(img), bytes: img.bytes, filename: img.filename)
                    : Image.memory(img.bytes, fit: BoxFit.contain),
              ),
            ),
          ),
          if (img.took != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Generated in ${img.tookLabel}',
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.outline),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Wrap(
              spacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () async {
                    try {
                      final msg = await saveImage(img.bytes, img.filename);
                      if (msg != null) _toast(msg);
                    } catch (e) {
                      _toast('Could not save: $e');
                    }
                  },
                  icon: const Icon(Icons.download),
                  label: const Text('Save'),
                ),
                Builder(
                  builder: (btnContext) => OutlinedButton.icon(
                    onPressed: () => shareImage(btnContext, img.bytes, img.filename),
                    icon: const Icon(Icons.ios_share),
                    label: const Text('Share'),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () {
                    setState(() => _prompt.text = img.prompt);
                    _toast('Prompt restored');
                  },
                  icon: const Icon(Icons.replay),
                  label: const Text('Reuse prompt'),
                ),
                if (!img.isVideo && c.videoModels.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () {
                      c.setVideoMode(true);
                      c.setStartImage(img.bytes, img.filename);
                    },
                    icon: const Icon(Icons.movie_creation_outlined),
                    label: const Text('Animate'),
                  ),
                if (img.seed != null)
                  OutlinedButton.icon(
                    onPressed: () {
                      c.setSeedMode(fixed: true, value: img.seed);
                      _toast('Seed ${img.seed} fixed');
                    },
                    icon: const Icon(Icons.push_pin_outlined),
                    label: Text('Seed ${img.seed}'),
                  ),
              ],
            ),
          ),
        ],
      );
    } else {
      content = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.image_outlined, size: 72, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(
              c.status == ConnectionStatus.connected
                  ? 'Type a prompt and tap Generate'
                  : 'Connect to your ComfyUI server in Settings',
              style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.outline),
            ),
          ],
        ),
      );
    }
    if (c.generating && c.browsing) {
      content = Column(
        children: [
          Material(
            color: theme.colorScheme.secondaryContainer,
            child: InkWell(
              onTap: c.showProgress,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: LinearProgressIndicator(value: c.progress, borderRadius: BorderRadius.circular(3)),
                    ),
                    const SizedBox(width: 12),
                    Text(c.progress == null ? c.stage : '${c.stage} ${(c.progress! * 100).round()}%'),
                    const SizedBox(width: 8),
                    const Text('· Show', style: TextStyle(fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
            ),
          ),
          Expanded(child: content),
        ],
      );
    }
    return Container(color: theme.colorScheme.surfaceContainerLowest, child: content);
  }

  Widget _historyStrip() {
    if (c.results.isEmpty || (c.results.length < 2 && !c.generating)) return const SizedBox.shrink();
    return SizedBox(
      height: 84,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: c.results.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final img = c.results[i];
          final isSel = identical(img, c.selected);
          return GestureDetector(
            onTap: () => c.select(img),
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(color: isSel ? Theme.of(context).colorScheme.primary : Colors.transparent, width: 2),
                borderRadius: BorderRadius.circular(16),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: img.isVideo
                    ? const SizedBox(width: 64, height: 64, child: Icon(Icons.movie_outlined))
                    : Image.memory(img.bytes, width: 64, height: 64, fit: BoxFit.cover, cacheWidth: 192),
              ),
            ),
          );
        },
      ),
    );
  }
}
