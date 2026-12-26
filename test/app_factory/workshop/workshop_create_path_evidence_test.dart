import 'package:ai_orchestrator/app_factory/workshop/workshop_contract.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_create_path_evidence.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const request = WorkshopRequest(
    id: 'named-create',
    title: 'Create app',
    instruction: 'Create the requested app.',
    operation: WorkshopOperation.create,
    targetFiles: <String>[
      'lib/main.dart',
      'lib/screens/home_screen.dart',
      'lib/widgets/star_widget.dart',
    ],
  );

  test('optional allowlist alone is not a multi-file requirement', () {
    expect(WorkshopCreatePathEvidence.hasNamedMultiFileScope(request), isFalse);
    expect(
      WorkshopCreatePathEvidence.hasNamedMultiFileScope(
        request, feedback: 'lib/main.dart is required.',
      ),
      isFalse,
    );
    expect(
      WorkshopCreatePathEvidence.hasNamedMultiFileScope(
        request, feedback: 'Missing lib/screens/home_screen.dart.',
      ),
      isTrue,
    );
  });

  test('retains exact allowed paths, not similar or outside paths', () {
    const feedback = 'Rejected lib/main.dart.bak and other/lib/main.dart; '
        r'other\lib/main.dart and lib/main.dart\suffix; '
        'missing `lib/screens/home_screen.dart` and '
        '`lib/widgets/star_widget.dart`; lib/unauthorized.dart.';
    expect(
      WorkshopCreatePathEvidence.compactGatePaths(request, feedback),
      <String>['lib/screens/home_screen.dart', 'lib/widgets/star_widget.dart'],
    );
  });

  test('does not reinterpret non-CREATE or over-limit evidence', () {
    final modify = request.copyWith(operation: WorkshopOperation.modify);
    expect(
      WorkshopCreatePathEvidence.referencedPaths(
        modify, 'Missing lib/screens/home_screen.dart.',
      ),
      isEmpty,
    );
    final many = request.copyWith(targetFiles: <String>[
      'lib/main.dart', 'lib/a.dart', 'lib/b.dart', 'lib/c.dart',
    ]);
    expect(
      WorkshopCreatePathEvidence.compactGatePaths(
        many, 'lib/main.dart lib/a.dart lib/b.dart lib/c.dart',
      ),
      isEmpty,
    );
  });
}
