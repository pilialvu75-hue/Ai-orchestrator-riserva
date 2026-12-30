// chat_page.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/presentation/chat/controllers/runtime_notice_presenter.dart';
import 'package:ai_orchestrator/core/runtime/inference/stock_local_chat_origin.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/android_keyboard_aware_composer.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/live_resident_session_scope.dart';
import 'package:ai_orchestrator/core/runtime/app_localizations.dart';
import 'package:ai_orchestrator/core/runtime/chat_ui_preferences_service.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_attachment.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_message.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_provider_catalog.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_diagnostics_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_status.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_loop_manager.dart';
import 'package:ai_orchestrator/core/voice/voice_model_downloader.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_bloc.dart';
import 'package:ai_orchestrator/features/local_ai/domain/entities/ai_model.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_event.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_state.dart';
import 'package:ai_orchestrator/features/settings/presentation/pages/settings_page.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/orchestrator_state_engine.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_event.dart';
import 'package:ai_orchestrator/features/chat/presentation/bloc/chat_event.dart';
import 'package:ai_orchestrator/features/chat/presentation/bloc/chat_state.dart';
import 'package:ai_orchestrator/features/chat/data/services/chat_session_store.dart';
import 'package:ai_orchestrator/features/chat/data/services/trashed_chat_purge_coordinator.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/empty_trash_confirmation_dialog.dart';
import 'package:ai_orchestrator/features/chat_memory/conversation_memory_service.dart';
import 'package:ai_orchestrator/core/memory/assistant_durable_memory_capture_service.dart';
import 'package:ai_orchestrator/features/chat/presentation/services/hybrid_cloud_chat_consent_gateway.dart';
import 'package:ai_orchestrator/features/chat/presentation/services/windows_memory_review_gateway.dart';
import 'package:ai_orchestrator/core/database/database_helper.dart';
import 'package:ai_orchestrator/features/chat/data/datasources/chat_local_datasource.dart';
import 'package:ai_orchestrator/features/chat/data/services/live_chat_transcript_recorder.dart';
import 'package:uuid/uuid.dart';
import 'package:ai_orchestrator/features/chat/presentation/debug/debug_lab_controller.dart';
import 'package:ai_orchestrator/features/chat/presentation/debug/debug_lab_tap_target.dart';
import 'package:ai_orchestrator/features/chat/presentation/debug/debug_overlay.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_runtime_app_bar.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_local_model_menu.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/android_vulkan_experiment_dialog.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_session_tile.dart';
import 'package:ai_orchestrator/presentation/chat/components/high_performance_chat_list.dart';
import 'package:ai_orchestrator/presentation/chat/components/chat_audio_playback_bar.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/chat_audio_playback_controller.dart';
import 'package:ai_orchestrator/presentation/chat/components/live_voice_overlay.dart';
import 'package:ai_orchestrator/presentation/chat/components/runtime_metrics_widget.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/chat_deadlock_controller.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/execution_hardware_controller.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/runtime_state_controller.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/system_indicators_controller.dart';
import 'package:ai_orchestrator/presentation/chat/view_models/chat_appearance_view_model.dart';
import 'package:ai_orchestrator/injection_container.dart' as di;

const String _kDefaultSessionId = 'default';

// Width threshold above which a persistent sidebar replaces the Drawer.
const double _kSidebarBreakpoint = 720;

enum _ChatSessionAction {
  togglePin, rename, archive, export, share, trash, showTrash
}

enum _TrashSheetAction { emptyAll }

/// Shared UI state for narrow and wide layouts. Choosing another session
/// switches the view; only the Debug Lab's explicit Clear Chat can erase data.
class _ChatNavigation {
  const _ChatNavigation({
    required this.sessionId,
    required this.sessions,
    required this.onNewChat,
    required this.onSelectChat,
    required this.onTogglePin,
    required this.onRenameChat,
    required this.onExportChat,
    required this.onShareChat,
    required this.onTrashChat,
    required this.onOpenTrash,
  });
  final String sessionId;
  final List<ChatSessionInfo> sessions;
  final VoidCallback onNewChat;
  final ValueChanged<String> onSelectChat;
  final ValueChanged<ChatSessionInfo> onTogglePin;
  final ValueChanged<ChatSessionInfo> onRenameChat;
  final ValueChanged<ChatSessionInfo> onExportChat;
  final ValueChanged<ChatSessionInfo> onShareChat;
  final ValueChanged<ChatSessionInfo> onTrashChat;
  final VoidCallback onOpenTrash;
}

class _ChatSessionList extends StatelessWidget {
  const _ChatSessionList({
    required this.navigation,
    this.closeDrawer = false,
  });
  final _ChatNavigation navigation;
  final bool closeDrawer;

  void _runAction(_ChatSessionAction action, ChatSessionInfo session) {
    switch (action) {
      case _ChatSessionAction.togglePin:
        navigation.onTogglePin(session);
        return;
      case _ChatSessionAction.rename:
        navigation.onRenameChat(session);
        return;
      case _ChatSessionAction.export:
        navigation.onExportChat(session);
        return;
      case _ChatSessionAction.share:
        navigation.onShareChat(session);
        return;
      case _ChatSessionAction.trash:
        navigation.onTrashChat(session);
        return;
      case _ChatSessionAction.showTrash:
        navigation.onOpenTrash();
        return;
      case _ChatSessionAction.archive:
        // Placeholder intentionally disabled; never touch stored messages.
        return;
    }
  }

