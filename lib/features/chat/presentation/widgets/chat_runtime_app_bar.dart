import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Places the existing runtime and provider/model menus on separate rows
/// when the toolbar cannot comfortably show both beside its other actions.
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
      ? math.max(kToolbarHeight, textScaler.scale(12) + textScaler.scale(10) + 24)
      : kToolbarHeight;

  double get _selectorHeight => math.max(48, textScaler.scale(12) * 1.4 + 8);

  @override
  Size get preferredSize => Size.fromHeight(
        _toolbarHeight +
            (compact && modelOrProviderSelector != null ? _selectorHeight : 0),
      );

  @override
  Widget build(BuildContext context) {
    final selector = modelOrProviderSelector;
    return AppBar(
      backgroundColor: backgroundColor,
      elevation: 0,
      leading: leading,
      centerTitle: true,
      toolbarHeight: _toolbarHeight,
      title: compact
          ? runtimeSelector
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
      bottom: compact && selector != null
          ? PreferredSize(
              preferredSize: Size.fromHeight(_selectorHeight),
              child: SizedBox(
                key: const Key('chat-runtime-compact-selector-row'),
                width: double.infinity,
                height: _selectorHeight,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: selector,
                  ),
                ),
              ),
            )
          : null,
    );
  }
}

/// Text-style label for the compact popup; the popup owns the tap and tooltip.
class ChatCompactRuntimeSelectorLabel extends StatelessWidget {
  const ChatCompactRuntimeSelectorLabel({
    super.key,
    required this.label,
    required this.leadingIcon,
    required this.color,
  });

  final String label;
  final IconData leadingIcon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(leadingIcon, size: 16, color: color),
            const SizedBox(width: 6),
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
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down, size: 18, color: color),
          ],
        ),
      ),
    );
  }
}
