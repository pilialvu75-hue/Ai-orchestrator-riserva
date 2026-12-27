import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:ai_orchestrator/core/runtime/app_localizations.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_android_local_memory_guide.dart';
import 'package:ai_orchestrator/features/local_ai/domain/entities/ai_model.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_state.dart';

/// The popup only consumes a BLoC snapshot. Tapping the chip never awaits file
/// verification or a provider/network request.
List<AiModel> validatedLocalMenuModels(ModelDownloadState state) =>
    (state is ModelsLoaded ? state.models : const <AiModel>[])
        .where((model) =>
            model.isDownloaded &&
            model.validationStatus == ModelValidationStatus.validatedOk &&
            (model.localPath?.trim().isNotEmpty ?? false))
        .toList(growable: false);

class ChatLocalModelMenu extends StatelessWidget {
  const ChatLocalModelMenu({
    super.key,
    required this.state,
    required this.automatic,
    required this.automaticValue,
    required this.displayName,
    required this.surfaceColor,
    required this.compact,
    required this.onSelected,
    required this.child,
    this.memoryGuideSample,
    this.memoryGuideReadBytes,
  });

  final ModelDownloadState state;
  final bool automatic;
  final String automaticValue;
  final String? displayName;
  final Color surfaceColor;
  final bool compact;
  final ValueChanged<String> onSelected;
  final Widget child;
  final Future<ResourceSample?> Function()? memoryGuideSample;
  final Future<int?> Function(AiModel)? memoryGuideReadBytes;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final loaded = state is ModelsLoaded ? state as ModelsLoaded : null;
    final installed = validatedLocalMenuModels(state);
    return PopupMenuButton<String>(
      key: const Key('chat-local-model-selector'),
      tooltip: [
        automatic
            ? l10n.t('local_routing_last_successful')
            : l10n.t('local_routing_manual'),
        if (compact && displayName != null) displayName!,
      ].join('\n'),
      color: surfaceColor,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      onSelected: onSelected,
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: automaticValue,
          child: Row(children: [
            SizedBox(
              width: 24,
              child: automatic
                  ? const Icon(Icons.check, size: 18, color: Color(0xFF4ADE80))
                  : null,
            ),
            Text(l10n.t('local_routing_auto')),
          ]),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          enabled: false,
          child: Text(l10n.t('local_routing_manual')),
        ),
        ...installed.map((model) => PopupMenuItem<String>(
              value: model.id,
              child: Row(children: [
                SizedBox(
                  width: 24,
                  child: !automatic && loaded?.selectedModelId == model.id
                      ? const Icon(Icons.check,
                          size: 18, color: Color(0xFF4ADE80))
                      : null,
                ),
                Flexible(child: Text(model.displayName)),
              ]),
            )),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android &&
            installed.isNotEmpty) ...[
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            // Null result: this is an explicit diagnostic action, never a model ID.
            key: const Key('chat-local-memory-guide-action'),
            onTap: () {
              if (!context.mounted) return;
              unawaited(showDialog<void>(
                context: context,
                barrierDismissible: false,
                builder: (_) => ChatAndroidLocalMemoryGuide(
                  installed: installed,
                  sample: memoryGuideSample ??
                      ResourceMonitor.instance.sampleAfterPending,
                  readBytes: memoryGuideReadBytes ?? readInstalledGgufBytes,
                ),
              ));
            },
            child: Text(l10n.t('local_memory_guide_title')),
          ),
        ],
        if (installed.isEmpty)
          PopupMenuItem<String>(
            enabled: false,
            child: Text(l10n.t(
              state is ModelDownloadInitial || state is ModelDownloadLoading
                  ? 'local_models_checking'
                  : state is ModelDownloadError
                      ? 'local_models_check_failed'
                      : 'no_local_model',
            )),
          ),
        if (automatic && displayName != null)
          PopupMenuItem<String>(
            enabled: false,
            child: Text(
              '${l10n.t('local_routing_last_successful')}: $displayName',
            ),
          ),
      ],
      child: child,
    );
  }
}
