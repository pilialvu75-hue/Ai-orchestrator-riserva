import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:ai_orchestrator/app/app_shell.dart';
import 'package:ai_orchestrator/app/desktop/desktop_workspace_scope.dart';
import 'package:ai_orchestrator/features/chat/presentation/pages/chat_page.dart';
import 'package:ai_orchestrator/features/computer_use/computer_use_build_policy.dart';
import 'package:ai_orchestrator/features/computer_use/presentation/computer_use_lab_page.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_page.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_bloc.dart';
import 'package:ai_orchestrator/features/settings/presentation/pages/settings_page.dart';

/// The desktop launcher exposes only existing entry points. No provider,
/// inference engine or policy is selected by opening a tab.
enum DesktopWorkspaceDestination {
  assistant('Assistente', Icons.chat_bubble_outline),
  workshop('Cantiere', Icons.construction),
  imageStudio('Image Studio', Icons.image_outlined),
  computerUse('Computer Use', Icons.desktop_windows_outlined),
  settings('Impostazioni', Icons.settings_outlined);

  const DesktopWorkspaceDestination(this.title, this.icon);
  final String title;
  final IconData icon;
}

/// Native Windows workspace. New tabs are lightweight launchers; only the
/// explicitly chosen feature is instantiated. The update/diagnostics host
/// belongs to the window, not any one tab.
class DesktopAppShell extends StatefulWidget {
  const DesktopAppShell({super.key, this.featureBuilderForTesting,
    this.computerUseAvailableForTesting});

  @visibleForTesting
  final Widget Function(BuildContext, DesktopWorkspaceDestination)?
      featureBuilderForTesting;

  @visibleForTesting
  final bool? computerUseAvailableForTesting;

  @override
  State<DesktopAppShell> createState() => _DesktopAppShellState();
}

class _DesktopAppShellState extends State<DesktopAppShell> {
  final List<_DesktopWorkspaceEntry> _workspaces = <_DesktopWorkspaceEntry>[];
  int _activeIndex = 0;
  int _nextWorkspaceId = 1;
  bool _closingWorkspace = false;
  bool _navigationRefreshScheduled = false;
  final ScrollController _tabsScroll = ScrollController();
  static const double _tabWidth = 176;
  static const double _tabGap = 4;

  _DesktopWorkspaceEntry get _activeWorkspace => _workspaces[_activeIndex];

  bool get _computerUseAvailable => widget.computerUseAvailableForTesting ??
      (ComputerUseLabBuildPolicy.enabled && !kIsWeb &&
          defaultTargetPlatform == TargetPlatform.windows);

  Iterable<DesktopWorkspaceDestination> get _destinations =>
      DesktopWorkspaceDestination.values.where((value) =>
          value != DesktopWorkspaceDestination.computerUse ||
          _computerUseAvailable);

  @override
  void initState() {
    super.initState();
    _workspaces.add(_createWorkspace());
  }

  _DesktopWorkspaceEntry _createWorkspace() {
    final entry = _DesktopWorkspaceEntry(id: _nextWorkspaceId++);
    entry.observer.onChanged = _refreshNavigation;
    return entry;
  }