  void _showSessionMenu(BuildContext context, ChatSessionInfo session) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF303134),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _sheetAction(sheetContext, session, _ChatSessionAction.togglePin,
                  Icons.push_pin_outlined,
                  session.pinned ? 'Rimuovi dai fissati' : 'Fissa'),
              _sheetAction(sheetContext, session, _ChatSessionAction.rename,
                  Icons.edit_outlined, 'Rinomina'),
              _sheetAction(sheetContext, session, _ChatSessionAction.archive,
                  Icons.archive_outlined, 'Archivia (prossimamente)',
                  enabled: false),
              _sheetAction(sheetContext, session, _ChatSessionAction.export,
                  Icons.download_outlined, 'Esporta conversazione'),
              _sheetAction(sheetContext, session, _ChatSessionAction.share,
                  Icons.share_outlined, 'Condividi conversazione'),
              _sheetAction(sheetContext, session, _ChatSessionAction.trash,
                  Icons.delete_outline, 'Sposta nel cestino'),
              const Divider(height: 1),
              _sheetAction(sheetContext, session, _ChatSessionAction.showTrash,
                  Icons.restore_from_trash_outlined, 'Apri cestino / ripristina'),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sheetAction(
    BuildContext context,
    ChatSessionInfo session,
    _ChatSessionAction action,
    IconData icon,
    String label, {
    bool enabled = true,
  }) {
    return ListTile(
      leading: Icon(icon),
      title: Text(label),
      enabled: enabled,
      onTap: enabled
          ? () {
              Navigator.of(context).pop();
              _runAction(action, session);
            }
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      itemCount: navigation.sessions.length,
      itemBuilder: (context, index) {
        final session = navigation.sessions[index];
        return ChatSessionTile(
          title: session.title,
          pinned: session.pinned,
          selected: session.id == navigation.sessionId,
          trailing: PopupMenuButton<_ChatSessionAction>(
            key: ValueKey('chat-session-actions-${session.id}'),
            tooltip: 'Azioni conversazione',
            color: const Color(0xFF303134),
            // Keep the menu's default width; compact only the trigger.
            padding: EdgeInsets.zero,
            iconSize: 18,
            icon: const Icon(Icons.more_vert, color: Colors.white70),
            onSelected: (action) => _runAction(action, session),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _ChatSessionAction.togglePin,
                child: Row(children: [
                  const Icon(Icons.push_pin_outlined, size: 20),
                  const SizedBox(width: 12),
                  Text(session.pinned ? 'Rimuovi dai fissati' : 'Fissa'),
                ]),
              ),
              const PopupMenuItem(
                value: _ChatSessionAction.rename,
                child: Row(children: [
                  Icon(Icons.edit_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('Rinomina'),
                ]),
              ),
              const PopupMenuItem(
                value: _ChatSessionAction.archive,
                enabled: false,
                child: Row(children: [
                  Icon(Icons.archive_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('Archivia (prossimamente)'),
                ]),
              ),
              const PopupMenuItem(
                value: _ChatSessionAction.export,
                child: Row(children: [
                  Icon(Icons.download_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('Esporta conversazione'),
                ]),
              ),
              const PopupMenuItem(
                value: _ChatSessionAction.share,
                child: Row(children: [
                  Icon(Icons.share_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('Condividi conversazione'),
                ]),
              ),
              const PopupMenuItem(
                value: _ChatSessionAction.trash,
                child: Row(children: [
                  Icon(Icons.delete_outline, size: 20),
                  SizedBox(width: 12),
                  Text('Sposta nel cestino'),
                ]),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: _ChatSessionAction.showTrash,
                child: Row(children: [
                  Icon(Icons.restore_from_trash_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('Apri cestino / ripristina'),
                ]),
              ),
            ],
          ),
          onLongPress: () => _showSessionMenu(context, session),
          onTap: () {
            if (closeDrawer) Navigator.of(context).pop();
            navigation.onSelectChat(session.id);
          },
        );
      },
    );
  }
}

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage>
    with WidgetsBindingObserver {
  static const Duration _uiDeadlockTimeout =
      Duration(seconds: 15);

  final _scrollController = ScrollController();
  final List<ChatMessage> _debugLabMessages =
      <ChatMessage>[];

  late final LocalRuntimeDiagnosticsService
      _runtimeDiagnostics;
  late final AiRuntimeSettingsService
      _runtimeSettings;
  late final VoiceEngine _voiceEngine;
  late final VoiceLoopManager _voiceLoopManager;
  late final VoiceModelDownloader
      _voiceModelDownloader;
  late final RuntimeStateController
      _runtimeStateController;
  late final ExecutionHardwareController
      _hardwareController;
  late final SystemIndicatorsController
      _systemIndicatorsController;
  late final ChatDeadlockController
      _deadlockController;

  bool _isSending = false;
  bool _trashPurgeInProgress = false;
  String _activeSessionId = _kDefaultSessionId;
  List<ChatSessionInfo> _chatSessions = const <ChatSessionInfo>[];
  late final ChatSessionStore _sessionStore;
  Object? _cloudConsentBinding;
  Object? _windowsMemoryReviewBinding;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The normal Cloud runtime is not consent-gated yet. This host merely
    // binds the translated review dialog to the currently visible Chat.
    if (Platform.isWindows) {
      _windowsMemoryReviewBinding ??= WindowsMemoryReviewGateway.instance.bind(
        context: context,
        activeSessionId: () => _activeSessionId,
        isSending: () => _isSending,
      );
    }
    _cloudConsentBinding ??= HybridCloudChatConsentGateway.instance.bind(
      context: context,
      activeSessionId: () => _activeSessionId,
      isSending: () => _isSending,
    );
  }

  @override
  void initState() {
    super.initState();

    _sessionStore = ChatSessionStore(databaseHelper: di.sl<DatabaseHelper>());
    unawaited(_restoreChatSessions());

    _runtimeDiagnostics =
        di.sl<LocalRuntimeDiagnosticsService>();
    _runtimeSettings =
        di.sl<AiRuntimeSettingsService>();
    _voiceEngine = di.sl<VoiceEngine>();
    _voiceLoopManager =
        di.sl<VoiceLoopManager>();
    _voiceModelDownloader =
        di.sl<VoiceModelDownloader>();

    _runtimeStateController =
        RuntimeStateController(
      diagnostics: _runtimeDiagnostics,
    );

    _hardwareController =
        ExecutionHardwareController();

    _systemIndicatorsController =
        SystemIndicatorsController(
      runtimeSettings: _runtimeSettings,
      voiceEngine: _voiceEngine,
    );

    _deadlockController =
        ChatDeadlockController(
      timeout: _uiDeadlockTimeout,
    );

    _runtimeStateController.addListener(
      _handleRuntimeStateChanged,
    );

    _hardwareController.addListener(
      _handlePresentationStateChanged,
    );

    _systemIndicatorsController.addListener(
      _handlePresentationStateChanged,
    );

    WidgetsBinding.instance.addObserver(this);

    _runtimeStateController.startMonitoring();

    unawaited(
      _refreshPresentationIndicators(),
    );

    final modelBloc =
        context.read<ModelDownloadBloc>();

    if (modelBloc.state
        is ModelDownloadInitial) {
      modelBloc.add(
        const LoadAvailableModels(),
      );
    }
  }


  _ChatNavigation get _chatNavigation => _ChatNavigation(
        sessionId: _activeSessionId,
        sessions: _chatSessions,
        onNewChat: () => unawaited(_startNewChat()),
        onSelectChat: (id) => unawaited(_selectChat(id)),
        onTogglePin: (session) => unawaited(_togglePinned(session)),
        onRenameChat: (session) => unawaited(_renameChat(session)),
        onExportChat: (session) => unawaited(_exportChat(session)),
        onShareChat: (session) => unawaited(_shareChat(session)),
        onTrashChat: (session) => unawaited(_trashChat(session)),
        onOpenTrash: () => unawaited(_openTrash()),
      );

  Future<void> _restoreChatSessions() async {
    try {
      final id = await _sessionStore.restoreActiveSession();
      if (!mounted) return;
      if (id != _activeSessionId) {
        WindowsMemoryReviewGateway.instance.invalidate(_windowsMemoryReviewBinding);
        HybridCloudChatConsentGateway.instance.invalidate();
      }
      setState(() => _activeSessionId = id);
      context.read<OrchestratorStateEngine>().add(LoadMessagesEvent(sessionId: id));
      await _refreshChatSessions();
    } catch (error) {
      if (!mounted) return;
      _uiLog('[CHAT_SESSIONS] restoration failed: $error');
      context.read<OrchestratorStateEngine>().add(
        const LoadMessagesEvent(sessionId: _kDefaultSessionId),
      );
    }
  }

  Future<void> _refreshChatSessions() async {
    try {
      final sessions = await _sessionStore.listSessions();
      if (mounted) setState(() => _chatSessions = sessions);
    } catch (error) {
      _uiLog('[CHAT_SESSIONS] listing failed: $error');
    }
  }

  void _showChatNavigationError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Operazione chat non riuscita: $error')),
    );
  }

  Future<void> _startNewChat() async {
    if (_isSending) {
      _showChatNavigationError('Termina la risposta prima di cambiare chat.');
      return;
    }
    try {
      final id = const Uuid().v4();
      await _sessionStore.createSession(id);
      await _selectChat(id);
    } catch (error) {
      _showChatNavigationError(error);
    }
  }

  Future<void> _selectChat(String id) async {
    if (_isSending) {
      _showChatNavigationError('Termina la risposta prima di cambiare chat.');
      return;
    }
    if (id == _activeSessionId) return;
    try {
      await _sessionStore.selectSession(id);
      if (!mounted) return;
      WindowsMemoryReviewGateway.instance.invalidate(_windowsMemoryReviewBinding);
      HybridCloudChatConsentGateway.instance.invalidate();
      setState(() {
        _activeSessionId = id;
        _debugLabMessages.clear();
      });
      context.read<OrchestratorStateEngine>().add(LoadMessagesEvent(sessionId: id));
      await _refreshChatSessions();
    } catch (error) {
      _showChatNavigationError(error);
    }
  }

  Future<void> _togglePinned(ChatSessionInfo session) async {
    try {
      await _sessionStore.setPinned(session.id, !session.pinned);
      await _refreshChatSessions();
    } catch (error) {
      _showChatNavigationError(error);
    }
  }

  Future<void> _renameChat(ChatSessionInfo session) async {
    final controller = TextEditingController(text: session.title);
    try {
      final title = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Rinomina chat'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 80,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Titolo conversazione',
            ),
            onSubmitted: (value) {
              final trimmed = value.trim();
              if (trimmed.isNotEmpty) {
                Navigator.of(dialogContext).pop(trimmed);
              }
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Annulla'),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) => TextButton(
                onPressed: value.text.trim().isEmpty
                    ? null
                    : () => Navigator.of(dialogContext).pop(value.text.trim()),
                child: const Text('Salva'),
              ),
            ),
          ],
        ),
      );
      if (title == null || !mounted) return;
      await _sessionStore.renameSession(session.id, title);
      await _refreshChatSessions();
    } catch (error) {
      _showChatNavigationError(error);
    } finally {
      controller.dispose();
    }
  }

  // Explicit user action only: exports never run automatically or via Cloud.
  Future<String> _chatTranscript(ChatSessionInfo session) async {
    final rows = await di.sl<DatabaseHelper>().getChatMessages(session.id);
    final transcript = StringBuffer('Conversazione: ${session.title}\n\n');
    for (final row in rows) {
      final role = row['role'] == 'user'
          ? 'Utente'
          : row['role'] == 'assistant' ? 'Assistente' : 'Sistema';
      final stamp = row['timestamp'];
      final when = stamp is num
          ? DateTime.fromMillisecondsSinceEpoch(stamp.toInt()).toIso8601String()
          : '';
      transcript.writeln('[$when] $role');
      transcript.writeln((row['content'] as String?) ?? '');
      transcript.writeln();
    }
    return transcript.toString();
  }

  Future<void> _exportChat(ChatSessionInfo session) async {
    try {
      final data = utf8.encode(await _chatTranscript(session));
      final safeName = session.title
          .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')
          .replaceAll(RegExp(r'_+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      final name = safeName.isEmpty
          ? 'conversazione'
          : safeName.substring(0, safeName.length > 48 ? 48 : safeName.length);
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'Esporta conversazione',
        fileName: '$name.txt',
        type: FileType.custom,
        allowedExtensions: const ['txt'],
        bytes: Uint8List.fromList(data),
      );
      if (path == null) return;
      // In file_picker 8.3.x desktop implementations return the selected
      // path but do not persist supplied bytes. Android writes via SAF.
      if (!kIsWeb && defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.iOS) {
        await File(path).writeAsBytes(data, flush: true);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Conversazione esportata sul dispositivo.')),
      );
    } catch (_) {
      _showChatNavigationError('Esportazione non riuscita. Nessuna chat modificata.');
    }
  }

  Future<void> _shareChat(ChatSessionInfo session) async {
    try {
      final text = await _chatTranscript(session);
      if (utf8.encode(text).length > 512 * 1024) {
        _showChatNavigationError('Conversazione troppo lunga per la condivisione. Usa Esporta.');
        return;
      }
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        await AndroidIntent(
          action: 'android.intent.action.SEND',
          type: 'text/plain',
          arguments: <String, dynamic>{
            'android.intent.extra.TEXT': text,
          },
        ).launchChooser('Condividi conversazione');
      } else {
        // Clipboard fallback is explicit for platforms without an OS chooser.
        await Clipboard.setData(ClipboardData(text: text));
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Testo copiato: pronto da condividere.')),
          );
        }
      }
    } catch (_) {
      _showChatNavigationError('Condivisione non disponibile. Nessuna chat modificata.');
    }
  }

  Future<void> _trashChat(ChatSessionInfo session) async {
    if (_isSending) {
      _showChatNavigationError('Attendi la fine della risposta prima di spostare una chat.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Spostare nel cestino?'),
        content: Text('"${session.title}" verrà nascosta dalla cronologia, '
            'ma potrai ripristinarla. Nessun messaggio sarà cancellato.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Annulla'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Sposta nel cestino'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _sessionStore.moveToTrash(session.id);
      if (!mounted) return;
      if (session.id == _activeSessionId) {
        final nextId = await _sessionStore.restoreActiveSession();
        if (!mounted) return;
        setState(() {
          _activeSessionId = nextId;
          _debugLabMessages.clear();
        });
        context.read<OrchestratorStateEngine>().add(
          LoadMessagesEvent(sessionId: nextId),
        );
      }
      await _refreshChatSessions();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chat nel cestino. Puoi ripristinarla dal menu ⋮.')),
      );
    } catch (_) {
      _showChatNavigationError('Spostamento nel cestino non riuscito.');
    }
  }

  Future<void> _emptyTrash() async {
    if (_isSending || _trashPurgeInProgress) {
      _showChatNavigationError(
        'Attendi la fine della risposta o dell’eliminazione prima di svuotare il cestino.',
      );
      return;
    }

    // Take a fresh snapshot: a chat restored since the sheet opened must
    // never be purged. ChatSessionStore independently verifies trash status
    // inside the final SQLite transaction.
    final trashed = await _sessionStore.listSessions(inTrash: true);
    if (!mounted || trashed.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => EmptyTrashConfirmationDialog(
        chatCount: trashed.length,
      ),
    );
    if (confirmed != true || !mounted) return;
    if (_isSending || _trashPurgeInProgress) return;
    setState(() => _trashPurgeInProgress = true);

    final purge = TrashedChatPurgeCoordinator(
      sessionStore: _sessionStore,
      conversationMemoryService: di.sl<ConversationMemoryService>(),
      memoryCaptureService: di.sl<AssistantDurableMemoryCaptureService>(),
    );
    var removedChats = 0;
    try {
      for (final chat in trashed) {
        // The barriers drain memory capture and indexing before each SQL
        // transaction. Confirmed USER-scoped memories always survive.
        await purge.purgeTrashedSession(
          sessionId: chat.id,
          userConfirmed: true,
        );
        removedChats++;
      }
      await _refreshChatSessions();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cestino svuotato: $removedChats conversazioni eliminate.')),
      );
    } catch (error) {
      // Batch purges are individually atomic, not an all-or-nothing batch.
      // If storage fails midway, explicitly report partial completion.
      if (mounted) {
        _showChatNavigationError(
          'Eliminate $removedChats di ${trashed.length} conversazioni. '
          'Le rimanenti sono ancora nel cestino.',
        );
      }
      await _refreshChatSessions();
    } finally {
      if (mounted) setState(() => _trashPurgeInProgress = false);
    }
  }

  Future<void> _openTrash() async {
    if (_trashPurgeInProgress) return;
    try {
      final sessions = await _sessionStore.listSessions(inTrash: true);
      if (!mounted) return;
      final selected = await showModalBottomSheet<Object>(
        context: context,
        isScrollControlled: true,
        builder: (sheetContext) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.7,
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const ListTile(title: Text('Cestino — tocca una chat per ripristinarla')),
              Flexible(
                child: sessions.isEmpty
                    ? const Center(child: Text('Cestino vuoto'))
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (final session in sessions)
                            ListTile(
                              leading: const Icon(Icons.restore_outlined),
                              title: Text(session.title),
                              onTap: () => Navigator.of(sheetContext).pop(session),
                            ),
                        ],
                      ),
              ),
              if (sessions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.delete_forever_outlined),
                      label: const Text('Svuota cestino'),
                      onPressed: () => Navigator.of(sheetContext)
                          .pop(_TrashSheetAction.emptyAll),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      );
      if (!mounted || selected == null) return;
      if (selected == _TrashSheetAction.emptyAll) {
        await _emptyTrash();
        return;
      }
      if (selected is! ChatSessionInfo) return;
      await _sessionStore.restoreFromTrash(selected.id);
      await _refreshChatSessions();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Conversazione ripristinata.')),
      );
    } catch (_) {
      _showChatNavigationError('Impossibile aprire o ripristinare il cestino.');
    }
  }

  @override
  void didChangeAppLifecycleState(
    AppLifecycleState state,
  ) {
    if (state ==
        AppLifecycleState.resumed) {
      _runtimeStateController
          .startMonitoring();

      unawaited(
        _refreshPresentationIndicators(),
      );
    } else {
      _runtimeStateController
          .stopMonitoring();
    }
  }

  void _handlePresentationStateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _handleRuntimeStateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void>
      _refreshPresentationIndicators() async {
    _hardwareController
        .refreshHardwareStatus();

    await _systemIndicatorsController
        .refreshIndicators();
  }

  @override
  void dispose() {
    final memoryBinding = _windowsMemoryReviewBinding;
    if (memoryBinding != null) WindowsMemoryReviewGateway.instance.unbind(memoryBinding);
    final consentBinding = _cloudConsentBinding;
    if (consentBinding != null) {
      HybridCloudChatConsentGateway.instance.unbind(consentBinding);
    }
    WidgetsBinding.instance
        .removeObserver(this);

    _runtimeStateController
        .removeListener(
      _handleRuntimeStateChanged,
    );

    _hardwareController
        .removeListener(
      _handlePresentationStateChanged,
    );

    _systemIndicatorsController
        .removeListener(
      _handlePresentationStateChanged,
    );

    _runtimeStateController.dispose();
    _hardwareController.dispose();
    _systemIndicatorsController.dispose();
    _deadlockController.dispose();
    _scrollController.dispose();

    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance
        .addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController
              .position.maxScrollExtent,
          duration:
              const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _onSend(
    String text,
    List<ChatAttachment> attachments,
  ) {
    _uiLog(
      '[FORENSIC_BEFORE_ONSEND] '
      'chars=${text.length} '
      'attachments=${attachments.length}',
    );

    // A new message must never inherit a pending review for an older turn.
    WindowsMemoryReviewGateway.instance.invalidate(_windowsMemoryReviewBinding);
    HybridCloudChatConsentGateway.instance.invalidate();
    _isSending = true;

    _deadlockController
        .handleSendBegan();

    _deadlockController.startGuard(
      isSending: () => _isSending,
      isInferencing:
          _runtimeStateController
              .isInferencing,
      onDeadlockTriggered: () {
        _uiLog(
          '[UI_WAITING_STUCK] '
          'session=$_activeSessionId '
          'runtime=${_runtimeStateController.value.state.status.name}',
        );

        _uiLog(
          '[inference_loop_detected] '
          'session=$_activeSessionId '
          'waiting=true '
          'no_token=true '
          'runtime_inferencing=false',
        );

        _uiLog(
          '[UI_SEND_CANCEL] '
          'session=$_activeSessionId '
          'reason=deadlock_breaker',
        );
        WindowsMemoryReviewGateway.instance.invalidate(_windowsMemoryReviewBinding);
        HybridCloudChatConsentGateway.instance.invalidate();

        context
            .read<OrchestratorStateEngine>()
            .add(
              RecoverFromStuckUiEvent(
                sessionId:
                    _activeSessionId,
                runtimeMessage:
                    'Local runtime stalled before first token. Request cancelled and UI recovered.',
              ),
            );
      },
    );

    _uiLog(
      '[UI_SEND] '
      'session=$_activeSessionId '
      'page=${hashCode.toRadixString(16)} '
      'chars=${text.length} '
      'attachments=${attachments.length}',
    );

    _uiLog(
      '[UI_SEND_BEGIN] '
      'session=$_activeSessionId '
      'chars=${text.length} '
      'attachments=${attachments.length}',
    );

    context
        .read<OrchestratorStateEngine>()
        .add(
          SendMessageEvent(
            sessionId:
                _activeSessionId,
            userPrompt: text,
            attachments: attachments,
          ),
        );

    _uiLog(
      '[FORENSIC_AFTER_ONSEND]',
    );
  }

  void _handleOrchestratorState(
    ChatState state,
  ) {
    _isSending =
        state is ChatSending;

    if (state is ChatSending) {
      if (state.stopRequested) {
        _deadlockController.cancelGuard();
        return;
      }
      final hasAssistantToken =
          state.messages.any(
        (message) =>
            message.role ==
                'assistant' &&
            message.content
                .trim()
                .isNotEmpty,
      );

      if (hasAssistantToken &&
          !_deadlockController
              .isStreamStarted) {
        _deadlockController
            .handleStreamStarted();

        _uiLog(
          '[UI_STREAM_BEGIN] '
          'session=$_activeSessionId',
        );
      }

      return;
    }

    _uiLog(
      '[UI_STREAM_END] '
      'session=$_activeSessionId '
      'state=${state.runtimeType}',
    );

    _deadlockController
        .cancelGuard();
    unawaited(_refreshChatSessions());
  }

  void _appendDebugLabConversation({
    required String prompt,
    required String response,
  }) {
    final now =
        DateTime.now()
            .millisecondsSinceEpoch;

    setState(() {
      _debugLabMessages.addAll([
        ChatMessage(
          id: 'debug-lab-user-$now',
          sessionId: 'debug-lab',
          role: 'user',
          content: prompt,
          timestamp: now,
        ),
        ChatMessage(
          id:
              'debug-lab-assistant-${now + 1}',
          sessionId: 'debug-lab',
          role: 'assistant',
          content: response,
          timestamp: now + 1,
          provider: 'debug-lab',
        ),
      ]);
    });

    _scrollToBottom();
  }

  void _clearDebugLabMessages() {
    if (!mounted) return;

    setState(
      () => _debugLabMessages.clear(),
    );
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            BlocProvider.value(
          value:
              context.read<ModelDownloadBloc>(),
          child:
              const SettingsPage(),
        ),
      ),
    );
  }

  /// Record only the text that STT/LLM already produced, in the active
  /// conversation. This is offline SQLite storage, not another inference.
  Future<void> _persistLiveTurn({
    required String sessionId,
    required String role,
    required String text,
  }) async {
    final recorder = LiveChatTranscriptRecorder(
      localDataSource: ChatLocalDataSourceImpl(
        databaseHelper: di.sl<DatabaseHelper>(),
      ),
    );
    await recorder.append(
      sessionId: sessionId,
      role: role,
      text: text,
    );
    _uiLog('[LIVE_TRANSCRIPT_SAVED] role=$role chars=${text.trim().length}');
  }

  Future<void> _openLiveVoiceSession() async {
    final sessionId = _activeSessionId;
    // Create once per explicit modal open, not in the rebuilding builder.
    // The associated chat is the same one captured for transcript saves.
    final residentSessionScope = !kIsWeb && defaultTargetPlatform == TargetPlatform.windows
        ? LiveResidentSessionScope.forChat(sessionId) : null;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.76),
      isDismissible: false,
      enableDrag: false,
      builder: (_) => LiveVoiceOverlay(
        residentSessionScope: residentSessionScope,
        voiceLoopManager: _voiceLoopManager,
        // The actual isolated voice engine owns output and TTS playback;
        // the old Sherpa-only engine cannot report its output status.
        voiceEngine: _voiceEngine,
        voiceModelDownloader: _voiceModelDownloader,
        onUserTranscript: (text) => _persistLiveTurn(
          sessionId: sessionId, role: 'user', text: text),
        onAssistantTranscript: (text) => _persistLiveTurn(
          sessionId: sessionId, role: 'assistant', text: text),
      ),
    );
    if (mounted && sessionId == _activeSessionId) {
      context.read<OrchestratorStateEngine>().add(
        LoadMessagesEvent(sessionId: sessionId),
      );
      await _refreshChatSessions();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocListener(
      listeners: [
        BlocListener<
            ModelDownloadBloc,
            ModelDownloadState>(
          listener: (context, state) {
            final l10n =
                context.l10n;

            if (state
                is ModelDownloadError) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(
                SnackBar(
                  content: Text(
                    'Models: ${state.message}',
                  ),
                  backgroundColor:
                      Theme.of(context)
                          .colorScheme
                          .error,
                  action:
                      SnackBarAction(
                    label:
                        l10n.t(
                      'settings',
                    ),
                    textColor:
                        Colors.white,
                    onPressed:
                        _openSettings,
                  ),
                ),
              );
            }
          },
        ),
        BlocListener<
            OrchestratorStateEngine,
            ChatState>(
          listener:
              (context, state) =>
                  _handleOrchestratorState(
            state,
          ),
        ),
      ],
      child: LayoutBuilder(
        builder:
            (context, constraints) {
          final isWide =
              constraints.maxWidth >=
                  _kSidebarBreakpoint;

          return isWide
              ? _WideLayout(
                  chatNavigation: _chatNavigation,
                  scrollController:
                      _scrollController,
                  onSend: _onSend,
                  onSettings:
                      _openSettings,
                  scrollToBottom:
                      _scrollToBottom,
                  runtimeController: _runtimeStateController,
                  runtimeState:
                      _runtimeStateController
                          .value
                          .state,
                  runtimeModeName:
                      _systemIndicatorsController
                          .value
                          .runtimeModeName,
                  onStartLiveSession:
                      _openLiveVoiceSession,
                  liveSessionEnabled:
                      !_voiceLoopManager
                          .isSessionActive,
                  debugLabMessages:
                      _debugLabMessages,
                  onAppendDebugLabConversation:
                      _appendDebugLabConversation,
                  onClearDebugLabMessages:
                      _clearDebugLabMessages,
                  hardwareController:
                      _hardwareController,
                  systemIndicatorsController:
                      _systemIndicatorsController,
                )
              : _NarrowLayout(
                  chatNavigation: _chatNavigation,
                  scrollController:
                      _scrollController,
                  onSend: _onSend,
                  onSettings:
                      _openSettings,
                  scrollToBottom:
                      _scrollToBottom,
                  runtimeController: _runtimeStateController,
                  runtimeState:
                      _runtimeStateController
                          .value
                          .state,
                  runtimeModeName:
                      _systemIndicatorsController
                          .value
                          .runtimeModeName,
                  onStartLiveSession:
                      _openLiveVoiceSession,
                  liveSessionEnabled:
                      !_voiceLoopManager
                          .isSessionActive,
                  debugLabMessages:
                      _debugLabMessages,
                  onAppendDebugLabConversation:
                      _appendDebugLabConversation,
                  onClearDebugLabMessages:
                      _clearDebugLabMessages,
                  hardwareController:
                      _hardwareController,
                  systemIndicatorsController:
                      _systemIndicatorsController,
                );
        },
      ),
    );
  }

  static void _uiLog(
    String message,
  ) {
    debugPrint(
      '[CHAT_UI] $message',
    );
  }
}

