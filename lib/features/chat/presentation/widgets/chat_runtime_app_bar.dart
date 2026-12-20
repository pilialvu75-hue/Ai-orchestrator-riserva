import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Keeps the runtime and model/provider controls on one toolbar row on
/// compact screens; the existing desktop row keeps its original spacing.
class ChatRuntimeAppBar extends StatelessWidget implements PreferredSizeWidget {
  const ChatRuntimeAppBar({
    super.key,
    required this.backgroundColor,
    required this.compact,
    required this.textScaler,
    this.leading,
    required this.runtimeSelector,
    this.modelOrProviderSelector,
    required this.actions,
  });

  final Color backgroundColor;
  final bool compact;
  final TextScaler textScaler;
  final Widget? leading;
  final Widget runtimeSelector;
  final Widget? modelOrProviderSelector;
  final List<Widget> actions;

  static bool useCompactLayout(double width, TextScaler scaler) =>
      width < 520 || (width < 720 && scaler.scale(14) > 20);

  double get _toolbarHeight => compact
      ? math.max(kToolbarHeight, textScaler.scale(12) * 1.25 + 12)
      : kToolbarHeight;

  @override
  Size get preferredSize => Size.fromHeight(_toolbarHeight);

  @override
  Widget build(BuildContext context) {
    final selector = modelOrProviderSelector;
    return AppBar(
      backgroundColor: backgroundColor,
      elevation: 0,
      leading: leading,
      centerTitle: !compact,
      titleSpacing: compact ? 4 : NavigationToolbar.kMiddleSpacing,
      toolbarHeight: _toolbarHeight,
      title: compact
          ? Row(
              key: const Key('chat-runtime-compact-inline-row'),
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  flex: textScaler.scale(12) > 20 ? 6 : 5,
                  child: runtimeSelector,
                ),
                if (selector != null) ...[
                  const SizedBox(width: 4),
                  Flexible(flex: 6, child: selector),
                ],
              ],
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(flex: 2, child: runtimeSelector),
                if (selector != null) ...[
                  const SizedBox(width: 6),
                  Flexible(child: selector),
                ],
              ],
            ),
      actions: actions,
    );
  }
}

/// Text-style label for the compact popup; the popup owns the tap and tooltip.
class ChatCompactRuntimeSelectorLabel extends StatelessWidget {
  const ChatCompactRuntimeSelectorLabel({
    super.key,
    required this.label,
    this.leadingIcon,
    required this.color,
  });

  final String label;
  final IconData? leadingIcon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Prefer the model/provider label over its decorative icon on a
          // small or scaled display. The chooser and the full tooltip remain.
          final showLeading = leadingIcon != null &&
              constraints.maxWidth >=
                  math.max(104, MediaQuery.textScalerOf(context).scale(52) + 44);
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showLeading) ...[
                  Icon(leadingIcon, size: 16, color: color),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: TextStyle(
                      color: color,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(Icons.arrow_drop_down, size: 14, color: color),
              ],
            ),
          );
        },
      ),
    );
  }
}
