import 'dart:convert';
import 'dart:typed_data';

/// A descriptor is defined once, not repeated or overwritten by individual panels.
class ComicStateDescriptor {
  const ComicStateDescriptor(this.id, this.description, {this.castIndex});
  final String id, description;
  final int? castIndex;
}

class ComicPanelState {
  const ComicPanelState({required this.locationId, required this.propIds,
    required this.wardrobeIds, required this.transition});
  final String locationId, transition;
  final List<String> propIds, wardrobeIds;
}

class ComicContinuityPlan {
  const ComicContinuityPlan({required this.locations, required this.props,
    required this.wardrobe, required this.panels});
  final List<ComicStateDescriptor> locations, props, wardrobe;
  final List<ComicPanelState> panels;
}

bool _description(String value, int max) => value.isNotEmpty &&
    value == value.trim() && value.length <= max &&
    !RegExp(r'\bC[0-9]+\b', caseSensitive: false).hasMatch(value);

/// Validates the exact same state contract as the story broker. A changed
/// visible set can be a framing change, but must be explicit and owner-reviewed.
void validateComicContinuity(ComicContinuityPlan plan,
    List<List<int>> casts, int castSize) {
  Never invalid() => throw StateError('Stato del fumetto non valido. Verifica luoghi, oggetti e transizioni.');
  void descriptors(List<ComicStateDescriptor> values, String prefix,
      int max, int length, {bool wardrobe = false}) {
    if (values.length > max) invalid();
    for (var i = 0; i < values.length; i++) {
      final item = values[i], actor = values[i].castIndex;
      if (item.id != '$prefix${i + 1}' || !_description(item.description, length) ||
          (wardrobe ? actor == null || actor < 0 || actor >= castSize : actor != null)) invalid();
    }
  }
  descriptors(plan.locations, 'L', 4, 80);
  descriptors(plan.props, 'P', 6, 50);
  descriptors(plan.wardrobe, 'W', 8, 50, wardrobe: true);
  if (plan.locations.isEmpty || plan.panels.length != casts.length ||
      casts.length < 3 || casts.length > 8 || castSize < 1 || castSize > 4) invalid();
  bool includes(List<ComicStateDescriptor> rows, List<String> ids) =>
      ids.length <= rows.length && ids.toSet().length == ids.length &&
      ids.every((id) => rows.any((row) => row.id == id));
  ComicPanelState? prior;
  final lastClothes = <int, String?>{};
  for (var i = 0; i < plan.panels.length; i++) {
    final state = plan.panels[i], cast = casts[i];
    if (cast.isEmpty || cast.toSet().length != cast.length ||
        cast.any((index) => index < 0 || index >= castSize) ||
        !plan.locations.any((row) => row.id == state.locationId) ||
        !includes(plan.props, state.propIds) ||
        !includes(plan.wardrobe, state.wardrobeIds) ||
        (state.transition.isNotEmpty && !_description(state.transition, 100))) invalid();
    final outfits = <int,String>{};
    for (final id in state.wardrobeIds) {
      final row = plan.wardrobe.firstWhere((row) => row.id == id);
      final actor = row.castIndex!;
      if (!cast.contains(actor) || outfits.containsKey(actor)) invalid();
      outfits[actor] = id;
    }
    var changed = prior != null && (prior.locationId != state.locationId ||
      prior.propIds.length != state.propIds.length ||
      prior.propIds.any((id) => !state.propIds.contains(id)));
    for (final actor in cast) {
      final outfit = outfits[actor];
      if (lastClothes.containsKey(actor) && lastClothes[actor] != outfit) changed = true;
      lastClothes[actor] = outfit;
    }
    if ((prior == null && state.transition.isNotEmpty) ||
        (changed && state.transition.isEmpty)) invalid();
    prior = state;
  }
}

