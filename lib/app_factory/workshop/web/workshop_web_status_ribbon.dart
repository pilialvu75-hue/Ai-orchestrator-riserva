import 'package:flutter/material.dart';

import 'workshop_web_language.dart';

enum WorkshopWebRibbonStatus { unavailable, inTrial }

/// Visual status only: it neither grants nor prevents opening a feature.
class WorkshopWebStatusRibbon extends StatelessWidget {
  const WorkshopWebStatusRibbon({super.key, required this.status});

  final WorkshopWebRibbonStatus status;

  @override
  Widget build(BuildContext context) {
    final trial = status == WorkshopWebRibbonStatus.inTrial;
    final color = trial ? const Color(0xFFFFD54F) : const Color(0xFFE53935);
    final text = WorkshopWebLanguageScope.tr(
      context, trial ? 'Lavori in corso' : 'Funzione non disponibile',
    );
    return IgnorePointer(
      child: Semantics(
        label: text,
        excludeSemantics: true,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: CustomPaint(
            painter: _HazardStripes(color),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xFF171717),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    child: Text(
                      text,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HazardStripes extends CustomPainter {
  const _HazardStripes(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF171717));
    final paint = Paint()..color = color;
    for (double x = -size.height; x < size.width; x += 16) {
      final stripe = Path()
        ..moveTo(x, size.height)
        ..lineTo(x + 8, size.height)
        ..lineTo(x + size.height + 8, 0)
        ..lineTo(x + size.height, 0)
        ..close();
      canvas.drawPath(stripe, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HazardStripes oldDelegate) =>
      oldDelegate.color != color;
}
