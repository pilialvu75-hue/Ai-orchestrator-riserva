import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_runtime_app_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const runtimeKey = Key('runtime-pill');
const selectorKey = Key('model-or-provider');
const monitorKey = Key('runtime-monitor');
const debugKey = Key('debug-lab');
const drawerKey = Key('open-chat-menu');
const inlineKey = Key('chat-runtime-compact-inline-row');
const longModel = 'qwen3_vl_4b_instruct_abliterated_with_a_very_long_name';
const backend = 'LOCAL · $longModel';

Widget app(
  double width,
  double scale, {
  bool hasSelector = true,
  bool localModel = false,
}) {
  final scaler = TextScaler.linear(scale);
  final compact = ChatRuntimeAppBar.useCompactLayout(width, scaler);
  final selection = localModel ? longModel : 'COPILOT';
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(size: Size(width, 780), textScaler: scaler),
      child: Scaffold(
        drawer: const Drawer(child: Text('Menu')),
        appBar: ChatRuntimeAppBar(
          backgroundColor: Colors.black,
          compact: compact,
          textScaler: scaler,
          leading: Builder(
            builder: (context) => IconButton(
              key: drawerKey,
              onPressed: () => Scaffold.of(context).openDrawer(),
              icon: const Icon(Icons.menu),
            ),
          ),
          runtimeSelector: PopupMenuButton<String>(
            key: runtimeKey,
            tooltip: compact ? 'Mode: CLOUD\n$backend' : 'Mode: CLOUD',
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'local', child: Text('LOCAL mode')),
              if (compact)
                const PopupMenuItem<String>(
                  enabled: false,
                  child: Text(backend),
                ),
            ],
            child: compact
                ? const ChatCompactRuntimeSelectorLabel(
                    label: 'CLOUD',
                    color: Colors.white,
                  )
                : Container(
                    constraints: const BoxConstraints(maxWidth: 204),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    child: const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('CLOUD', style: TextStyle(fontSize: 12)),
                        Text(
                          backend,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10),
                        ),
                      ],
                    ),
                  ),
          ),
          modelOrProviderSelector: !hasSelector
              ? null
              : PopupMenuButton<String>(
                  key: selectorKey,
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'manual', child: Text(selection)),
                  ],
                  tooltip:
                      localModel ? 'Local model: $longModel' : 'Cloud provider',
                  child: compact
                      ? ChatCompactRuntimeSelectorLabel(
                          label: selection,
                          leadingIcon: localModel
                              ? Icons.memory_outlined
                              : Icons.cloud_outlined,
                          color: Colors.green,
                        )
                      : Text(
                          selection,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                ),
          actions: [
            IconButton(key: debugKey, onPressed: () {}, icon: const Icon(Icons.bug_report)),
            IconButton(key: monitorKey, onPressed: () {}, icon: const Icon(Icons.analytics)),
          ],
        ),
        body: const SizedBox.expand(),
      ),
    ),
  );
}

Future<void> useSurface(WidgetTester tester, double width) async {
  await tester.binding.setSurfaceSize(Size(width, 780));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

void expectInlineTargets(WidgetTester tester, double width) {
  final runtime = tester.getRect(find.byKey(runtimeKey));
  final selector = tester.getRect(find.byKey(selectorKey));
  final debug = tester.getRect(find.byKey(debugKey));
  final drawer = tester.getRect(find.byKey(drawerKey));
  final bar = tester.widget<ChatRuntimeAppBar>(find.byType(ChatRuntimeAppBar));
  expect(bar.preferredSize.height, kToolbarHeight);
  expect(find.byKey(inlineKey), findsOneWidget);
  expect(runtime.center.dy, selector.center.dy);
  expect(runtime.left, greaterThanOrEqualTo(drawer.right));
  expect(runtime.right, lessThan(selector.left));
  expect(selector.right, lessThanOrEqualTo(debug.left));
  expect(selector.right, lessThanOrEqualTo(width));
  for (final rect in [runtime, selector]) {
    expect(rect.width, greaterThanOrEqualTo(kMinInteractiveDimension));
    expect(rect.height, greaterThanOrEqualTo(kMinInteractiveDimension));
  }
  for (final key in [drawerKey, runtimeKey, selectorKey, debugKey, monitorKey]) {
    expect(find.byKey(key).hitTestable(), findsOneWidget);
  }
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('Galaxy width at 2x: one row and both cloud controls remain usable',
      (tester) async {
    await useSurface(tester, 360);
    await tester.pumpWidget(app(360, 2));
    expectInlineTargets(tester, 360);
    expect(find.text('CLOUD'), findsOneWidget);
    expect(find.text('COPILOT'), findsOneWidget);
    expect(find.text(backend), findsNothing);
    expect(find.byTooltip('Mode: CLOUD\n$backend'), findsOneWidget);
    await tester.tap(find.byKey(runtimeKey));
    await tester.pumpAndSettle();
    expect(find.text(backend).hitTestable(), findsOneWidget);
    expect(find.text('LOCAL mode').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(selectorKey));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(PopupMenuItem<String>, 'COPILOT').hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp at 2x: longer local label stays focused and keyboard opens menu',
      (tester) async {
    await useSurface(tester, 320);
    await tester.pumpWidget(app(320, 2, localModel: true));
    expectInlineTargets(tester, 320);
    expect(find.byTooltip('Local model: $longModel'), findsOneWidget);
    // Navigate via the keyboard, rather than tapping to transfer focus.
    Key? focused;
    for (var i = 0; i < 10 && focused != selectorKey; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      focused = FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<PopupMenuButton<String>>()
          ?.key;
    }
    expect(focused, selectorKey);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(PopupMenuItem<String>, longModel).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop preserves the centered row and visible last backend',
      (tester) async {
    await useSurface(tester, 1000);
    await tester.pumpWidget(app(1000, 1));
    expect(find.byKey(inlineKey), findsNothing);
    expect(tester.getCenter(find.byKey(runtimeKey)).dy,
        tester.getCenter(find.byKey(selectorKey)).dy);
    expect(find.text(backend), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one toolbar row when the current mode has no model chooser',
      (tester) async {
    await useSurface(tester, 360);
    await tester.pumpWidget(app(360, 1, hasSelector: false));
    final bar = tester.widget<ChatRuntimeAppBar>(find.byType(ChatRuntimeAppBar));
    expect(bar.preferredSize.height, kToolbarHeight);
    expect(find.byKey(selectorKey), findsNothing);
    expect(find.byKey(runtimeKey).hitTestable(), findsOneWidget);
    expect(find.byKey(monitorKey).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
