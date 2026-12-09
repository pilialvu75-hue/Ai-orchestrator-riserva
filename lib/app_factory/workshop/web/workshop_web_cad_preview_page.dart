import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_status_ribbon.dart';
import 'package:flutter/material.dart';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cad_preview_element_stub.dart'
    if (dart.library.html) 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cad_preview_element_web.dart';

class WorkshopWebCadPreviewPage extends StatelessWidget {
  const WorkshopWebCadPreviewPage({
    super.key,
    required this.projectId,
    required this.description,
    required this.title,
  });

  final String projectId;
  final String description;
  final String title;

  @override
  Widget build(BuildContext context) {
    final language = WorkshopWebLanguageScope.maybeOf(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(language?.text('Studio Stampa 3D') ?? 'Studio Stampa 3D'),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: WorkshopWebStatusRibbon(
              status: WorkshopWebRibbonStatus.inTrial,
            ),
          ),
          Expanded(
            child: HtmlElementView.fromTagName(
              key: ValueKey(language?.code),
              tagName: 'aivexus-stl-preview',
              onElementCreated: (element) => setCadPreviewProject(
                element,
                projectId,
                description,
                language?.code ?? 'it',
                title,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
