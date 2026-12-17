import 'dart:typed_data';

import 'package:flutter/material.dart';

/// A local comparison viewer. It never writes to the editor or changes bytes.
class WorkshopWebImageViewer extends StatefulWidget {
  const WorkshopWebImageViewer({
    super.key,
    required this.original,
    required this.revision,
    required this.showOriginal,
    required this.translate,
  });

  final Uint8List original;
  final Uint8List? revision;
  final bool showOriginal;
  final String Function(String) translate;

  @override
  State<WorkshopWebImageViewer> createState() => _WorkshopWebImageViewerState();
}

class _WorkshopWebImageViewerState extends State<WorkshopWebImageViewer> {
  static const _minScale = 1.0;
  static const _maxScale = 5.0;
  final _transform = TransformationController();
  late bool _showOriginal = widget.showOriginal || widget.revision == null;

  void _scale(double factor, Size viewport) {
    // Reuse the center-anchored zoom from the earlier #1440 viewer.
    final current = _transform.value.getMaxScaleOnAxis();
    final next = (current * factor).clamp(_minScale, _maxScale).toDouble();
    if (next == _minScale) {
      _transform.value = Matrix4.identity();
      return;
    }
    final center = viewport.center(Offset.zero);
    final scene = _transform.toScene(center);
    _transform.value = Matrix4.identity()
      ..setEntry(0, 0, next)
      ..setEntry(1, 1, next)
      ..setEntry(
        0,
        3,
        (center.dx - scene.dx * next)
            .clamp(viewport.width * (1 - next), 0.0)
            .toDouble(),
      )
      ..setEntry(
        1,
        3,
        (center.dy - scene.dy * next)
            .clamp(viewport.height * (1 - next), 0.0)
            .toDouble(),
      );
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.translate;
    return Dialog.fullscreen(
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Text(tr(_showOriginal ? 'Foto originale' : 'Foto modificata')),
          actions: [
            IconButton(
              tooltip: tr('Chiudi anteprima'),
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final viewport = constraints.biggest;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        InteractiveViewer(
                          transformationController: _transform,
                          minScale: _minScale,
                          maxScale: _maxScale,
                          trackpadScrollCausesScale: true,
                          child: SizedBox.fromSize(
                            size: viewport,
                            child: Image.memory(
                              _showOriginal
                                  ? widget.original
                                  : widget.revision!,
                              fit: BoxFit.contain,
                              semanticLabel: tr(_showOriginal
                                  ? 'Foto originale'
                                  : 'Foto modificata'),
                              errorBuilder: (_, __, ___) => Center(
                                child: Text(
                                  tr('Anteprima non disponibile.'),
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: Material(
                            color: Theme.of(context).colorScheme.surface,
                            borderRadius: BorderRadius.circular(20),
                            child: ValueListenableBuilder<Matrix4>(
                              valueListenable: _transform,
                              builder: (context, matrix, child) {
                                final scale = matrix.getMaxScaleOnAxis();
                                return Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: tr('Riduci zoom'),
                                      onPressed: scale > _minScale + 0.001
                                          ? () => _scale(1 / 1.5, viewport)
                                          : null,
                                      icon: const Icon(Icons.zoom_out),
                                    ),
                                    IconButton(
                                      tooltip: tr('Ripristina zoom'),
                                      onPressed: () =>
                                          _transform.value = Matrix4.identity(),
                                      icon: const Icon(Icons.center_focus_weak),
                                    ),
                                    IconButton(
                                      tooltip: tr('Aumenta zoom'),
                                      onPressed: scale < _maxScale - 0.001
                                          ? () => _scale(1.5, viewport)
                                          : null,
                                      icon: const Icon(Icons.zoom_in),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              if (widget.revision != null)
                Material(
                  color: Theme.of(context).colorScheme.surface,
                  child: Center(
                    child: TextButton(
                      onPressed: () =>
                          setState(() => _showOriginal = !_showOriginal),
                      child: Text(tr(_showOriginal
                          ? 'Mostra modifica'
                          : 'Mostra originale')),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
