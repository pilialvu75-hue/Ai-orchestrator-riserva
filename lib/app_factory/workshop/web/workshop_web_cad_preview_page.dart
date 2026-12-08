import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_status_ribbon.dart';
import 'package:flutter/material.dart';

import 'workshop_web_cad_preview_element_stub.dart'
    if (dart.library.html) 'workshop_web_cad_preview_element_web.dart';

class WorkshopWebCadPreviewPage extends StatelessWidget {
  const WorkshopWebCadPreviewPage({
    super.key,
    required this.projectId,
    required this.description,
  });

  final String projectId;
  final String description;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Studio Stampa 3D')),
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
                tagName: 'aivexus-stl-preview',
                onElementCreated: (element) =>
                    setCadPreviewProject(element, projectId, description),
              ),
            ),
          ],
        ),
      );
}