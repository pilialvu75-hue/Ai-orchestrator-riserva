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

  double get _selectorHeight => math.max(56, textScaler.scale(11) + 32);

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
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: selector,
                ),
              ),
            )
          : null,
    );
  }
}
