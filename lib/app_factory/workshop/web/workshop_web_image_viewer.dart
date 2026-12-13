import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Keeps the finished artwork large without reprocessing or requesting it again.
class WorkshopWebImageViewer extends StatefulWidget {
  const WorkshopWebImageViewer({
    super.key,
    required this.bytes,
    required this.title,
    required this.closeLabel,
    required this.zoomInLabel,
    required this.zoomOutLabel,
    required this.resetLabel,
    required this.imageError,
  });

  final Uint8List bytes;
  final String title;
  final String closeLabel;
  final String zoomInLabel;
  final String zoomOutLabel;
  final String resetLabel;
  final String imageError;

  @override
  State<WorkshopWebImageViewer> createState() => _WorkshopWebImageViewerState();
}

class _WorkshopWebImageViewerState extends State<WorkshopWebImageViewer> {
  final _transform = TransformationController();

  void _zoom(double multiplier, Size viewport) {
    final current = _transform.value.getMaxScaleOnAxis();
    final next = (current * multiplier).clamp(1.0, 5.0).toDouble();
    if (next == 1) {
      _reset();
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
              .toDouble())
      ..setEntry(
          1,
          3,
          (center.dy - scene.dy * next)
              .clamp(viewport.height * (1 - next), 0.0)
              .toDouble());
  }

  void _reset() => _transform.value = Matrix4.identity();

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          title: Text(widget.title),
          leading: IconButton(
            tooltip: widget.closeLabel,
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              return Stack(
                fit: StackFit.expand,
                children: [
                  InteractiveViewer(
                    transformationController: _transform,
                    minScale: 1,
                    maxScale: 5,
                    child: Image.memory(
                      widget.bytes,
                      fit: BoxFit.contain,
                      semanticLabel: widget.title,
                      errorBuilder: (context, error, stackTrace) => Center(
                        child: Text(widget.imageError,
                            style: const TextStyle(color: Colors.white)),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 12,
                    right: 12,
                    child: Material(
                      elevation: 3,
                      borderRadius: BorderRadius.circular(28),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: widget.zoomOutLabel,
                            icon: const Icon(Icons.zoom_out),
                            onPressed: () => _zoom(1 / 1.5, size),
                          ),
                          IconButton(
                            tooltip: widget.resetLabel,
                            icon: const Icon(Icons.fit_screen),
                            onPressed: _reset,
                          ),
                          IconButton(
                            tooltip: widget.zoomInLabel,
                            icon: const Icon(Icons.zoom_in),
                            onPressed: () => _zoom(1.5, size),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
}