class _NarrowLayout
    extends StatelessWidget {
  const _NarrowLayout({
    required this.chatNavigation,
    required this.scrollController,
    required this.onSend,
    required this.onSettings,
    required this.scrollToBottom,
    required this.runtimeState,
    required this.runtimeController,
    required this.runtimeModeName,
    required this.onStartLiveSession,
    required this.liveSessionEnabled,
    required this.debugLabMessages,
    required this.onAppendDebugLabConversation,
    required this.onClearDebugLabMessages,
    required this.hardwareController,
    required this.systemIndicatorsController,
  });

  final _ChatNavigation chatNavigation;

  final ScrollController
      scrollController;

  final void Function(
    String text,
    List<ChatAttachment> attachments,
  ) onSend;

  final VoidCallback onSettings;
  final VoidCallback scrollToBottom;

  final RuntimeStateController runtimeController;

  final LocalRuntimeState
      runtimeState;

  final String runtimeModeName;

  final VoidCallback
      onStartLiveSession;

  final bool
      liveSessionEnabled;

  final List<ChatMessage>
      debugLabMessages;

  final void Function({
    required String prompt,
    required String response,
  }) onAppendDebugLabConversation;

  final VoidCallback
      onClearDebugLabMessages;

  final ExecutionHardwareController
      hardwareController;

  final SystemIndicatorsController
      systemIndicatorsController;

  @override
  Widget build(
    BuildContext context,
  ) {
    return _ChatBody(
      isWide: false,
      chatNavigation: chatNavigation,
      scrollController:
          scrollController,
      onSend: onSend,
      onSettings:
          onSettings,
      scrollToBottom:
          scrollToBottom,
      runtimeController: runtimeController,
      runtimeState:
          runtimeState,
      runtimeModeName:
          runtimeModeName,
      onStartLiveSession:
          onStartLiveSession,
      liveSessionEnabled:
          liveSessionEnabled,
      debugLabMessages:
          debugLabMessages,
      onAppendDebugLabConversation:
          onAppendDebugLabConversation,
      onClearDebugLabMessages:
          onClearDebugLabMessages,
      hardwareController:
          hardwareController,
      systemIndicatorsController:
          systemIndicatorsController,
    );
  }
}

