import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Executable negative fixtures derived from the +3184 emitted black-star app.
/// They are deliberately invalid: the real SDK tools must reject them.
/// Never use an LLM verdict or prompt wording as proof of compilation.
void main() {
  test('Dart analyzer rejects unresolved star widget, Random and int Color',
      () async {
    final scratch = await Directory('test/app_factory/workshop')
        .createTemp('cantiere_star_bad_dart_');
    try {
      final source = File('${scratch.path}/broken_star.dart');
      await source.writeAsString(r'''
import 'package:flutter/material.dart';

void main() {
  runApp(MaterialApp(
    home: Container(color: 0xFF000000, child: StarWidget()),
  ));
}

final randomColor = Random().nextInt(16777216);
''');
      // Uses the installed SDK analyzer, the same static checker invoked by
      // the generated application's local toolchain / Build Lab.
      final result = await Process.run(
        'dart',
        <String>['analyze', source.path],
        workingDirectory: Directory.current.path,
        runInShell: false,
      );
      final output = '${result.stdout}\n${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(output, contains('broken_star.dart'));
      expect(output, contains('StarWidget'));
      expect(output, contains('Random'));
      expect(output, contains('argument_type_not_assignable'));
    } finally {
      await scratch.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('Dart analyzer rejects a missing cross-file widget import', () async {
    // Minimal independent reproduction of the rejected three-file proposal:
    // the defining file exists, but the entry point never imports it.
    final scratch = await Directory('test/app_factory/workshop')
        .createTemp('cantiere_missing_import_');
    try {
      final mainFile = File('${scratch.path}/main.dart');
      await mainFile.writeAsString("""
import 'package:flutter/material.dart';
void main() => runApp(MaterialApp(home: HomeScreen()));
""");
      await File('${scratch.path}/home_screen.dart').writeAsString("""
import 'package:flutter/material.dart';
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});
  @override Widget build(BuildContext context) => const SizedBox();
}
""");
      final result = await Process.run(
        'dart',
        <String>['analyze', scratch.path],
        workingDirectory: Directory.current.path,
        runInShell: false,
      );
      final output = '${result.stdout}\n${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(output, contains('main.dart'));
      expect(output, contains('HomeScreen'));
      expect(output, contains('undefined_function'));
    } finally {
      await scratch.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('independent visual acceptance rejects a circle and wrong colors',
      (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const expected = <Color>[
      Colors.red, Colors.green, Colors.blue, Colors.yellow, Colors.red,
    ];
    // Both are QA-only controls, not Cantiere outputs. The positive control
    // demonstrates that the acceptance can pass; the negative reproduces
    // the physical rejected pattern without relying on class names.
    for (final broken in <bool>[false, true]) {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(broken),
        home: RepaintBoundary(
          key: boundaryKey,
          child: _VisualAcceptanceControl(broken: broken),
        ),
      ));
      await tester.pumpAndSettle();
      final first = await _captureVisual(tester, boundaryKey);
      final colors = <Color>[first.centerColor];
      for (var tap = 0; tap < 4; tap++) {
        await tester.tapAt(const Offset(160, 240));
        await tester.pumpAndSettle();
        colors.add((await _captureVisual(tester, boundaryKey)).centerColor);
      }
      final matchesSequence = colors.asMap().entries.every(
        (entry) => entry.value.toARGB32() == expected[entry.key].toARGB32(),
      );
      expect(first.fivePointSilhouette, !broken);
      expect(first.approximateWidthRatio, broken ? closeTo(0.3125, 0.02)
          : closeTo(0.6, 0.045));
      expect(matchesSequence, !broken);
    }
  });

  test('Android AAPT2 rejects malformed generated drawable XML', () async {
    // Mandatory in the existing Android First App GitHub Actions workflow.
    // Other non-Android environments may lack the SDK and skip this fixture.
    // GITHUB_WORKFLOW is GitHub's runner-owned workflow identity, not input
    // provided by the generated app or the Reviewer.
    final androidFirstAppCi =
        Platform.environment['GITHUB_ACTIONS'] == 'true' &&
        Platform.environment['GITHUB_WORKFLOW'] == 'Cantiere First App APK';
    final sdk = Platform.environment['ANDROID_HOME'] ??
        Platform.environment['ANDROID_SDK_ROOT'];
    if (sdk == null || sdk.trim().isEmpty) {
      if (androidFirstAppCi) {
        fail('CANTIERE_AAPT2_REQUIRED: Android First App CI must provide '
            'ANDROID_HOME or ANDROID_SDK_ROOT; skipping is forbidden.');
      }
      return;
    }
    final buildTools = Directory('$sdk/build-tools');
    expect(await buildTools.exists(), isTrue);
    final binaries = await buildTools.list().where((item) =>
        item is Directory).cast<Directory>().toList();
    binaries.sort((a, b) => b.path.compareTo(a.path));
    final executable = Platform.isWindows ? 'aapt2.exe' : 'aapt2';
    final tools = binaries
        .map((dir) => File('${dir.path}/$executable'))
        .where((f) => f.existsSync())
        .toList();
    expect(tools, isNotEmpty, reason: 'Installed Android SDK lacks AAPT2.');
    final scratch = await Directory('test/app_factory/workshop')
        .createTemp('cantiere_star_bad_xml_');
    try {
      final drawable = await Directory('${scratch.path}/res/drawable')
          .create(recursive: true);
      final xml = File('${drawable.path}/star.xml');
      // Exact malformed prefix of the +3184 generated star.xml source.
      await xml.writeAsString('color="0xFF000000"/>\n'
          '<shape xmlns:android="http://schemas.android.com/apk/res/android" '
          'android:shape="rectangle"/>');
      final outDir = await Directory('${scratch.path}/compiled').create();
      final result = await Process.run(
        tools.first.path,
        <String>['compile', '-o', outDir.path, xml.path],
        workingDirectory: Directory.current.path,
        runInShell: false,
      );
      expect(result.exitCode, isNot(0),
          reason: '${result.stdout}\n${result.stderr}');
      // Print only after the real compiler process returns a nonzero code.
      // The exact marker in the expanded Android CI log proves invocation
      // rather than a silent SDK-missing early-return.
      print('[CANTIERE_AAPT2_NEGATIVE] executable=$executable '
          'command=compile exit_code=${result.exitCode} rejection=PASS');
    } finally {
      await scratch.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

/// Test-only controls used to qualify the visual acceptance independently of
/// generated widget class names. The detector observes rendered pixels.
class _VisualAcceptanceControl extends StatefulWidget {
  const _VisualAcceptanceControl({required this.broken});
  final bool broken;
  @override
  State<_VisualAcceptanceControl> createState() =>
      _VisualAcceptanceControlState();
}

class _VisualAcceptanceControlState extends State<_VisualAcceptanceControl> {
  static const _colors = <Color>[
    Colors.red, Colors.green, Colors.blue, Colors.yellow,
  ];
  final _random = math.Random(7);
  var _index = 0;
  Color _wrongColor = Colors.yellow;

  @override
  Widget build(BuildContext context) {
    final side = widget.broken ? 100.0 : MediaQuery.sizeOf(context).width * 0.6;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: GestureDetector(
          onTap: () => setState(() {
            if (widget.broken) {
              _wrongColor = Color.fromARGB(255, _random.nextInt(256),
                  _random.nextInt(256), _random.nextInt(256));
            } else {
              _index = (_index + 1) % _colors.length;
            }
          }),
          child: widget.broken
              ? Container(
                  width: side,
                  height: side,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _wrongColor,
                  ),
                )
              : CustomPaint(
                  size: Size.square(side),
                  painter: _FivePointControlPainter(_colors[_index]),
                ),
        ),
      ),
    );
  }
}

class _FivePointControlPainter extends CustomPainter {
  const _FivePointControlPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.shortestSide / 2;
    final center = Offset(size.width / 2, size.height / 2);
    final path = Path();
    for (var index = 0; index < 10; index++) {
      final theta = -math.pi / 2 + index * math.pi / 5;
      final r = index.isEven ? radius : radius * 0.45;
      final point = center + Offset(r * math.cos(theta), r * math.sin(theta));
      if (index == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    canvas.drawPath(path..close(), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_FivePointControlPainter oldDelegate) =>
      oldDelegate.color != color;
}

Future<_RenderedVisual> _captureVisual(
    WidgetTester tester, GlobalKey boundaryKey) async {
  final visual = await tester.runAsync(() async {
    final boundary = boundaryKey.currentContext!.findRenderObject()!
        as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.0);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return _RenderedVisual(image.width, image.height, bytes!);
    } finally {
      image.dispose();
    }
  });
  return visual!;
}

class _RenderedVisual {
  const _RenderedVisual(this.width, this.height, this.bytes);
  final int width;
  final int height;
  final ByteData bytes;

  Color get centerColor => _colorAt(width ~/ 2, height ~/ 2);

  Color _colorAt(int x, int y) {
    if (x < 0 || y < 0 || x >= width || y >= height) return Colors.black;
    final offset = (y * width + x) * 4;
    return Color.fromARGB(bytes.getUint8(offset + 3), bytes.getUint8(offset),
        bytes.getUint8(offset + 1), bytes.getUint8(offset + 2));
  }

  bool _foreground(int x, int y) =>
      (_colorAt(x, y).toARGB32() & 0x00ffffff) != 0;

  double get approximateWidthRatio {
    var minX = width;
    var maxX = -1;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (_foreground(x, y)) {
          minX = math.min(minX, x);
          maxX = math.max(maxX, x);
        }
      }
    }
    return maxX < minX ? 0 : (maxX - minX + 1) / width;
  }

  bool get fivePointSilhouette {
    // Observe five separated peaks and five valleys at one radial sample.
    // Rotation is not fixed, but a filled circle cannot pass this pattern.
    final r = approximateWidthRatio * width * 0.4;
    if (r <= 0) return false;
    bool inside(double angle) => _foreground(
        (width / 2 + r * math.cos(angle)).round(),
        (height / 2 + r * math.sin(angle)).round());
    for (var rotation = 0; rotation < 72; rotation++) {
      final start = rotation * math.pi / 180;
      var matches = true;
      for (var index = 0; index < 5; index++) {
        final peak = start + index * 2 * math.pi / 5;
        if (!inside(peak) || inside(peak + math.pi / 5)) {
          matches = false;
          break;
        }
      }
      if (matches) return true;
    }
    return false;
  }
}
