import 'workshop_craft_comparison.dart';

bool get craftComparisonAvailable => false;

Future<WorkshopCraftComparison> runCraftComparison({
  required String executable,
  required String olderPath,
  required String newerPath,
}) async {
  throw UnsupportedError('Craft CLI requires a desktop host.');
}
