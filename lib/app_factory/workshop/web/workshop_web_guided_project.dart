/// Owner-entered project specification and an append-only progress journal.
/// This is not a generated engineering design or independently verified result.
enum GuidedToolCapability { webResearch, cad, imageStudio, appBuilder, diagnostics, external }

/// Planning/evidence hook only: selecting a capability does not invoke it.
typedef GuidedToolIntent = ({GuidedToolCapability capability, int step,
    String brief, String? ownerEvidence});

/// Owner-entered public YouTube locator; not retrieved or verified content.
typedef GuidedTutorialReference = ({int step, String title, String url, int? seconds});

final class WorkshopWebGuidedProject {
  WorkshopWebGuidedProject._({
    required this.id,
    required this.goal,
    required this.constraints,
    required this.materials,
    required this.acceptance,
    required List<String> steps,
    required List<String> evidence,
    required List<({bool passed, String evidence})> trials,
    required List<GuidedToolIntent> tools,
    required List<GuidedTutorialReference> tutorials,
    required this.revision,
  }) : steps = List.unmodifiable(steps),
       evidence = List.unmodifiable(evidence),
       trials = List.unmodifiable(trials),
       tools = List.unmodifiable(tools),
       tutorials = List.unmodifiable(tutorials);

  final String id, goal, constraints, materials, acceptance;
  final List<String> steps, evidence;
  final List<({bool passed, String evidence})> trials;
  final List<GuidedToolIntent> tools;
  final List<GuidedTutorialReference> tutorials;
  final int revision;
  bool get allStepsRecorded => evidence.length == steps.length;
  bool get ownerReportedPass => trials.isNotEmpty && trials.last.passed;
  static const int maxEvidence = 2000;
  static const int maxSteps = 12;
  static const int maxTrials = 20;
  static const int maxTools = 24;
  static const int maxTutorials = 24;

  static String validText(Object? value, int limit) {
    if (value is! String || value.trim().isEmpty || value.length > limit) {
      throw const FormatException('Invalid guided-project text');
    }
    return value;
  }

  static WorkshopWebGuidedProject create({
    required String id,
    required String goal,
    required String constraints,
    required String materials,
    required String acceptance,
    required List<String> steps,
  }) => WorkshopWebGuidedProject.fromJson({
    'schema': 1, 'id': id, 'goal': goal, 'constraints': constraints,
    'materials': materials, 'acceptance': acceptance, 'steps': steps,
    'evidence': <String>[], 'trials': <Object?>[], 'tools': <Object?>[], 'tutorials': <Object?>[], 'revision': 1,
  });

  WorkshopWebGuidedProject recordStep(String note) {
    if (allStepsRecorded || ownerReportedPass) {
      throw StateError('No pending step');
    }
    return WorkshopWebGuidedProject.fromJson({
      ...toJson(), 'evidence': [...evidence, validText(note, maxEvidence)],
      'revision': revision + 1,
    });
  }

  WorkshopWebGuidedProject recordTrial(bool passed, String note) {
    if (!allStepsRecorded || ownerReportedPass || trials.length >= maxTrials) {
      throw StateError('No pending acceptance trial');
    }
    return WorkshopWebGuidedProject.fromJson({
      ...toJson(), 'trials': [
        for (final trial in trials)
          {'passed': trial.passed, 'evidence': trial.evidence},
        {'passed': passed, 'evidence': validText(note, maxEvidence)},
      ], 'revision': revision + 1,
    });
  }

  WorkshopWebGuidedProject requestTool(GuidedToolCapability capability, String brief) {
    if (ownerReportedPass || allStepsRecorded || tools.length >= maxTools) {
      throw StateError('No pending step for tool');
    }
    return WorkshopWebGuidedProject.fromJson({
      ...toJson(), 'tools': [
        for (final tool in tools) _toolJson(tool),
        {'capability': capability.name, 'step': evidence.length,
          'brief': validText(brief, maxEvidence), 'ownerEvidence': null},
      ], 'revision': revision + 1,
    });
  }

