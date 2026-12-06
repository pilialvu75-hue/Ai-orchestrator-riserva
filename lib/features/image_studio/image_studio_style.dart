/// Optional creative profiles. User text remains the source of the request.
enum ImageStudioStyle {
  photographic, free, photoToCartoon, illustrationToPhoto,
  gameCharacter, spriteSheet, conceptArt, icon;

  bool get photographicQuality =>
      this == photographic || this == illustrationToPhoto;

  double get editStrength => switch (this) {
    photographic => 0.30,
    photoToCartoon || illustrationToPhoto => 0.75,
    _ => 0.55,
  };

  String get guidance => switch (this) {
    photographic || free => '',
    photoToCartoon => 'cartoon illustration, coherent character design, preserve recognizable features and requested composition',
    illustrationToPhoto => 'reinterpret the illustrated character as a fictional realistic human or creature, natural photographic materials and proportions, retain the character design',
    gameCharacter => 'game character concept, readable silhouette, consistent clothing and palette, full body, neutral background',
    spriteSheet => '2D game sprite sheet, consistent character scale, evenly spaced poses, uniform grid, no overlapping frames, plain background',
    conceptArt => 'game concept art, clear composition, coherent lighting and design',
    icon => 'clean game or application icon, centered composition, readable at small sizes, plain background',
  };

  String apply(String prompt) => guidance.isEmpty ? prompt : '$prompt, $guidance';
}