class _WideLayout
    extends StatelessWidget {
  const _WideLayout({
    required this.chatNavigation,
    required this.scrollController,
    required this.onSend,
    required this.onSettings,
    required this.scrollToBottom,
    required this.runtimeState,
    required this.runtimeController,
    required this.runtimeModeName,
    required this.onStartLiveSession,
    required this.liveSessionEnabled,
    required this.debugLabMessages,
    required this.onAppendDebugLabConversation,
    required this.onClearDebugLabMessages,
    required this.hardwareController,
    required this.systemIndicatorsController,
  });

  final _ChatNavigation chatNavigation;

  final ScrollController
      scrollController;

  final void Function(
    String text,
    List<ChatAttachment> attachments,
  ) onSend;

  final VoidCallback onSettings;
  final VoidCallback scrollToBottom;

  final RuntimeStateController runtimeController;

  final LocalRuntimeState
      runtimeState;

  final String runtimeModeName;

  final VoidCallback
      onStartLiveSession;

  final bool
      liveSessionEnabled;

  final List<ChatMessage>
      debugLabMessages;

  final void Function({
    required String prompt,
    required String response,
  }) onAppendDebugLabConversation;

  final VoidCallback
      onClearDebugLabMessages;

  final ExecutionHardwareController
      hardwareController;

  final SystemIndicatorsController
      systemIndicatorsController;

  @override
  Widget build(
    BuildContext context,
  ) {
    final l10n =
        context.l10n;

    return Row(
      children: [
        SizedBox(
          width: 220,
          child: Container(
            color:
                const Color(0xFF1A1A1A),
            child: SafeArea(
              child: Column(
                crossAxisAlignment:
                    CrossAxisAlignment
                        .start,
                children: [
                  Padding(
                    padding:
                        const EdgeInsets
                            .fromLTRB(
                      20,
                      24,
                      20,
                      8,
                    ),
                    child: Text(
                      l10n.t(
                        'ai_orchestrator',
                      ),
                      style:
                          const TextStyle(
                        color:
                            Colors.white,
                        fontSize: 16,
                        fontWeight:
                            FontWeight.w600,
                      ),
                    ),
                  ),
                  const Divider(
                    color:
                        Colors.white12,
                  ),
                  _SidebarTile(
                    icon: Icons.add,
                    label: 'Nuova chat',
                    onTap: chatNavigation.onNewChat,
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 8,
                    ),
                    child: Text(
                      l10n.t('chat'),
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ),
                  Expanded(
                    child: _ChatSessionList(navigation: chatNavigation),
                  ),
                  const Divider(
                    color:
                        Colors.white12,
                  ),
                  _SidebarTile(
                    icon: Icons
                        .settings_outlined,
                    label:
                        l10n.t(
                      'settings',
                    ),
                    onTap:
                        onSettings,
                  ),
                  const SizedBox(
                    height: 16,
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: _ChatBody(
            isWide: true,
            chatNavigation: chatNavigation,
            scrollController:
                scrollController,
            onSend: onSend,
            onSettings:
                onSettings,
            scrollToBottom:
                scrollToBottom,
            runtimeController: runtimeController,
            runtimeState:
                runtimeState,
            runtimeModeName:
                runtimeModeName,
            onStartLiveSession:
                onStartLiveSession,
            liveSessionEnabled:
                liveSessionEnabled,
            debugLabMessages:
                debugLabMessages,
            onAppendDebugLabConversation:
                onAppendDebugLabConversation,
            onClearDebugLabMessages:
                onClearDebugLabMessages,
            hardwareController:
                hardwareController,
            systemIndicatorsController:
                systemIndicatorsController,
          ),
        ),
      ],
    );
  }
}

class _ChatBody
    extends StatefulWidget {
  const _ChatBody({
    required this.isWide,
    required this.chatNavigation,
    required this.scrollController,
    required this.onSend,
    required this.onSettings,
    required this.scrollToBottom,
    required this.runtimeState,
    required this.runtimeController,
    required this.runtimeModeName,
    required this.onStartLiveSession,
    required this.liveSessionEnabled,
    required this.debugLabMessages,
    required this.onAppendDebugLabConversation,
    required this.onClearDebugLabMessages,
    required this.hardwareController,
    required this.systemIndicatorsController,
  });

  final bool isWide;

  final _ChatNavigation chatNavigation;

  final ScrollController
      scrollController;

  final void Function(
    String text,
    List<ChatAttachment> attachments,
  ) onSend;

  final VoidCallback onSettings;
  final VoidCallback scrollToBottom;

  final RuntimeStateController runtimeController;

  final LocalRuntimeState
      runtimeState;

  final String runtimeModeName;

  final VoidCallback
      onStartLiveSession;

  final bool
      liveSessionEnabled;

  final List<ChatMessage>
      debugLabMessages;

  final void Function({
    required String prompt,
    required String response,
  }) onAppendDebugLabConversation;

  final VoidCallback
      onClearDebugLabMessages;

  final ExecutionHardwareController
      hardwareController;

  final SystemIndicatorsController
      systemIndicatorsController;

  @override
  State<_ChatBody> createState() =>
      _ChatBodyState();
}

class _ChatBodyState
    extends State<_ChatBody> {

  static const String _automaticCloudProviderMenuValue = '__automatic__';
  static const String _automaticLocalModelMenuValue = '__automatic_local__';

  StreamSubscription<RuntimeEventEntry>? _localInferenceLogSubscription;
  String? _lastSuccessfulLocalModelId;
  late LocalModelSelectionMode _lastObservedLocalRoutingMode;

  final DebugLabController
      _debugLabController =
      DebugLabController.instance;

  late final ChatUiPreferencesService
      _chatUiPreferencesService;

  late final ChatAppearanceViewModel
      _appearanceViewModel;

  late final AiRuntimeSettingsService
      _runtimeSettingsService;

  String? _manualCloudProvider;

  // ------------------------------------------------------------
  // MESSAGE EDITING
  // ------------------------------------------------------------

  ChatMessage?
      _editingUserMessage;
  final ChatAudioPlaybackController _audioPlayback =
      ChatAudioPlaybackController.shared;

  bool get _isEditingUserMessage =>
      _editingUserMessage != null;

  @override
  void initState() {
    super.initState();

    _chatUiPreferencesService =
        di.sl<
            ChatUiPreferencesService>();

    _appearanceViewModel =
        ChatAppearanceViewModel();

    _runtimeSettingsService =
        di.sl<AiRuntimeSettingsService>();
    _manualCloudProvider =
        _runtimeSettingsService.manualCloudProvider;
    _lastObservedLocalRoutingMode = _runtimeSettingsService.localModelSelectionMode;
    _localInferenceLogSubscription = RuntimeEventLog.instance.stream.listen(
      _trackSuccessfulLocalInference,
    );

    _debugLabController.addListener(
      _handleDebugLabVisibilityChanged,
    );

    _appearanceViewModel.addListener(
      _handlePresentationStateChanged,
    );

    _runtimeSettingsService.addListener(
      _handleRuntimeSettingsChanged,
    );
    _audioPlayback.addListener(_refreshAudio);

    _loadAssistantTextSize();
  }

  void _refreshAudio() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    StockLocalChatOrigin.disarmFourThread();
    _localInferenceLogSubscription?.cancel();
    _audioPlayback.removeListener(_refreshAudio);
    _debugLabController
        .removeListener(
      _handleDebugLabVisibilityChanged,
    );

    _appearanceViewModel
        .removeListener(
      _handlePresentationStateChanged,
    );

    _runtimeSettingsService
        .removeListener(
      _handleRuntimeSettingsChanged,
    );

    _appearanceViewModel.dispose();

    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _ChatBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chatNavigation.sessionId != widget.chatNavigation.sessionId) {
      StockLocalChatOrigin.disarmFourThread();
      _editingUserMessage = null;
      // The audio transport is shared across conversations.
    }
  }

  void _handleDebugLabVisibilityChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _handlePresentationStateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _handleRuntimeSettingsChanged() {
    if (!mounted) return;
    if (_runtimeSettingsService.runtimeMode != AiRuntimeMode.local ||
        _runtimeSettingsService.localModelSelectionMode != LocalModelSelectionMode.manual) {
      StockLocalChatOrigin.disarmFourThread();
    }
    setState(() {
      _manualCloudProvider = _runtimeSettingsService.manualCloudProvider;
      final mode = _runtimeSettingsService.localModelSelectionMode;
      if (_lastObservedLocalRoutingMode != mode) {
        _lastSuccessfulLocalModelId = null;
        _lastObservedLocalRoutingMode = mode;
      }
    });
  }

  void _trackSuccessfulLocalInference(RuntimeEventEntry entry) {
    if (entry.tag != 'INFERENCE_TIMING' ||
        !entry.message.contains('outcome=success')) {
      return;
    }
    final match = RegExp(
      r'\bmodel=([A-Za-z0-9_.-]{1,80}) mode=local\b',
    ).firstMatch(entry.message);
    final modelId = match?.group(1);
    if (!mounted || modelId == null || modelId == _lastSuccessfulLocalModelId) {
      return;
    }
    setState(() => _lastSuccessfulLocalModelId = modelId);
  }

  Future<void> _setLocalModelSelection(String selection) async {
    StockLocalChatOrigin.disarmFourThread();
    try {
      if (selection == _automaticLocalModelMenuValue) {
        await _runtimeSettingsService.setLocalModelSelectionMode(
          LocalModelSelectionMode.automatic,
        );
      } else {
        // The popup is a snapshot: a refresh/removal may have invalidated the
        // offered row while it was open. Do not select an unverified stale row.
        final current = context.read<ModelDownloadBloc>().state;
        if (!validatedLocalMenuModels(current)
            .any((model) => model.id == selection)) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.l10n.t('local_models_selection_changed')),
          ));
          return;
        }
        // Explicit model selection means MANUAL, even when previously in AUTO.
        context.read<ModelDownloadBloc>().add(
          SelectActiveModel(modelId: selection),
        );
        await _runtimeSettingsService.setLocalModelSelectionMode(
          LocalModelSelectionMode.manual,
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.t('local_routing_save_failed'))),
        );
      }
    }
  }

  void _openAndroidVulkanExperiment({bool boundedOnly = false}) {
    if (!mounted || kIsWeb || defaultTargetPlatform != TargetPlatform.android ||
        context.read<OrchestratorStateEngine>().state is ChatSending ||
        _runtimeSettingsService.runtimeMode != AiRuntimeMode.local ||
        _runtimeSettingsService.localModelSelectionMode != LocalModelSelectionMode.manual) {
      return;
    }
    final state = context.read<ModelDownloadBloc>().state;
    if (state is! ModelsLoaded) return;
    final installed = validatedLocalMenuModels(state);
    for (final model in installed) {
      if (model.id != state.selectedModelId &&
          model.effectiveRuntimeModelId != state.selectedModelId) {
        continue;
      }
      final path = model.localPath;
      if (path == null || path.trim().isEmpty) return;
      final id = model.effectiveRuntimeModelId;
      final experimentSession = 'android-vulkan-experiment-${const Uuid().v4()}';
      Stream<InferenceResponse> runBounded(String prompt, CancellationToken token) =>
          di.sl<InferenceService>().androidVulkanExperiment(
            sessionId: experimentSession, modelId: id, modelPath: path,
            prompt: prompt, callerToken: token, boundedPartialProbe: true);
      Stream<InferenceResponse> runMatchedFourThread(String prompt, CancellationToken token) =>
          di.sl<InferenceService>().androidVulkanExperiment(
            sessionId: experimentSession, modelId: id, modelPath: path,
            prompt: prompt, callerToken: token, boundedPartialProbe: true,
            matchedFourThreadProbe: true);
      void armStockFourThreadPilot() {
        StockLocalChatOrigin.armFourThread(widget.chatNavigation.sessionId, id, path);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(
          'Prova monouso 4 thread attiva per 2 minuti nella chat locale attuale. '
          'Invia una domanda normale. Solo profilo Vulkan parziale 5 layer; '
          'in caso contrario la prova verrà rifiutata; cambi di chat/modello/modalità la disattivano.')));
      }
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => boundedOnly
            ? AndroidVulkanExperimentDialog.bounded(
                modelLabel: model.displayName, runBoundedProbe: runBounded,
                runMatchedFourThreadProbe: id == 'qwen3_4b' ? runMatchedFourThread : null,
                armStockFourThreadPilot: id == 'qwen3_4b' ? armStockFourThreadPilot : null)
            : AndroidVulkanExperimentDialog(
                modelLabel: model.displayName,
                run: (prompt, token) => di.sl<InferenceService>().androidVulkanExperiment(
                  sessionId: experimentSession, modelId: id, modelPath: path,
                  prompt: prompt, callerToken: token),
                runBoundedProbe: runBounded,
                runMatchedFourThreadProbe: id == 'qwen3_4b' ? runMatchedFourThread : null,
                armStockFourThreadPilot: id == 'qwen3_4b' ? armStockFourThreadPilot : null,
              ),
      );
      return;
    }
  }

  Widget _buildLocalModelSelector(Color surfaceColor, {required bool compact,
    required bool allowBoundedProbe}) {
    final l10n = context.l10n;
    final automatic = _runtimeSettingsService.localModelSelectionMode ==
        LocalModelSelectionMode.automatic;

    return BlocBuilder<ModelDownloadBloc, ModelDownloadState>(
      builder: (context, state) {
        final loaded = state is ModelsLoaded ? state : null;
        final installed = validatedLocalMenuModels(state);
        final activeId = automatic
            ? _lastSuccessfulLocalModelId
            : loaded?.selectedModelId;
        AiModel? current;
        for (final model in installed) {
          if (model.id == activeId ||
              model.effectiveRuntimeModelId == activeId) {
            current = model;
            break;
          }
        }
        final displayName = current?.displayName ?? activeId;
        final chipLabel = automatic
            ? displayName == null
                ? 'AUTO'
                : 'AUTO · $displayName'
            : displayName ?? l10n.t('local_routing_manual');

        return ChatLocalModelMenu(
          state: state,
          automatic: automatic,
          automaticValue: _automaticLocalModelMenuValue,
          displayName: displayName,
          surfaceColor: surfaceColor,
          compact: compact,
          onSelected: (value) => unawaited(_setLocalModelSelection(value)),
          onBoundedVulkanProbe: allowBoundedProbe && !kIsWeb &&
                  defaultTargetPlatform == TargetPlatform.android && !automatic
              ? () => _openAndroidVulkanExperiment(boundedOnly: true) : null,
          child: compact
              ? ChatCompactRuntimeSelectorLabel(
                  label: chipLabel,
                  leadingIcon: Icons.memory_outlined,
                  color: const Color(0xFF4ADE80),
                )
              : Container(
                  constraints: const BoxConstraints(maxWidth: 144),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: surfaceColor,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: const Color(0xFF4ADE80).withValues(alpha: 0.35)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                      child: Text(
                        chipLabel,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: const TextStyle(
                          color: Color(0xFF4ADE80),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Icon(Icons.arrow_drop_down, color: Color(0xFF4ADE80), size: 15),
                  ]),
                ),
        );
      },
    );
  }

  Future<void> _setCloudProviderSelection(String selection) async {
    final provider = selection == _automaticCloudProviderMenuValue
        ? null
        : selection;

    try {
      await _runtimeSettingsService.setManualCloudProvider(provider);
      _uiDebugLog(
        action: 'cloud_provider_selection_changed',
        sessionId: widget.chatNavigation.sessionId,
        details: 'mode=${provider == null ? 'automatic' : 'manual'} '
            'provider=${provider ?? 'auto'}',
      );
    } catch (error) {
      _uiDebugLog(
        action: 'cloud_provider_selection_failed',
        sessionId: widget.chatNavigation.sessionId,
        details: 'provider=${provider ?? 'auto'} error=$error',
      );
    }
  }

  String _cloudProviderChipLabel(String? provider) {
    if (provider == null) return 'AUTO';
    return switch (provider) {
      'openAi' => 'OPENAI',
      'gemini' => 'GEMINI',
      'claude' => 'CLAUDE',
      'grok' => 'GROK',
      'copilot' => 'COPILOT',
      _ => provider.toUpperCase(),
    };
  }

  Future<void> _switchRuntimeMode(AiRuntimeMode next) async {
    if (_runtimeSettingsService.runtimeMode == next) return;
    if (context.read<OrchestratorStateEngine>().state is ChatSending) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Attendi la fine della risposta prima di cambiare modalità.'),
      ));
      return;
    }
    StockLocalChatOrigin.disarmFourThread();
    try {
      await _runtimeSettingsService.setRuntimeMode(next);
      // The settings service notifies all runtime-dependent selectors.
      // This changes the *requested* mode, not the actual provider identity.
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Impossibile cambiare la modalità. Riprova.'),
        ));
      }
    }
  }

  String? _actualLastResponseBackend(String? source) {
    final provider = source?.trim();
    if (provider == null || provider.isEmpty) return null;
    if (provider == 'local' || provider == 'android_ffi') {
      return 'LOCAL · modello n/d';
    }
    final cloud = CloudProviderCatalog.definitionFor(provider);
    if (cloud != null) return 'CLOUD · ${cloud.displayName}';
    // Only display a model identity that the inference response persisted.
    // Never infer it from an AUTO preference or the active model in Settings.
    if (RegExp(r'^(qwen|phi|llama|tinyllama|gemma|nemotron|deepseek)',
        caseSensitive: false).hasMatch(provider) &&
        provider.length <= 50) {
      return 'LOCAL · $provider';
    }
    return null;
  }

  Widget _buildRuntimeModePill(Color surfaceColor, {
    required bool compact,
    String? latestResponseProvider,
  }) {
    final current = _runtimeSettingsService.runtimeMode;
    final lastBackend = _actualLastResponseBackend(latestResponseProvider);
    final modeLabel = 'Modalità IA: ${current.name.toUpperCase()}';
    return PopupMenuButton<AiRuntimeMode>(
      key: const Key('chat-runtime-mode-selector'),
      tooltip: compact && lastBackend != null
          ? '$modeLabel\n$lastBackend'
          : modeLabel,
      color: surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      onSelected: (mode) => unawaited(_switchRuntimeMode(mode)),
      itemBuilder: (context) => <PopupMenuEntry<AiRuntimeMode>>[
        ...AiRuntimeMode.values.map((mode) => PopupMenuItem<AiRuntimeMode>(
                value: mode,
                child: Row(children: [
                  SizedBox(
                    width: 24,
                    child: current == mode
                        ? const Icon(Icons.check, size: 18,
                            color: Color(0xFF4ADE80))
                        : null,
                  ),
                  Text(mode.name.toUpperCase()),
                ]),
              )),
        if (compact && lastBackend != null) ...[
          const PopupMenuDivider(),
          PopupMenuItem<AiRuntimeMode>(
            enabled: false,
            child: Text(lastBackend),
          ),
        ],
      ],
      child: compact
          ? ChatCompactRuntimeSelectorLabel(
              label: current.name.toUpperCase(),
              color: Colors.white70,
            )
          : Container(
                constraints: const BoxConstraints(maxWidth: 204),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: surfaceColor,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white12),
                ),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(current.name.toUpperCase(),
                        style: const TextStyle(color: Colors.white70,
                            fontSize: 12, fontWeight: FontWeight.w600)),
                    const SizedBox(width: 4),
                    const Icon(Icons.arrow_drop_down,
                        color: Colors.white38, size: 16),
                  ]),
                  if (lastBackend != null)
                    Text(lastBackend, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFF8AB4F8),
                            fontSize: 10, height: 1.1)),
                ]),
              ),
    );
  }

  Widget _buildCloudProviderSelector(Color surfaceColor, {required bool compact}) {
    final selectedProvider = _manualCloudProvider;
    final automatic = selectedProvider == null;

    return PopupMenuButton<String>(
      key: const Key('chat-cloud-provider-selector'),
      tooltip: automatic
          ? 'Provider Cloud: Automatico'
          : 'Provider Cloud: ${CloudProviderCatalog.definitionFor(selectedProvider)?.displayName ?? selectedProvider}',
      color: surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      onSelected: (selection) {
        unawaited(_setCloudProviderSelection(selection));
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: _automaticCloudProviderMenuValue,
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: automatic
                    ? const Icon(
                        Icons.check,
                        color: Color(0xFF4ADE80),
                        size: 18,
                      )
                    : null,
              ),
              const Text('Automatico'),
            ],
          ),
        ),
        ...CloudProviderCatalog.supportedProviders.map(
          (provider) => PopupMenuItem<String>(
            value: provider,
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  child: selectedProvider == provider
                      ? const Icon(
                          Icons.check,
                          color: Color(0xFF4ADE80),
                          size: 18,
                        )
                      : null,
                ),
                Flexible(
                  child: Text(
                    CloudProviderCatalog.definitionFor(provider)?.displayName ??
                        provider,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
      child: compact
          ? ChatCompactRuntimeSelectorLabel(
              label: _cloudProviderChipLabel(selectedProvider),
              leadingIcon: Icons.cloud_outlined,
              color: automatic ? Colors.white70 : const Color(0xFF4ADE80),
            )
          : Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: surfaceColor,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: automatic
                      ? Colors.white12
                      : const Color(0xFF4ADE80).withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      _cloudProviderChipLabel(selectedProvider),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: automatic
                            ? Colors.white60
                            : const Color(0xFF4ADE80),
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.arrow_drop_down,
                    color: automatic
                        ? Colors.white38
                        : const Color(0xFF4ADE80),
                    size: 15,
                  ),
                ],
              ),
            ),
    );
  }

  void _loadAssistantTextSize() {
    if (!mounted) return;

    _appearanceViewModel
        .updateAssistantTextSize(
      _chatUiPreferencesService
          .assistantMessageTextSize,
    );
  }

  Future<void>
      _setAssistantTextSize(
    AssistantMessageTextSize size,
  ) async {
    try {
      await _chatUiPreferencesService
          .setAssistantMessageTextSize(
        size,
      );

      if (!mounted) return;

      _appearanceViewModel
          .updateAssistantTextSize(
        size,
      );

      _uiDebugLog(
        action:
            'assistant_text_size_changed',
        sessionId:
            widget.chatNavigation.sessionId,
        details:
            'size=${size.name}',
      );
    } catch (error) {
      _uiDebugLog(
        action:
            'assistant_text_size_change_failed',
        sessionId:
            widget.chatNavigation.sessionId,
        details:
            'error=$error',
      );
    }
  }

  void _clearChatDebug() {
    if (!mounted) return;

    _uiDebugLog(
      action:
          'clear_chat_triggered',
      sessionId:
          widget.chatNavigation.sessionId,
    );

    context
        .read<OrchestratorStateEngine>()
        .add(
          DebugClearChatEvent(
            sessionId:
                widget.chatNavigation.sessionId,
          ),
        );

    widget
        .onClearDebugLabMessages();
  }

  void _uiDebugLog({
    required String action,
    required String sessionId,
    String? details,
  }) {
    final timestamp =
        DateTime.now()
            .toIso8601String();

    final suffix =
        details == null
            ? ''
            : ' $details';

    final message =
        '[UI_DEBUG] '
        'action=$action '
        'timestamp=$timestamp '
        'session_id=$sessionId'
        '$suffix';

    debugPrint(message);

    RuntimeEventLog.instance
        .emit(message);
  }

  // ------------------------------------------------------------
  // MESSAGE EDITING
  // ------------------------------------------------------------

  void _startEditingUserMessage(
    ChatMessage message,
  ) {
    if (message.role != 'user') {
      return;
    }

    _uiDebugLog(
      action:
          'user_message_edit_started',
      sessionId:
          widget.chatNavigation.sessionId,
      details:
          'message_id=${message.id} chars=${message.content.length}',
    );

    setState(() {
      _editingUserMessage =
          message;
    });
  }

  void _cancelEditingUserMessage() {
    if (!_isEditingUserMessage) {
      return;
    }

    _uiDebugLog(
      action:
          'user_message_edit_cancelled',
      sessionId:
          widget.chatNavigation.sessionId,
      details:
          'message_id=${_editingUserMessage!.id}',
    );

    setState(() {
      _editingUserMessage =
          null;
    });
  }

  // ── MODIFICA CORRETTA ────────────────────────────────────────
  // Dispatcha EditMessageEvent invece di SendMessageEvent quando
  // si è in modalità modifica. EditMessageEvent tronca la storia
  // al messaggio originale e reinvia il testo modificato.
  void _sendFromComposer(
    String text,
    List<ChatAttachment> attachments,
  ) {
    final wasEditing =
        _isEditingUserMessage;

    final editedMessage =
        _editingUserMessage;

    if (wasEditing &&
        editedMessage != null) {
      _uiDebugLog(
        action:
            'user_message_edit_submitted',
        sessionId:
            widget.chatNavigation.sessionId,
        details:
            'message_id=${editedMessage.id} '
            'new_chars=${text.length}',
      );

      setState(() {
        _editingUserMessage = null;
      });

      context
          .read<OrchestratorStateEngine>()
          .add(
            EditMessageEvent(
              sessionId:
                  widget.chatNavigation.sessionId,
              originalMessageId:
                  editedMessage.id,
              newUserPrompt: text,
              attachments:
                  attachments,
            ),
          );
      return;
    }

    widget.onSend(
      text,
      attachments,
    );
  }

  Future<void> _speakAssistantResponse(ChatMessage message) =>
      _audioPlayback.play(message.content);

  String? _runtimeMessageForState(
    ChatState state,
  ) {
    final message = state is ChatLoaded ? state.runtimeMessage :
        state is ChatSending ? state.runtimeMessage : null;
    return switch (message) {
      OrchestratorStateEngine.stopRequestedNotice => context.l10n.t('stop_response_requested'),
      OrchestratorStateEngine.stopUnavailableNotice => context.l10n.t('stop_response_unavailable'),
      OrchestratorStateEngine.responseStoppedNotice => context.l10n.t('stop_response_done'),
      _ => message,
    };
  }

  @override
  Widget build(
    BuildContext context,
  ) {
    const backgroundColor =
        Color(0xFF131314);

    const surfaceColor =
        Color(0xFF1E1F20);

    // Scope chat notices to the chat Scaffold, not the desktop shell's outer
    // Scaffold. This is necessary for snackbars to respect the composer.
    return ScaffoldMessenger(
      child: BlocConsumer<
        OrchestratorStateEngine,
        ChatState>(
      listener:
          (context, state) {
        if (state is ChatLoaded ||
            state is ChatSending) {
          widget.scrollToBottom();
        }

      },
      builder:
          (context, state) {
        if (state is ChatInitial ||
            state is ChatLoading) {
          return const Scaffold(
            backgroundColor:
                Color(0xFF131314),
            body: Center(
              child:
                  CircularProgressIndicator(
                color:
                    Color(0xFF8AB4F8),
              ),
            ),
          );
        }

        if (state is ChatError) {
          return Scaffold(
            backgroundColor:
                const Color(
              0xFF131314,
            ),
            body: Center(
              child: Padding(
                padding:
                    const EdgeInsets.all(
                  24,
                ),
                child: Text(
                  state.message,
                  style:
                      const TextStyle(
                    color:
                        Colors.redAccent,
                  ),
                  textAlign:
                      TextAlign.center,
                ),
              ),
            ),
          );
        }

        final List<ChatMessage>
            messages =
            state is ChatLoaded
                ? state.messages
                : (state
                        is ChatSending
                    ? state.messages
                    : const <
                        ChatMessage>[]);

        final List<ChatMessage>
            combinedMessages =
            <ChatMessage>[
          ...messages,
          ...widget
              .debugLabMessages,
        ];

        String? latestResponseProvider;
        for (final entry in combinedMessages.reversed) {
          if (entry.role == 'assistant' && !entry.isPending &&
              entry.content.trim().isNotEmpty) {
            latestResponseProvider = entry.provider;
            break;
          }
        }

        final isLoading =
            state is ChatSending;

        Widget chatMainContent =
            Column(
          children: [
            InlineRuntimeNotice(
              key: ValueKey('runtime-notice-${widget.chatNavigation.sessionId}'),
              message: _runtimeMessageForState(state),
              settingsLabel: context.l10n.t('settings'),
              onVulkanExperiment: !isLoading && !kIsWeb &&
                  defaultTargetPlatform == TargetPlatform.android &&
                  _runtimeSettingsService.runtimeMode == AiRuntimeMode.local &&
                  _runtimeSettingsService.localModelSelectionMode == LocalModelSelectionMode.manual
                  ? _openAndroidVulkanExperiment : null,
              onSettings: state is ChatLoaded && state.suggestOpeningSettings
                  ? widget.onSettings
                  : null,
            ),
            Expanded(
              child: Stack(
                children: [
                  DecoratedBox(
                    decoration:
                        BoxDecoration(
                      gradient:
                          LinearGradient(
                        begin:
                            Alignment
                                .topCenter,
                        end:
                            Alignment
                                .bottomCenter,
                        colors: [
                          const Color(
                            0xFF101526,
                          ).withValues(
                            alpha: 0.65,
                          ),
                          const Color(
                            0xFF11192B,
                          ).withValues(
                            alpha: 0.9,
                          ),
                          const Color(
                            0xFF0B0F17,
                          ),
                        ],
                      ),
                    ),
                    child:
                        combinedMessages
                                .isEmpty
                            ? _buildEmptyState(
                                context,
                              )
                            : MediaQuery(
                                data:
                                    MediaQuery.of(
                                  context,
                                ).copyWith(
                                  textScaler:
                                      TextScaler
                                          .linear(
                                    _appearanceViewModel
                                        .textScale,
                                  ),
                                ),
                                child:
                                    HighPerformanceChatList(
                                  controller:
                                      widget
                                          .scrollController,
                                  messages:
                                      combinedMessages,
                                  assistantTextSize:
                                      _appearanceViewModel
                                          .assistantTextSize,
                                  onEditUserMessage:
                                      _startEditingUserMessage,
                                  onSpeakAssistantMessage:
                                      (message) {
                                    unawaited(
                                      _speakAssistantResponse(message),
                                    );
                                  },
                                ),
                              ),
                  ),

                  if (_debugLabController
                          .isVisible ||
                      _appearanceViewModel
                          .debugLabOpen)
                    Positioned(
                      top: 10,
                      left: 10,
                      child:
                          DebugOverlay(
                        onSendThroughChatPipeline:
                            widget
                                .onSend,
                        onRenderVoiceInference:
                            ({
                          required String
                              prompt,
                          required String
                              response,
                        }) {
                          widget
                              .onAppendDebugLabConversation(
                            prompt:
                                prompt,
                            response:
                                response,
                          );
                        },
                        onClearChat:
                            _clearChatDebug,
                        assistantTextSize:
                            _appearanceViewModel
                                .assistantTextSize,
                        onAssistantTextSizeChanged:
                            (size) {
                          unawaited(
                            _setAssistantTextSize(
                              size,
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),

          ],
        );

        final textScaler = MediaQuery.textScalerOf(context);
        final compactRuntimeToolbar = ChatRuntimeAppBar.useCompactLayout(
          MediaQuery.sizeOf(context).width,
          textScaler,
        );
        final mode = _runtimeSettingsService.runtimeMode;

        return Scaffold(
          backgroundColor:
              backgroundColor,
          // Android chat manages IME displacement in its composer, not the body.
          resizeToAvoidBottomInset: !Platform.isAndroid,

          appBar: ChatRuntimeAppBar(
            backgroundColor: backgroundColor,
            compact: compactRuntimeToolbar,
            textScaler: textScaler,
            leading:
                widget.isWide
                    ? null
                    : Builder(
                        builder:
                            (context) =>
                                IconButton(
                          icon:
                              const Icon(
                            Icons.menu,
                            color: Color(
                              0xE6FFFFFF,
                            ),
                          ),
                          onPressed: () =>
                              Scaffold.of(
                                context,
                              ).openDrawer(),
                        ),
                      ),

            runtimeSelector: _buildRuntimeModePill(
              surfaceColor,
              compact: compactRuntimeToolbar,
              latestResponseProvider: latestResponseProvider,
            ),
            modelOrProviderSelector: switch (mode) {
              AiRuntimeMode.local => _buildLocalModelSelector(
                  surfaceColor, compact: compactRuntimeToolbar,
                  allowBoundedProbe: !isLoading),
              AiRuntimeMode.cloud => _buildCloudProviderSelector(
                  surfaceColor, compact: compactRuntimeToolbar),
              _ => null,
            },
            actions: [
              DebugLabTapTarget(controller: _debugLabController),
              PopupMenuButton<int>(
                icon:
                    const Icon(
                  Icons
                      .analytics_outlined,
                  color:
                      Color(0xFF4ADE80),
                ),
                color:
                    surfaceColor,
                shape:
                    RoundedRectangleBorder(
                  borderRadius:
                      BorderRadius.circular(
                    16,
                  ),
                ),
                itemBuilder:
                    (context) => [
                  PopupMenuItem(
                    enabled: false,
                    child:
                        LiveRuntimeMetricsWidget(
                      runtime: widget.runtimeController,
                      hardware: widget.hardwareController,
                      system: widget.systemIndicatorsController,
                    ),
                  ),
                ],
              ),
            ],
          ),

          drawer:
              widget.isWide
                  ? null
                  : Drawer(
                      backgroundColor:
                          surfaceColor,
                      child:
                          SafeArea(
                        child:
                            Column(
                          crossAxisAlignment:
                              CrossAxisAlignment
                                  .start,
                          children: [
                            Padding(
                              padding:
                                  const EdgeInsets.all(
                                16,
                              ),
                              child:
                                  Container(
                                width:
                                    double.infinity,
                                height:
                                    48,
                                decoration:
                                    BoxDecoration(
                                  color:
                                      const Color(
                                    0xFF131314,
                                  ),
                                  borderRadius:
                                      BorderRadius.circular(
                                    24,
                                  ),
                                  border:
                                      Border.all(
                                    color:
                                        Colors.white10,
                                  ),
                                ),
                                child:
                                    TextButton
                                        .icon(
                                  onPressed:
                                      () {
                                    Navigator.of(context).pop();
                                    widget.chatNavigation.onNewChat();
                                  },
                                  icon:
                                      const Icon(
                                    Icons.add,
                                    color:
                                        Color(
                                      0xFF8AB4F8,
                                    ),
                                    size:
                                        20,
                                  ),
                                  label:
                                      const Align(
                                    alignment:
                                        Alignment.centerLeft,
                                    child:
                                        Text(
                                      "Nuova chat",
                                      style:
                                          TextStyle(
                                        color:
                                            Color(
                                          0xE6FFFFFF,
                                        ),
                                        fontWeight:
                                            FontWeight.bold,
                                        fontSize:
                                            14,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),

                            Expanded(
                              child: _ChatSessionList(
                                navigation: widget.chatNavigation,
                                closeDrawer: true,
                              ),
                            ),

                            const Divider(
                              color:
                                  Colors.white12,
                              height: 1,
                            ),

                            Padding(
                              padding:
                                  const EdgeInsets
                                      .symmetric(
                                horizontal:
                                    20,
                                vertical:
                                    14,
                              ),
                              child:
                                  Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment
                                        .start,
                                children: [
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment
                                            .spaceBetween,
                                    children: [
                                      const Text(
                                        "Scala caratteri chat",
                                        style:
                                            TextStyle(
                                          color:
                                              Colors.white70,
                                          fontSize:
                                              12,
                                          fontWeight:
                                              FontWeight.w500,
                                        ),
                                      ),
                                      Text(
                                        "${(_appearanceViewModel.textScale * 100).toInt()}%",
                                        style:
                                            const TextStyle(
                                          color:
                                              Color(
                                            0xFF4ADE80,
                                          ),
                                          fontSize:
                                              12,
                                          fontWeight:
                                              FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                  Slider(
                                    value:
                                        _appearanceViewModel
                                            .textScale,
                                    min:
                                        0.7,
                                    max:
                                        1.7,
                                    divisions:
                                        10,
                                    activeColor:
                                        const Color(
                                      0xFF8AB4F8,
                                    ),
                                    inactiveColor:
                                        Colors.white10,
                                    onChanged:
                                        (double val) =>
                                            _appearanceViewModel
                                                .updateTextScale(
                                      val,
                                    ),
                                  ),
                                ],
                              ),
                            ),

                            const Divider(
                              color:
                                  Colors.white12,
                              height: 1,
                            ),

                            ListTile(
                              leading:
                                  const Icon(
                                Icons
                                    .account_circle_outlined,
                                color:
                                    Colors.white70,
                                size:
                                    22,
                              ),
                              title:
                                  const Text(
                                "Dati personali (opzionale)",
                                style:
                                    TextStyle(
                                  color:
                                      Color(
                                    0xE6FFFFFF,
                                  ),
                                  fontSize:
                                      14,
                                ),
                              ),
                              subtitle:
                                  const Text(
                                "Profilo utente locale",
                                style:
                                    TextStyle(
                                  color:
                                      Colors.white38,
                                  fontSize:
                                      11,
                                ),
                              ),
                              onTap:
                                  () {
                                Navigator.of(
                                  context,
                                ).pop();
                                widget
                                    .onSettings();
                              },
                            ),

                            ListTile(
                              leading:
                                  const Icon(
                                Icons
                                    .terminal_outlined,
                                color:
                                    Colors.white70,
                                size:
                                    22,
                              ),
                              title:
                                  const Text(
                                "Prompt di sistema",
                                style:
                                    TextStyle(
                                  color:
                                      Color(
                                    0xE6FFFFFF,
                                  ),
                                  fontSize:
                                      14,
                                ),
                              ),
                              subtitle:
                                  const Text(
                                "Istruzioni di sistema LLM",
                                style:
                                    TextStyle(
                                  color:
                                      Colors.white38,
                                  fontSize:
                                      11,
                                ),
                              ),
                              onTap:
                                  () {
                                Navigator.of(
                                  context,
                                ).pop();
                                widget
                                    .onSettings();
                              },
                            ),

                            const SizedBox(
                              height: 10,
                            ),
                          ],
                        ),
                      ),
                    ),

          // The runtime notice lives at the top of the chat body; keep the
          // composer independent of notice visibility.
          bottomNavigationBar: AndroidKeyboardAwareComposer(
            enabled: Platform.isAndroid,
            child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
            if (_audioPlayback.isOpen)
              ChatAudioPlaybackBar(
                isPlaying: _audioPlayback.isPlaying,
                isBusy: _audioPlayback.isBusy,
                onStop: () => unawaited(_audioPlayback.stop()),
                onRestart: () => unawaited(_audioPlayback.restart()),
                onClose: _audioPlayback.close,
                realTransport: _audioPlayback.canSeek,
                isPaused: _audioPlayback.isPaused,
                position: _audioPlayback.measuredPlayback.position,
                buffered: _audioPlayback.measuredPlayback.buffered,
                complete: _audioPlayback.measuredPlayback.complete,
                onPause: () => unawaited(_audioPlayback.pause()),
                onResume: () => unawaited(_audioPlayback.resume()),
                onBack: () => unawaited(
                  _audioPlayback.skip(const Duration(seconds: -10)),
                ),
                onForward: () => unawaited(
                  _audioPlayback.skip(const Duration(seconds: 10)),
                ),
                onSeek: (position) => unawaited(_audioPlayback.seek(position)),
              ),
            ChatInputBar(
              key: ValueKey(widget.chatNavigation.sessionId),
              onSend:
                  _sendFromComposer,
              isLoading:
                  isLoading,
              stopRequested: state is ChatSending && state.stopRequested,
              onStopInference: state is ChatSending && state.requestId != null
                  ? () => context.read<OrchestratorStateEngine>().add(
                        StopChatInferenceEvent(
                          sessionId: widget.chatNavigation.sessionId,
                          requestId: state.requestId!,
                        ),
                      )
                  : null,
              onStartLiveSession:
                  widget
                      .onStartLiveSession,
              liveSessionEnabled:
                  widget
                      .liveSessionEnabled,
              editingText:
                  _editingUserMessage
                      ?.content,
              onCancelEdit:
                  _cancelEditingUserMessage,
            ),
            ],
            ),
          ),
          body:
              chatMainContent,
        );
      },
      ),
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
  ) {
    final l10n =
        context.l10n;

    return Center(
      child: Column(
        mainAxisSize:
            MainAxisSize.min,
        children: [
          Container(
            width: 86,
            height: 86,
            decoration:
                BoxDecoration(
              shape:
                  BoxShape.circle,
              gradient:
                  RadialGradient(
                colors: [
                  const Color(
                    0xFF8AB4F8,
                  ).withValues(
                    alpha: 0.28,
                  ),
                  Colors.transparent,
                ],
              ),
              border:
                  Border.all(
                color:
                    const Color(
                  0xFF8AB4F8,
                ).withValues(
                  alpha: 0.14,
                ),
              ),
              boxShadow:
                  const [
                BoxShadow(
                  color:
                      Color(
                    0x3315B6FF,
                  ),
                  blurRadius:
                      26,
                  spreadRadius:
                      2,
                ),
              ],
            ),
            child:
                const Icon(
              Icons.auto_awesome,
              color:
                  Color(
                0xFF8AB4F8,
              ),
              size: 42,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            l10n.t('ai_orchestrator'),
            style:
                const TextStyle(
              color:
                  Colors.white70,
              fontSize: 22,
              fontWeight:
                  FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.t('start_conversation'),
            style:
                TextStyle(
              color:
                  Colors.white.withValues(
                alpha: 0.35,
              ),
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 14),
          Container(
            padding:
                const EdgeInsets
                    .symmetric(
              horizontal: 14,
              vertical: 8,
            ),
            decoration:
                BoxDecoration(
              color:
                  const Color(
                0xFF151A29,
              ).withValues(
                alpha: 0.82,
              ),
              borderRadius:
                  BorderRadius.circular(
                18,
              ),
              border:
                  Border.all(
                color:
                    Colors.white.withValues(
                  alpha: 0.08,
                ),
              ),
            ),
            child:
                Text(
              l10n.t('chat_surface_tagline'),
              style:
                  TextStyle(
                color:
                    Colors.white.withValues(
                  alpha: 0.52,
                ),
                fontSize: 12,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarTile
    extends StatelessWidget {
  const _SidebarTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding:
              const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 12,
          ),
          child: Row(
            children: [
              Icon(
                icon,
                color:
                    const Color(0xFF8AB4F8),
                size: 20,
              ),
              const SizedBox(width: 14),
              Text(
                label,
                style:
                    const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