  void _refreshNavigation() {
    if (_navigationRefreshScheduled) return;
    _navigationRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _navigationRefreshScheduled = false;
      if (mounted) setState(() {});
    });
  }

  void _revealActiveTab() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_tabsScroll.hasClients) return;
      final position = _tabsScroll.position;
      final start = _activeIndex * (_tabWidth + _tabGap);
      final end = start + _tabWidth;
      final target = start < position.pixels ? start :
          end > position.pixels + position.viewportDimension
              ? end - position.viewportDimension : position.pixels;
      final bounded = target.clamp(position.minScrollExtent,
          position.maxScrollExtent).toDouble();
      if (bounded != position.pixels) _tabsScroll.jumpTo(bounded);
    });
  }

  void _selectWorkspace(int index) {
    setState(() => _activeIndex = index);
    _revealActiveTab();
  }

  void _addWorkspace() {
    setState(() {
      _workspaces.add(_createWorkspace());
      _activeIndex = _workspaces.length - 1;
    });
    _revealActiveTab();
  }

  void _openDestination(DesktopWorkspaceDestination destination,
      {bool forceNewWorkshop = false}) {
    if (!_destinations.contains(destination)) return;
    // The existing Assistant owns a shared active-chat/consent runtime;
    // do not instantiate duplicate Assistant or other singleton surfaces.
    if (destination != DesktopWorkspaceDestination.workshop) {
      final existing = _workspaces.indexWhere(
        (entry) => entry.destination == destination,
      );
      if (existing >= 0) {
        _selectWorkspace(existing);
        return;
      }
    }
    setState(() {
      if (_activeWorkspace.destination != null || forceNewWorkshop) {
        _workspaces.add(_createWorkspace());
        _activeIndex = _workspaces.length - 1;
      }
      _activeWorkspace.destination = destination;
      _activeWorkspace.title = destination.title;
    });
    _revealActiveTab();
  }

  void _openNewCantiereWorkspace() => _openDestination(
      DesktopWorkspaceDestination.workshop, forceNewWorkshop: true);

  void _renameWorkspace(int id, String rawTitle) {
    final title = rawTitle.trim();
    if (title.isEmpty) return;
    final index = _workspaces.indexWhere((entry) => entry.id == id);
    if (index < 0 || _workspaces[index].title == title) return;
    // Recovery can emit a title while its widget tree is being built.
    _workspaces[index].title = title;
    _refreshNavigation();
  }

  void _registerBeforeClose(int id, Future<void> Function() callback) {
    final index = _workspaces.indexWhere((entry) => entry.id == id);
    if (index >= 0) _workspaces[index].beforeClose = callback;
  }

  bool get _canPop =>
      _activeWorkspace.navigatorKey.currentState?.canPop() ?? false;

  // Home is a launcher, not a destructive reset of a running feature.
  void _goHome() {
    final existing = _workspaces.indexWhere((entry) => entry.destination == null);
    if (existing >= 0) {
      _selectWorkspace(existing);
    } else {
      _addWorkspace();
    }
  }

  Future<void> _goBack() async {
    await _activeWorkspace.navigatorKey.currentState?.maybePop();
  }

  Future<void> _closeWorkspace(int id) async {
    if (_closingWorkspace) return;
    final index = _workspaces.indexWhere((entry) => entry.id == id);
    if (index < 0) return;
    final workspace = _workspaces[index];
    if (_workspaces.length == 1 && workspace.destination == null) return;
    _closingWorkspace = true;
    try {
      if (workspace.destination != null) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Chiudere la scheda?'),
            content: Text(workspace.destination == DesktopWorkspaceDestination.workshop
                ? 'La scheda “${workspace.title}” verrà chiusa. Il progetto Cantiere viene parcheggiato prima della chiusura e resta recuperabile da Progetti.'
                : 'La scheda “${workspace.title}” verrà chiusa.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Annulla'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Chiudi scheda'),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
      }

      try {
        await workspace.beforeClose?.call();
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(
            'Impossibile parcheggiare la scheda “${workspace.title}”: $error',
          )));
        return;
      }
      if (!mounted) return;

      final currentIndex = _workspaces.indexWhere((entry) => entry.id == id);
      if (currentIndex < 0) return;
      setState(() {
        workspace.observer.onChanged = null;
        _workspaces.removeAt(currentIndex);
        if (_workspaces.isEmpty) _workspaces.add(_createWorkspace());
        if (_activeIndex > currentIndex) {
          _activeIndex -= 1;
        } else if (_activeIndex >= _workspaces.length) {
          _activeIndex = _workspaces.length - 1;
        }
      });
      _revealActiveTab();
    } finally {
      _closingWorkspace = false;
    }
  }

  Widget _feature(BuildContext context, DesktopWorkspaceDestination destination) {
    final override = widget.featureBuilderForTesting;
    if (override != null) return override(context, destination);
    return switch (destination) {
      DesktopWorkspaceDestination.assistant => const ChatPage(),
      DesktopWorkspaceDestination.workshop => const AppShell(
          openWorkshopOnStart: true, desktopWorkshopTab: true),
      DesktopWorkspaceDestination.imageStudio => const ImageStudioPage(),
      DesktopWorkspaceDestination.computerUse => const ComputerUseLabPage(),
      DesktopWorkspaceDestination.settings => BlocProvider.value(
          value: context.read<ModelDownloadBloc>(), child: const SettingsPage()),
    };
  }

  Widget _workspaceContent(_DesktopWorkspaceEntry workspace, bool active) {
    final destination = workspace.destination;
    if (destination == null) {
      return _DesktopLauncher(
        key: ValueKey(workspace.id),
        destinations: _destinations.toList(growable: false),
        onSelect: _openDestination,
      );
    }
    return TickerMode(
      key: ValueKey(workspace.id),
      enabled: active,
      child: DesktopWorkspaceScope(
        workspaceId: workspace.id,
        isActive: active,
        openNewCantiereTab: _openNewCantiereWorkspace,
        renameWorkspace: (title) => _renameWorkspace(workspace.id, title),
        registerBeforeClose: (callback) =>
            _registerBeforeClose(workspace.id, callback),
        child: Navigator(
          key: workspace.navigatorKey,
          observers: [workspace.observer],
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            settings: RouteSettings(name: destination.name),
            builder: (context) => _feature(context, destination),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    for (final workspace in _workspaces) {
      workspace.observer.onChanged = null;
    }
    _tabsScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppShell(
      desktopWindowChild: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              Material(
                elevation: 1,
                color: theme.colorScheme.surface,
                child: SizedBox(
                  height: 50,
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Indietro',
                        onPressed: _canPop ? _goBack : null,
                        icon: const Icon(Icons.arrow_back),
                      ),
                      IconButton(
                        tooltip: 'Menu principale',
                        onPressed: _goHome,
                        icon: const Icon(Icons.home_outlined),
                      ),
                      PopupMenuButton<DesktopWorkspaceDestination>(
                        tooltip: 'Menu funzioni',
                        icon: const Icon(Icons.menu),
                        onSelected: _openDestination,
                        itemBuilder: (_) => [
                          for (final destination in _destinations)
                            PopupMenuItem(
                              value: destination,
                              child: Row(
                                children: [
                                  Icon(destination.icon, size: 19),
                                  const SizedBox(width: 10),
                                  Text(destination.title),
                                ],
                              ),
                            ),
                        ],
                      ),
                      const VerticalDivider(width: 8, indent: 10, endIndent: 10),
                      Expanded(
                        child: ListView.separated(
                          controller: _tabsScroll,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          itemCount: _workspaces.length,
                          separatorBuilder: (_, __) => const SizedBox(width: _tabGap),
                          itemBuilder: (context, index) {
                            final workspace = _workspaces[index];
                            return _DesktopWorkspaceTab(
                              key: ValueKey('tab-${workspace.id}'),
                              title: workspace.title,
                              icon: workspace.destination?.icon ?? Icons.tab_outlined,
                              selected: index == _activeIndex,
                              onSelect: () => _selectWorkspace(index),
                              onClose: () => _closeWorkspace(workspace.id),
                            );
                          },
                        ),
                      ),
                      IconButton(
                        tooltip: 'Nuova scheda',
                        onPressed: _addWorkspace,
                        icon: const Icon(Icons.add),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: IndexedStack(
                  index: _activeIndex,
                  children: [
                    for (int i = 0; i < _workspaces.length; i++)
                      _workspaceContent(_workspaces[i], i == _activeIndex),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopWorkspaceEntry {
  _DesktopWorkspaceEntry({required this.id});

  final int id;
  String title = 'Nuova scheda';
  DesktopWorkspaceDestination? destination;
  final navigatorKey = GlobalKey<NavigatorState>();
  final observer = _DesktopNavigationObserver();
  Future<void> Function()? beforeClose;
}

/// Single responsive launcher; no feature services or pages are built here.
class _DesktopLauncher extends StatelessWidget {
  const _DesktopLauncher({super.key, required this.destinations,
    required this.onSelect});
  final List<DesktopWorkspaceDestination> destinations;
  final ValueChanged<DesktopWorkspaceDestination> onSelect;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.tab_outlined, size: 40,
                color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 12),
              Text('AI Orchestrator',
                style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 6),
              const Text('Scegli una funzione per questa scheda.',
                textAlign: TextAlign.center),
              const SizedBox(height: 22),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final destination in destinations)
                    OutlinedButton.icon(
                      key: ValueKey('launcher-${destination.name}'),
                      onPressed: () => onSelect(destination),
                      icon: Icon(destination.icon),
                      label: Text(destination.title),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopWorkspaceTab extends StatelessWidget {
  const _DesktopWorkspaceTab({super.key, required this.title, required this.icon,
    required this.selected, required this.onSelect, required this.onClose});
  final String title;
  final IconData icon;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? theme.colorScheme.surfaceContainerHighest
            : theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
        child: InkWell(
          onTap: onSelect,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
          child: SizedBox(
            width: _DesktopAppShellState._tabWidth,
            child: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 17),
                  const SizedBox(width: 7),
                  Flexible(child: Text(title, maxLines: 1,
                    overflow: TextOverflow.ellipsis)),
                  IconButton(
                    tooltip: 'Chiudi scheda',
                    visualDensity: VisualDensity.compact,
                    onPressed: onClose,
                    icon: const Icon(Icons.close, size: 16),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopNavigationObserver extends NavigatorObserver {
  VoidCallback? onChanged;
  void _notify() => onChanged?.call();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _notify();
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _notify();
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _notify();
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _notify();
}
