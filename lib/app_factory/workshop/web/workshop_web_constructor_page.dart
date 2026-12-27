import 'package:ai_orchestrator/app_factory/workshop/domains/shared/aivexus_project_extension.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'workshop_web_guided_project_page.dart';
import 'workshop_web_guided_project.dart';
import 'workshop_web_guided_planner.dart';
import 'workshop_web_project_storage.dart';

/// Navigation-only conversation entry point: use the existing editable
/// project/studio workflows. Never infer, persist a draft or grant access here.
class WorkshopWebConstructorPage extends StatefulWidget {
  const WorkshopWebConstructorPage({
    super.key,
    required this.onNewProject,
    required this.onOpenDraft,
    required this.onNewWebApp,
    required this.onNewPhoto,
    required this.onOpenImages,
    required this.onOpenComics,
    this.storage,
    this.guidedPlanner,
    this.guidedNavigationToken,
  });

  final ValueChanged<AivexusProjectKind> onNewProject;
  final void Function(AivexusProjectKind, String) onOpenDraft;
  final VoidCallback onNewWebApp;
  final VoidCallback onNewPhoto;
  final VoidCallback onOpenImages;
  final VoidCallback onOpenComics;
  final WorkshopWebProjectStorage? storage;
  final WorkshopWebGuidedPlanner? guidedPlanner;
  final Object? Function()? guidedNavigationToken;

  @override
  State<WorkshopWebConstructorPage> createState() =>
      _WorkshopWebConstructorPageState();
}

class _WorkshopWebConstructorPageState
    extends State<WorkshopWebConstructorPage> {
  // Match the existing Web generator's public input ceiling. This composer
  // is a handoff, not generation: it does not truncate overlong input.
  static const _maxBriefLength = 8000;
  final _brief = TextEditingController();
  bool _guidedOpen = false;
  AivexusProjectKind _kind = AivexusProjectKind.software;

  bool get _canOpenDraft =>
      _brief.text.trim().isNotEmpty && _brief.text.length <= _maxBriefLength;

  @override
  void dispose() {
    _brief.dispose();
    super.dispose();
  }

  void _openDraft() {
    if (!_canOpenDraft) return;
    // Keep the text editable here as well if navigation is busy. The existing
    // chooser owns validation, proposal generation and explicit approval.
    widget.onOpenDraft(_kind, _brief.text);
  }

  @override
  Widget build(BuildContext context) {
    if (_guidedOpen && widget.storage != null) {
      return WorkshopWebGuidedProjectPage(key:ValueKey(widget.storage!.accountScope), storage: widget.storage!, planner:widget.guidedPlanner,
          navigationToken:widget.guidedNavigationToken,
          onOpenToolDraft: widget.guidedNavigationToken==null ? null : (capability, brief) {
            // Same existing editable chooser as the normal Costruttore.
            // Only the two supported capabilities are routed; no execution.
            switch (capability) {
              case GuidedToolCapability.cad:
                widget.onOpenDraft(AivexusProjectKind.cad, brief);
                break;
              case GuidedToolCapability.appBuilder:
                widget.onOpenDraft(AivexusProjectKind.software, brief);
                break;
              default:
                break;
            }
          }, onBack: () => setState(() => _guidedOpen = false));
    }
    String tr(String source) => WorkshopWebLanguageScope.tr(context, source);
    final colors = Theme.of(context).colorScheme;
    final kinds = <(AivexusProjectKind, String)>[
      (AivexusProjectKind.software, 'Applicazioni'),
      (AivexusProjectKind.cad, 'Stampa 3D'),
      (AivexusProjectKind.game, 'Videogiochi'),
    ];
    final entries = <({
      String id,
      String title,
      String detail,
      IconData icon,
      VoidCallback open
    })>[
      (
        id: 'app',
        title: 'Applicazioni',
        detail: 'Descrivi l’app e prepara una proposta da approvare.',
        icon: Icons.apps_outlined,
        open: () => widget.onNewProject(AivexusProjectKind.software),
      ),
      (
        id: '3d',
        title: 'Stampa 3D',
        detail:
            'Crea una bozza da descrizione o fotografia; apri poi lo Studio 3D.',
        icon: Icons.view_in_ar_outlined,
        open: () => widget.onNewProject(AivexusProjectKind.cad),
      ),
      (
        id: 'game',
        title: 'Videogiochi',
        detail: 'Crea una bozza di gioco 2D per il browser.',
        icon: Icons.sports_esports_outlined,
        open: () => widget.onNewProject(AivexusProjectKind.game),
      ),
      (
        id: 'images',
        title: 'Immagini',
        detail: 'Apri lo Studio per lavorare sulle immagini.',
        icon: Icons.image_outlined,
        open: widget.onOpenImages,
      ),
      (
        id: 'comics',
        title: 'Fumetti',
        detail: 'Apri lo Studio per preparare un fumetto.',
        icon: Icons.auto_stories_outlined,
        open: widget.onOpenComics,
      ),
    ];

    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: SingleChildScrollView(
            key: const Key('web_constructor_menu'),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr('Cosa vuoi creare?'),
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 8),
                        Text(tr(
                            'Scegli un tipo e descrivi il risultato. Aprire la bozza non avvia generazioni.')),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    border: Border.all(color: colors.outlineVariant),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButton<AivexusProjectKind>(
                        key: const Key('web_constructor_draft_kind'),
                        value: _kind,
                        isExpanded: true,
                        items: [
                          for (final (kind, title) in kinds)
                            DropdownMenuItem<AivexusProjectKind>(
                              value: kind,
                              child: Text('${tr('Tipo')} · ${tr(title)}'),
                            ),
                        ],
                        onChanged: (kind) {
                          if (kind != null) setState(() => _kind = kind);
                        },
                      ),
                      TextField(
                        key: const Key('web_constructor_brief'),
                        controller: _brief,
                        minLines: 2,
                        maxLines: 5,
                        maxLength: _maxBriefLength,
                        maxLengthEnforcement: MaxLengthEnforcement.none,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: tr('Scrivi cosa vuoi creare'),
                          border: InputBorder.none,
                          errorText: _brief.text.length > _maxBriefLength
                              ? tr('Testo troppo lungo: riducilo prima di continuare.')
                              : null,
                        ),
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: FilledButton.icon(
                          key: const Key('web_constructor_open_draft'),
                          onPressed: _canOpenDraft ? _openDraft : null,
                          icon: const Icon(Icons.arrow_upward),
                          label: Text(tr('Apri bozza modificabile')),
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.storage != null) ...[
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const Key('web_constructor_guided'),
                    onPressed: () => setState(() => _guidedOpen = true),
                    icon: const Icon(Icons.checklist),
                    label: Text(guidedLabel(context, 'title')),
                  ),
                ],
                const SizedBox(height: 18),
                Text(tr(
                    'Scegli un percorso: aprire il menu non avvia generazioni.')),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final entry in entries)
                      Tooltip(
                        message: tr(entry.detail),
                        child: OutlinedButton.icon(
                          key: Key('web_constructor_${entry.id}'),
                          onPressed: entry.open,
                          icon: Icon(entry.icon),
                          label: Text(tr(entry.title)),
                        ),
                      ),
                    OutlinedButton.icon(
                      key: const Key('web_constructor_web_only'),
                      onPressed: widget.onNewWebApp,
                      icon: const Icon(Icons.web),
                      label: Text('${tr('Applicazioni')} · Web'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('web_constructor_photo'),
                      onPressed: widget.onNewPhoto,
                      icon: const Icon(Icons.add_a_photo_outlined),
                      label: Text('${tr('Stampa 3D')} · ${tr('Da foto')}'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
