import 'package:flutter/material.dart';

import '../../modules/ai_advisor/offline_model_service.dart';

class OfflineModelCard extends StatelessWidget {
  const OfflineModelCard({super.key, this.model, this.interactive = true});

  final OfflineModelService? model;
  final bool interactive;

  Future<void> _setEnabled(OfflineModelService service, bool enabled) async {
    try {
      if (enabled) {
        await service.enable();
      } else {
        await service.disable();
      }
    } on OfflineModelException {
      // The model service exposes the error inline.
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = model ?? OfflineModelService.instance;
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) => Card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              title: const Text('Offline AI'),
              subtitle: const Text(
                'Downloads Qwen3.5 0.8B (533 MB) from Hugging Face when enabled. '
                'Spending tips and category suggestions run on this device.',
              ),
              value: service.enabled,
              onChanged: interactive ? (enabled) => _setEnabled(service, enabled) : null,
            ),
            if (service.downloading)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: LinearProgressIndicator(
                  value: service.progress,
                  semanticsLabel: 'Downloading the offline model',
                ),
              ),
            if (service.error case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Semantics(liveRegion: true, child: Text(error)),
              ),
            if (service.enabled && !service.ready && !service.downloading)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: interactive ? () => _setEnabled(service, true) : null,
                  child: const Text('Download model'),
                ),
              ),
            if (service.ready)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Semantics(liveRegion: true, child: const Text('Ready for offline use')),
              ),
          ],
        ),
      ),
    );
  }
}