  WorkshopWebGuidedProject recordToolEvidence(int index, String note) {
    if (ownerReportedPass || index < 0 || index >= tools.length ||
        tools[index].ownerEvidence != null) {
      throw StateError('No pending tool evidence');
    }
    return WorkshopWebGuidedProject.fromJson({
      ...toJson(), 'tools': [
        for (var i = 0; i < tools.length; i++)
          if (i == index) {..._toolJson(tools[i]), 'ownerEvidence': validText(note, maxEvidence)}
          else _toolJson(tools[i]),
      ], 'revision': revision + 1,
    });
  }

  /// Only a still-pending CAD/App request on the exact current step can
  /// open the ordinary editable draft. This is eligibility to navigate,
  /// not evidence of tool execution or permission to generate anything.
  GuidedToolIntent? editableToolDraftAt(int index) {
    if (ownerReportedPass || allStepsRecorded || index < 0 || index >= tools.length) return null;
    final tool = tools[index];
    if (tool.step != evidence.length || tool.ownerEvidence != null ||
        (tool.capability != GuidedToolCapability.cad &&
         tool.capability != GuidedToolCapability.appBuilder)) return null;
    return tool;
  }

  static String canonicalYouTubeLink(String input) {
    final uri = Uri.tryParse(input.trim());
    if (input.length > 1000 || uri == null || uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty || uri.hasPort || uri.hasFragment) {
      throw const FormatException('Invalid public YouTube link');
    }
    String? id;
    if (uri.host == 'youtu.be' && uri.pathSegments.length == 1) {
      id = uri.pathSegments.single;
    } else if (const {'youtube.com','www.youtube.com','m.youtube.com'}.contains(uri.host)) {
      if (uri.path == '/watch' && uri.queryParametersAll['v']?.length == 1) {
        id = uri.queryParameters['v'];
      } else if (uri.pathSegments.length == 2 && uri.pathSegments.first == 'shorts') {
        id = uri.pathSegments[1];
      }
    }
    if (id == null || !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) {
      throw const FormatException('Invalid public YouTube identifier');
    }
    return 'https://www.youtube.com/watch?v=$id';
  }

  WorkshopWebGuidedProject addTutorial(String title, String url, int? seconds) {
    if (ownerReportedPass || allStepsRecorded || tutorials.length >= maxTutorials ||
        (seconds != null && (seconds < 0 || seconds > 86400))) {
      throw StateError('No pending tutorial reference');
    }
    return WorkshopWebGuidedProject.fromJson({
      ...toJson(), 'tutorials': [
        for (final reference in tutorials) _tutorialJson(reference),
        {'step': evidence.length, 'title': validText(title, 200),
          'url': canonicalYouTubeLink(url), 'seconds': seconds},
      ], 'revision': revision + 1,
    });
  }

  static Map<String,Object?> _tutorialJson(GuidedTutorialReference ref) => {
    'step':ref.step, 'title':ref.title, 'url':ref.url, 'seconds':ref.seconds,
  };

  static Map<String, Object?> _toolJson(GuidedToolIntent tool) => {
    'capability': tool.capability.name, 'step': tool.step,
    'brief': tool.brief, 'ownerEvidence': tool.ownerEvidence,
  };

  Map<String, Object?> toJson() => {
    'schema': 1, 'id': id, 'goal': goal, 'constraints': constraints,
    'materials': materials, 'acceptance': acceptance, 'steps': steps,
    'evidence': evidence, 'trials': [
      for (final trial in trials)
        {'passed': trial.passed, 'evidence': trial.evidence},
    ], 'tools': [for (final tool in tools) _toolJson(tool)],
    'tutorials': [for (final ref in tutorials) _tutorialJson(ref)], 'revision': revision,
  };