/// Parse the optional v2 extension. Old raw storyboards remain readable.
ComicContinuityPlan? comicContinuityFromJson(Object? raw, List<Object?> states,
    List<List<int>> casts, int castSize) {
  Never invalid() => throw StateError('Stato del fumetto non valido. Verifica luoghi, oggetti e transizioni.');
  if (raw == null) {
    if (states.any((state) => state != null)) invalid();
    return null;
  }
  if (raw is! Map) invalid();
  List<ComicStateDescriptor> descriptors(Object? rows, {bool wardrobe = false}) {
    if (rows is! List) invalid();
    final values = <ComicStateDescriptor>[];
    for (final row in rows) {
      if (row is! Map || row['id'] is! String || row['description'] is! String ||
          (wardrobe && row['castIndex'] is! int)) invalid();
      values.add(ComicStateDescriptor(row['id'] as String, row['description'] as String,
        castIndex: wardrobe ? row['castIndex'] as int : null));
    }
    return List<ComicStateDescriptor>.unmodifiable(values);
  }
  List<String> ids(Object? values) {
    if (values is! List || values.any((value) => value is! String)) invalid();
    return List<String>.unmodifiable(values.cast<String>());
  }
  final panels = <ComicPanelState>[];
  for (final state in states) {
    if (state is! Map || state['locationId'] is! String ||
        state['transition'] is! String) invalid();
    panels.add(ComicPanelState(locationId:state['locationId'] as String,
      propIds:ids(state['propIds']),wardrobeIds:ids(state['wardrobeIds']),
      transition:state['transition'] as String));
  }
  final result = ComicContinuityPlan(locations:descriptors(raw['locations']),
    props:descriptors(raw['props']),wardrobe:descriptors(raw['wardrobe'],wardrobe:true),
    panels:List<ComicPanelState>.unmodifiable(panels));
  validateComicContinuity(result, casts, castSize);
  return result;
}

/// Exact stable descriptors are inserted by ID into the visual prompt; no clipping.
String comicContinuityPrompt(ComicContinuityPlan plan, int index) {
  final panel = plan.panels[index];
  final location = plan.locations.firstWhere((row) => row.id == panel.locationId);
  String description(ComicStateDescriptor row) => '${row.id}=${jsonEncode(row.description)}';
  return [
    'Location ${description(location)}',
    if (panel.propIds.isNotEmpty)
      'Props ${panel.propIds.map((id) => description(plan.props.firstWhere((row) => row.id == id))).join(', ')}',
    if (panel.wardrobeIds.isNotEmpty)
      'Outfits ${panel.wardrobeIds.map((id) {
        final row = plan.wardrobe.firstWhere((item) => item.id == id);
        return 'C${row.castIndex! + 1}:${description(row)}';
      }).join(', ')}',
    if (panel.transition.isNotEmpty) 'Change ${jsonEncode(panel.transition)}',
  ].join('; ');
}

class ComicContinuityReview {
  const ComicContinuityReview({required this.plan, required this.actions,
    required this.locationPhotos, required this.angles,
    this.locationThumbnails = const <String,List<Uint8List>>{}});
  final ComicContinuityPlan? plan; // null only on explicitly accepted raw fallback.
  final List<String> actions;
  /// Original owner-added bytes, local-session only. Never sent to story AI.
  final Map<String,List<Uint8List>> locationPhotos;
  // Derived bounded previews, retained only for an explicitly reviewed draft.
  final Map<String,List<Uint8List>> locationThumbnails;
  final List<List<int>> angles; // explicit local indices per panel, zero-based.
}

/// Validate location photos and preserve all selected cast slots. No implicit
/// substitution or additional request when the provider's 4-image cap is full.
({List<Uint8List> references, List<String> labels}) comicLocationReferences(
    ComicContinuityReview review, int index, int castCount) {
  Never invalid() => throw StateError('Massimo quattro immagini per vignetta, inclusi tutti i personaggi.');
  if (index < 0 || index >= review.angles.length ||
      castCount < 1 || castCount > 4) invalid();
  final selected = review.angles[index];
  if (review.plan == null) {
    if (selected.isNotEmpty || review.locationPhotos.isNotEmpty) invalid();
    return (references: const <Uint8List>[], labels: const <String>[]);
  }
  final plan = review.plan!;
  if (index >= plan.panels.length ||
      review.locationPhotos.keys.any((id) => !plan.locations.any((row) => row.id == id))) invalid();
  var count = 0, bytes = 0;
  for (final rows in review.locationPhotos.values) {
    if (rows.length > 3 || rows.any((photo) => photo.isEmpty)) invalid();
    count += rows.length;
    for (final photo in rows) { bytes += photo.length; }
  }
  if (count > 6 || bytes > 20 * 1024 * 1024) invalid();
  final location = plan.panels[index].locationId;
  final photos = review.locationPhotos[location] ?? const <Uint8List>[];
  if (photos.length > 3 || selected.toSet().length != selected.length ||
      selected.any((angle) => angle < 0 || angle >= photos.length ||
        photos[angle].isEmpty) || castCount + selected.length > 4) invalid();
  return (references: [for (final angle in selected) photos[angle]],
    labels: [for (var position = 0; position < selected.length; position++)
      'image ${castCount + position} = location $location view ${selected[position] + 1}']);
}
