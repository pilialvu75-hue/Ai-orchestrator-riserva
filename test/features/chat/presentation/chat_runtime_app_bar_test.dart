import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_runtime_app_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const runtimeKey = Key('runtime-pill');
const selectorKey = Key('model-or-provider');
const monitorKey = Key('runtime-monitor');
const debugKey = Key('debug-lab');
const drawerKey = Key('open-chat-menu');
const lowerRowKey = Key('chat-runtime-compact-selector-row');
const longModel = 'qwen3_vl_4b_instruct_abliterated_with_a_very_long_name';

Widget app(
  double width,
  double scale, {
  bool hasSelector = true,
  bool localModel = false,
  String? selectedLabel,
}) {
  final scaler = TextScaler.linear(scale);
  final compact = ChatRuntimeAppBar.useCompactLayout(width, scaler);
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
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'local', child: Text('LOCAL mode')),
            ],
            child: Container(
              constraints: const BoxConstraints(maxWidth: 204),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('CLOUD', style: TextStyle(fontSize: 12)),
                  Text('LOCAL · $longModel',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10)),
                ],
              ),
            ),
          ),
          modelOrProviderSelector: !hasSelector ? null : PopupMenuButton<String>(
            key: selectorKey,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'manual', child: Text('Manual selection')),
            ],
            tooltip: localModel ? 'Local model' : 'Cloud provider',
            child: compact
                ? ChatCompactRuntimeSelectorLabel(
                    label: selectedLabel ?? 'AUTO · $longModel',
                    leadingIcon:
                        localModel ? Icons.memory_outlined : Icons.cloud_outlined,
                    color: Colors.green,
                  )
                : Text(
                    selectedLabel ?? 'AUTO · $longModel',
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

void main() {
  testWidgets('phone: model/provider menu remains fully tappable at large text',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app(360, 2));
    final runtime = tester.getRect(find.byKey(runtimeKey));
    final selector = tester.getRect(find.byKey(selectorKey));
    expect(selector.top, greaterThanOrEqualTo(runtime.bottom));
    expect(selector.left, greaterThanOrEqualTo(0));
    expect(selector.right, lessThanOrEqualTo(360));
    expect(selector.height, greaterThanOrEqualTo(48));
    expect(find.byKey(drawerKey).hitTestable(), findsOneWidget);
    expect(find.byKey(debugKey).hitTestable(), findsOneWidget);
    expect(find.byKey(monitorKey).hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(selectorKey).hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Manual selection').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });


  testWidgets('short provider label hugs the leading edge without duplication',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app(360, 2, selectedLabel: 'COPILOT'));
    final selector = find.byKey(selectorKey);
    final rect = tester.getRect(selector);
    expect(rect.left, 12);
    expect(rect.height, greaterThanOrEqualTo(48));
    expect(rect.width, lessThan(280));
    expect(find.text('CLOUD'), findsOneWidget);
    expect(find.text('COPILOT'), findsOneWidget);
    expect(find.byTooltip('Cloud provider'), findsOneWidget);
    expect(find.text('LOCAL · $longModel'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('local selector remains tappable with an enlarged long model',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app(360, 2, localModel: true));
    expect(find.byIcon(Icons.memory_outlined), findsOneWidget);
    final rect = tester.getRect(find.byKey(selectorKey));
    expect(rect.right, lessThanOrEqualTo(348));
    expect(rect.height, greaterThanOrEqualTo(48));
    await tester.tap(find.byKey(selectorKey).hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Manual selection').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop preserves the single toolbar row', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app(1000, 1));
    expect(find.byKey(lowerRowKey), findsNothing);
    expect(tester.getCenter(find.byKey(runtimeKey)).dy,
        tester.getCenter(find.byKey(selectorKey)).dy);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no extra compact row when a mode has no selector', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app(360, 1, hasSelector: false));
    expect(find.byKey(lowerRowKey), findsNothing);
    expect(find.byKey(runtimeKey).hitTestable(), findsOneWidget);
  });
}