  static WorkshopWebGuidedProject fromJson(Object? raw) {
    const keys = <String>{
      'schema','id','goal','constraints','materials','acceptance','steps',
      'evidence','trials','tools','tutorials','revision',
    };
    if (raw is! Map || raw.length != keys.length ||
        !raw.keys.every(keys.contains) || raw['schema'] != 1) {
      throw const FormatException('Unsupported guided project');
    }
    final id = validText(raw['id'], 64);
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      throw const FormatException('Invalid guided project identity');
    }
    final rawSteps = raw['steps'], rawEvidence = raw['evidence'],
        rawTrials = raw['trials'], rawTools = raw['tools'], rawTutorials = raw['tutorials'], revision = raw['revision'];
    if (rawSteps is! List || rawEvidence is! List || rawTrials is! List || rawTools is! List || rawTutorials is! List ||
        rawSteps.isEmpty || rawSteps.length > maxSteps ||
        rawEvidence.length > rawSteps.length || rawTrials.length > maxTrials ||
        (rawTrials.isNotEmpty && rawEvidence.length != rawSteps.length) ||
        rawTools.length > maxTools || rawTutorials.length > maxTutorials || revision is! int) {
      throw const FormatException('Invalid guided project progress');
    }
    final steps = rawSteps.map((value) => validText(value, maxEvidence)).toList();
    final evidence = rawEvidence.map((value) => validText(value, maxEvidence)).toList();
    final trials = <({bool passed, String evidence})>[];
    for (final trial in rawTrials) {
      if (trial is! Map || trial.length != 2 || trial['passed'] is! bool ||
          !trial.containsKey('evidence') || trials.any((item) => item.passed)) {
        throw const FormatException('Invalid acceptance history');
      }
      trials.add((passed: trial['passed'] as bool,
          evidence: validText(trial['evidence'], maxEvidence)));
    }
    final tools = <GuidedToolIntent>[];
    for (final tool in rawTools) {
      if (tool is! Map || tool.length != 4 ||
          !tool.containsKey('ownerEvidence') || tool['step'] is! int ||
          (tool['step'] as int) < 0 || (tool['step'] as int) >= steps.length ||
          (tool['step'] as int) > evidence.length ||
          (tools.isNotEmpty && (tool['step'] as int) < tools.last.step)) {
        throw const FormatException('Invalid tool intent');
      }
      final capability = GuidedToolCapability.values.byName(tool['capability'] as String);
      tools.add((capability: capability, step: tool['step'] as int,
          brief: validText(tool['brief'], maxEvidence),
          ownerEvidence: tool['ownerEvidence'] == null ? null :
              validText(tool['ownerEvidence'], maxEvidence)));
    }
    final tutorials = <GuidedTutorialReference>[];
    for (final ref in rawTutorials) {
      if (ref is! Map || ref.length != 4 || ref['step'] is! int ||
          !ref.containsKey('seconds') || ref['url'] is! String ||
          (ref['step'] as int) < 0 || (ref['step'] as int) >= steps.length ||
          (ref['step'] as int) > evidence.length ||
          (tutorials.isNotEmpty && (ref['step'] as int) < tutorials.last.step) ||
          (ref['seconds'] != null && (ref['seconds'] is! int ||
            (ref['seconds'] as int) < 0 || (ref['seconds'] as int) > 86400)) ||
          canonicalYouTubeLink(ref['url'] as String) != ref['url']) {
        throw const FormatException('Invalid tutorial reference');
      }
      tutorials.add((step:ref['step'] as int, title:validText(ref['title'],200),
          url:ref['url'] as String, seconds:ref['seconds'] as int?));
    }
    if (revision != 1 + evidence.length + trials.length + tools.length + tutorials.length +
        tools.where((tool) => tool.ownerEvidence != null).length) {
      throw const FormatException('Invalid guided project revision');
    }
    return WorkshopWebGuidedProject._(
      id: id, goal: validText(raw['goal'], 8000),
      constraints: validText(raw['constraints'], 4000),
      materials: validText(raw['materials'], 4000),
      acceptance: validText(raw['acceptance'], 4000),
      steps: steps, evidence: evidence, trials: trials, tools: tools, tutorials: tutorials, revision: revision,
    );
  }
}
