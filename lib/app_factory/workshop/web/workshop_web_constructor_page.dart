import 'package:ai_orchestrator/app_factory/workshop/domains/shared/aivexus_project_extension.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';

/// Navigation-only entry point: use the existing project/studio workflows,
/// never start inference, persist a draft or grant access from this menu.
class WorkshopWebConstructorPage extends StatelessWidget {
  const WorkshopWebConstructorPage({
    super.key,
    required this.onNewProject,
    required this.onNewWebApp,
    required this.onNewPhoto,
    required this.onOpenImages,
    required this.onOpenComics,
  });

  final ValueChanged<AivexusProjectKind> onNewProject;
  final VoidCallback onNewWebApp;
  final VoidCallback onNewPhoto;
  final VoidCallback onOpenImages;
  final VoidCallback onOpenComics;

  @override
  Widget build(BuildContext context) {
    String tr(String source) => WorkshopWebLanguageScope.tr(context, source);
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
        open: () => onNewProject(AivexusProjectKind.software),
      ),
      (
        id: '3d',
        title: 'Stampa 3D',
        detail:
            'Crea una bozza da descrizione o fotografia; apri poi lo Studio 3D.',
        icon: Icons.view_in_ar_outlined,
        open: () => onNewProject(AivexusProjectKind.cad),
      ),
      (
        id: 'game',
        title: 'Videogiochi',
        detail: 'Crea una bozza di gioco 2D per il browser.',
        icon: Icons.sports_esports_outlined,
        open: () => onNewProject(AivexusProjectKind.game),
      ),
      (
        id: 'images',
        title: 'Immagini',
        detail: 'Apri lo Studio per lavorare sulle immagini.',
        icon: Icons.image_outlined,
        open: onOpenImages,
      ),
      (
        id: 'comics',
        title: 'Fumetti',
        detail: 'Apri lo Studio per preparare un fumetto.',
        icon: Icons.auto_stories_outlined,
        open: onOpenComics,
      ),
    ];

    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1050),
          child: SingleChildScrollView(
            key: const Key('web_constructor_menu'),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr('Cosa vuoi creare?'),
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 8),
                Text(tr(
                    'Scegli un percorso: aprire il menu non avvia generazioni.')),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('web_constructor_web_only'),
                      onPressed: onNewWebApp,
                      icon: const Icon(Icons.web),
                      label: Text('${tr('Applicazioni')} · Web'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('web_constructor_photo'),
                      onPressed: onNewPhoto,
                      icon: const Icon(Icons.add_a_photo_outlined),
                      label: Text('${tr('Stampa 3D')} · ${tr('Da foto')}'),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                LayoutBuilder(
                  builder: (context, constraints) {
                    const gap = 12.0;
                    final columns = constraints.maxWidth >= 660 ? 2 : 1;
                    final width =
                        (constraints.maxWidth - gap * (columns - 1)) / columns;
                    return Wrap(
                      spacing: gap,
                      runSpacing: gap,
                      children: [
                        for (final entry in entries)
                          SizedBox(
                            width: width,
                            child: Card(
                              margin: EdgeInsets.zero,
                              child: ListTile(
                                key: Key('web_constructor_${entry.id}'),
                                contentPadding: const EdgeInsets.all(16),
                                leading: Icon(entry.icon, size: 28),
                                title: Text(
                                  tr(entry.title),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600),
                                ),
                                subtitle: Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(tr(entry.detail)),
                                ),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: entry.open,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
