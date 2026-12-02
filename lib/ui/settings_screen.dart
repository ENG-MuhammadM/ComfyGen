import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../comfy/workflow.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller, this.firstRun = false});
  final AppController controller;
  final bool firstRun;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _address = TextEditingController(text: widget.controller.serverAddress);
  late final TextEditingController _workflow = TextEditingController(text: widget.controller.customWorkflowJson);
  late bool _useCustom = widget.controller.useCustomWorkflow;
  String? _workflowError;

  AppController get c => widget.controller;

  @override
  void dispose() {
    _address.dispose();
    _workflow.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    FocusScope.of(context).unfocus();
    final ok = await c.connect(_address.text);
    if (ok && widget.firstRun && mounted) Navigator.of(context).pop();
  }

  Future<void> _pasteWorkflow() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null) setState(() => _workflow.text = data!.text!);
  }

  void _saveWorkflow() {
    final err = c.setCustomWorkflow(enabled: _useCustom, json: _workflow.text);
    setState(() => _workflowError = err);
    if (err == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_useCustom ? 'Custom workflow is now used for every image' : 'Using the built-in workflow'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.firstRun ? 'Connect to ComfyUI' : 'Settings')),
      body: ListenableBuilder(
        listenable: c,
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text('Server', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(
                  'Your PC\'s Tailscale address, e.g. 100.101.102.103 or my-pc.tail1234.ts.net. '
                  'Port 8188 is added automatically.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _address,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) => _connect(),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: 'Server address',
                    hintText: '100.x.y.z:8188',
                    prefixIcon: Icon(Icons.dns_outlined),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: c.status == ConnectionStatus.connecting ? null : _connect,
                      icon: const Icon(Icons.link),
                      label: const Text('Connect'),
                    ),
                    const SizedBox(width: 16),
                    Expanded(child: _statusLine(theme)),
                  ],
                ),
                if (c.status == ConnectionStatus.connected) ...[
                  const SizedBox(height: 28),
                  Text('Model', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  if (c.checkpoints.isEmpty)
                    const Text('No checkpoints found in ComfyUI/models/checkpoints on the server.')
                  else
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: c.checkpoint,
                      decoration: const InputDecoration(border: OutlineInputBorder()),
                      items: [
                        for (final ck in c.checkpoints)
                          DropdownMenuItem(
                            value: ck,
                            child: Text(modelLabel(ck), overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: c.setCheckpoint,
                    ),
                  if (c.preset != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Detected ${c.preset!.family}: ${c.preset!.steps} steps, guidance ${c.preset!.cfg}, '
                      '${c.preset!.sampler}/${c.preset!.scheduler}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ],
                const SizedBox(height: 28),
                const Divider(),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Use my own workflow (advanced)'),
                  subtitle: const Text(
                    'For Flux, LoRAs, upscalers etc. In ComfyUI open your workflow, choose '
                    'Workflow → Export (API), and paste the file here. Your prompt replaces the '
                    'positive text and the seed is randomized each time.',
                  ),
                  value: _useCustom,
                  onChanged: (v) => setState(() => _useCustom = v),
                ),
                if (_useCustom) ...[
                  TextField(
                    controller: _workflow,
                    minLines: 6,
                    maxLines: 12,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      hintText: '{ "3": { "class_type": "KSampler", ... } }',
                      errorText: _workflowError,
                      errorMaxLines: 4,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: _pasteWorkflow,
                        icon: const Icon(Icons.paste),
                        label: const Text('Paste'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonal(onPressed: _saveWorkflow, child: const Text('Save workflow setting')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statusLine(ThemeData theme) {
    switch (c.status) {
      case ConnectionStatus.notConfigured:
        return const Text('Not connected');
      case ConnectionStatus.connecting:
        return const Row(
          children: [
            SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 8),
            Text('Connecting…'),
          ],
        );
      case ConnectionStatus.connected:
        final info = c.serverInfo;
        return Text(
          'Connected · ComfyUI ${info?.version ?? ''}${info?.device.isNotEmpty == true ? ' · ${info!.device}' : ''}',
          style: TextStyle(color: Colors.green.shade600),
        );
      case ConnectionStatus.failed:
        return Text(c.connectionError ?? 'Failed', style: TextStyle(color: theme.colorScheme.error));
    }
  }
}
