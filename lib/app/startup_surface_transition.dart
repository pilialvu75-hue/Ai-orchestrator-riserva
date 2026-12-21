import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Hands the startup surface over to the first ready app frame.
class StartupSurfaceTransition extends StatelessWidget {
  const StartupSurfaceTransition({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Android already has a native-to-Flutter splash handoff. Do not retain
    // and composite both full-screen surfaces after the app becomes ready.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return child;
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 420),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) =>
          FadeTransition(opacity: animation, child: child),
      child: child,
    );
  }
}
