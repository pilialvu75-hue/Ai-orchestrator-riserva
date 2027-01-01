import 'package:flutter/material.dart';

import 'workshop_web_language.dart';

/// Readiness is descriptive, not an access grant or a generation gate.
enum WorkshopWebProjectTypeReadiness {
  inProgress,
  notWorking;

  String get label => switch (this) {
        WorkshopWebProjectTypeReadiness.inProgress => 'Lavori in corso',
        WorkshopWebProjectTypeReadiness.notWorking => 'Non funzionante',
      };

  Color get accent => switch (this) {
        WorkshopWebProjectTypeReadiness.inProgress => const Color(0xFFFFCF32),
        WorkshopWebProjectTypeReadiness.notWorking => const Color(0xFFFF5656),
      };
}

/// Keep the unmodified Material chip inside a small striped safety frame.
/// The foreground paint is confined to the outer ring; it never covers
/// the label, icon, selected background or focus indication of the chip.
final class WorkshopWebProjectTypeStatusFrame extends StatelessWidget {
  const WorkshopWebProjectTypeStatusFrame({
    super.key,
    required this.readiness,
    required this.child,
  });

  final WorkshopWebProjectTypeReadiness readiness;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final message = WorkshopWebLanguageScope.tr(context, readiness.label);
    return Tooltip(
      message: message,
      excludeFromSemantics: true,
      child: Semantics(
        hint: message,
        child: CustomPaint(
          foregroundPainter: WorkshopWebProjectTypeStatusPainter(readiness),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Explicit legend means status does not rely on color recognition.
final class WorkshopWebProjectTypeStatusLegend extends StatelessWidget {
  const WorkshopWebProjectTypeStatusLegend({super.key});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 16,
      runSpacing: 4,
      children: [
        for (final readiness in WorkshopWebProjectTypeReadiness.values)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CustomPaint(
                size: const Size(20, 14),
                painter: WorkshopWebProjectTypeStatusPainter(readiness),
              ),
              const SizedBox(width: 6),
              Text(
                WorkshopWebLanguageScope.tr(context, readiness.label),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
      ],
    );
  }
}

/// Paint diagonal black/color stripes in a rounded frame, not over the chip.
final class WorkshopWebProjectTypeStatusPainter extends CustomPainter {
  const WorkshopWebProjectTypeStatusPainter(this.readiness);

  final WorkshopWebProjectTypeReadiness readiness;

  @override
  void paint(Canvas canvas, Size size) {
    const thickness = 3.5;
    if (size.width <= thickness * 2 || size.height <= thickness * 2) {
      return;
    }
    final outer = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(9),
    );
    final ring = Path()
      ..fillType = PathFillType.evenOdd
      ..addRRect(outer)
      ..addRRect(outer.deflate(thickness));
    canvas.save();
    canvas.clipPath(ring);
    canvas.drawRect(Offset.zero & size, Paint()..color = readiness.accent);

    final stripe = Paint()
      ..color = Colors.black
      ..strokeWidth = 4;
    for (double x = -size.height; x < size.width; x += 11) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), stripe);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(WorkshopWebProjectTypeStatusPainter oldDelegate) =>
      oldDelegate.readiness != readiness;
}
