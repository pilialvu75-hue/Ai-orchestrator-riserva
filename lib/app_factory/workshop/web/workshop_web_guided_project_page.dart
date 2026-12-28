import 'package:flutter/material.dart';
import 'package:ai_orchestrator/app_factory/workshop/domains/shared/aivexus_project_extension.dart';
import 'package:uuid/uuid.dart';

import 'workshop_web_guided_project.dart';
import 'workshop_web_guided_planner.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'workshop_web_language.dart';
import 'workshop_web_project_storage.dart';

// Separate Web-only labels so this new capability does not rewrite existing menus.
String guidedLabel(BuildContext context, String key) {
  final language = WorkshopWebLanguageScope.maybeOf(context)?.code ?? 'it';
  final index = const ['it', 'fr', 'en', 'es'].indexOf(language);
  return _labels[key]?[index < 0 ? 0 : index] ?? key;
}

const _labels = <String, List<String>>{
  'title': ['Progetto guidato', 'Projet guidé', 'Guided project', 'Proyecto guiado'],
  'intro': ['Piano e collaudo passo passo. IA solo su richiesta esplicita, strumenti registrati manualmente.', 'Plan et validation étape par étape. IA sur demande explicite, outils enregistrés manuellement.', 'Plan and test step by step. AI only on explicit request; tools recorded manually.', 'Plan y prueba paso a paso. IA solo por solicitud explícita; herramientas registradas manualmente.'],
  'new': ['Nuovo progetto guidato', 'Nouveau projet guidé', 'New guided project', 'Nuevo proyecto guiado'],
  'example': ['Esempio: organizer domestico', 'Exemple : rangement domestique', 'Example: household organizer', 'Ejemplo: organizador doméstico'],
  'goal': ['Cosa vuoi realizzare?', 'Que voulez-vous réaliser ?', 'What do you want to make?', '¿Qué quieres realizar?'],
  'constraints': ['Dove, misure, limiti, sicurezza e budget', 'Lieu, dimensions, limites, sécurité et budget', 'Location, dimensions, limits, safety and budget', 'Lugar, medidas, límites, seguridad y presupuesto'],
  'materials': ['Materiali e strumenti disponibili', 'Matériaux et outils disponibles', 'Available materials and tools', 'Materiales y herramientas disponibles'],
  'acceptance': ['Come verificherai il funzionamento?', 'Comment vérifierez-vous le fonctionnement ?', 'How will you verify it works?', '¿Cómo comprobarás el funcionamiento?'],
  'steps': ['Piano modificabile: un passaggio per riga (max 12)', 'Plan modifiable : une étape par ligne (max. 12)', 'Editable plan: one step per line (max 12)', 'Plan editable: un paso por línea (máx. 12)'],
  'next': ['Continua', 'Continuer', 'Continue', 'Continuar'],
  'back': ['Indietro', 'Retour', 'Back', 'Atrás'],
  'save': ['Salva piano', 'Enregistrer le plan', 'Save plan', 'Guardar plan'],
  'saved': ['Progetti guidati salvati in questo browser', 'Projets guidés enregistrés dans ce navigateur', 'Guided projects saved in this browser', 'Proyectos guiados guardados en este navegador'],
  'reload': ['Ricarica progetti', 'Recharger les projets', 'Reload projects', 'Recargar proyectos'],
  'empty': ['Nessun progetto guidato salvato.', 'Aucun projet guidé enregistré.', 'No saved guided project.', 'No hay proyectos guiados guardados.'],
  'safety': ['Per lavori tecnici, usa un piano verificato e le competenze necessarie. Questa bozza non certifica misure, sicurezza o risultati.', 'Pour les travaux techniques, utilisez un plan vérifié et les compétences requises. Ce brouillon ne certifie ni mesures, ni sécurité, ni résultats.', 'For technical work, use a verified plan and the required skills. This draft does not certify dimensions, safety or outcomes.', 'Para trabajos técnicos, usa un plan verificado y las competencias necesarias. Este borrador no certifica medidas, seguridad ni resultados.'],
  'manual': ['Scrivi i passaggi da una procedura verificata. La modalità guidata non inventa un progetto tecnico.', 'Saisissez les étapes d’une procédure vérifiée. Le mode guidé n’invente pas de projet technique.', 'Enter steps from a verified procedure. Guided mode does not invent an engineering design.', 'Escribe los pasos de un procedimiento verificado. El modo guiado no inventa un diseño técnico.'],
  'required': ['Compila i campi richiesti entro i limiti.', 'Renseignez les champs requis dans les limites.', 'Complete the required fields within the limits.', 'Rellena los campos requeridos dentro de los límites.'],
  'error': ['Operazione non riuscita. Ricarica il progetto prima di riprovare.', 'Échec de l’opération. Rechargez le projet avant de réessayer.', 'Operation failed. Reload the project before retrying.', 'Operación fallida. Recarga el proyecto antes de reintentar.'],
  'evidence': ['Evidenza osservata da te', 'Preuve observée par vous', 'Evidence you observed', 'Evidencia observada por ti'],
  'record': ['Registra passaggio', 'Enregistrer l’étape', 'Record step', 'Registrar paso'],
  'trial': ['Collaudo finale: confronta con il criterio di accettazione.', 'Validation finale : comparez au critère d’acceptation.', 'Final test: compare with the acceptance criterion.', 'Prueba final: compara con el criterio de aceptación.'],
  'pass': ['Dichiaro collaudo riuscito', 'Je déclare la validation réussie', 'I report a successful test', 'Declaro la prueba exitosa'],
  'fail': ['Dichiaro collaudo non riuscito', 'Je déclare la validation échouée', 'I report a failed test', 'Declaro la prueba fallida'],
  'done': ['Collaudo riuscito dichiarato da te, non verificato automaticamente.', 'Validation réussie déclarée par vous, non vérifiée automatiquement.', 'Successful test reported by you, not automatically verified.', 'Prueba exitosa declarada por ti, no verificada automáticamente.'],
  'failed': ['Collaudo non riuscito dichiarato: correggi il problema prima di riprovare.', 'Échec de validation déclaré : corrigez le problème avant de réessayer.', 'Failed test reported: fix the issue before retrying.', 'Prueba fallida declarada: corrige el problema antes de reintentar.'],
  'tools': ['Strumenti da coinvolgere (richieste manuali, non esecuzione)', 'Outils à solliciter (demandes manuelles, pas d’exécution)', 'Tools to involve (manual requests, not execution)', 'Herramientas a usar (solicitudes manuales, no ejecución)'],
  'toolBrief': ['Cosa chiedere allo strumento per questo passaggio?', 'Que demander à l’outil pour cette étape ?', 'What should the tool help with for this step?', '¿Qué pedir a la herramienta para este paso?'],
  'toolPrepare': ['Prepara richiesta dai requisiti', 'Préparer la demande à partir des exigences', 'Prepare request from requirements', 'Preparar solicitud desde los requisitos'],
  'toolPrepareLong': ['I requisiti superano il limite della richiesta. Scrivi una sintesi verificata manualmente; nessun testo è stato tagliato.', 'Les exigences dépassent la limite de la demande. Rédigez une synthèse vérifiée manuellement ; aucun texte n’a été tronqué.', 'The requirements exceed the request limit. Write a manually reviewed summary; no text was truncated.', 'Los requisitos superan el límite de la solicitud. Escribe un resumen revisado manualmente; no se ha recortado texto.'],
  'toolStep': ['Passaggio attuale', 'Étape actuelle', 'Current step', 'Paso actual'],
  'toolDraftPending': ['Salva oppure scarta la richiesta non salvata prima di registrare il passaggio, per non associarla a quello successivo.', 'Enregistrez ou écartez la demande non enregistrée avant de valider l’étape, afin de ne pas l’associer à la suivante.', 'Save or discard the unsaved request before recording the step, so it is not attached to the next step.', 'Guarda o descarta la solicitud sin guardar antes de registrar el paso, para no asociarla al siguiente.'],
  'toolDiscard': ['Scarta bozza richiesta', 'Écarter le brouillon de demande', 'Discard request draft', 'Descartar borrador de solicitud'],
  'toolSave': ['Registra richiesta locale', 'Enregistrer la demande locale', 'Record local request', 'Registrar solicitud local'],
  'toolEvidence': ['Registra risultato ottenuto manualmente', 'Enregistrer le résultat obtenu manuellement', 'Record manually obtained result', 'Registrar resultado obtenido manualmente'],
  'webResearch': ['Ricerca Web', 'Recherche Web', 'Web research', 'Búsqueda Web'],
  'cad': ['CAD / Stampa 3D', 'CAO / Impression 3D', 'CAD / 3D printing', 'CAD / Impresión 3D'],
  'imageStudio': ['Studio immagini', 'Studio images', 'Image studio', 'Estudio de imágenes'],
  'appBuilder': ['Cantiere applicazioni', 'Atelier applications', 'App Workshop', 'Taller de aplicaciones'],
  'diagnostics': ['Diagnostica', 'Diagnostic', 'Diagnostics', 'Diagnóstico'],
  'external': ['Strumento esterno', 'Outil externe', 'External tool', 'Herramienta externa'],
  'tutorials': ['Tutorial YouTube aggiunti da te (non verificati)', 'Tutoriels YouTube ajoutés par vous (non vérifiés)', 'YouTube tutorials added by you (unverified)', 'Tutoriales YouTube añadidos por ti (no verificados)'],
  'tutorialTitle': ['Titolo del tutorial', 'Titre du tutoriel', 'Tutorial title', 'Título del tutorial'],
  'tutorialLink': ['Link pubblico YouTube', 'Lien public YouTube', 'Public YouTube link', 'Enlace público YouTube'],
  'tutorialSeconds': ['Secondi (facoltativo)', 'Secondes (facultatif)', 'Seconds (optional)', 'Segundos (opcional)'],
  'tutorialSave': ['Salva riferimento', 'Enregistrer la référence', 'Save reference', 'Guardar referencia'],
  'askAI': ['Chiedi proposta IA gratuita (invia i campi al broker)', 'Demander une proposition IA gratuite (envoyer les champs au service)', 'Request free AI proposal (send fields to broker)', 'Solicitar propuesta IA gratuita (enviar campos al servicio)'],
  'stalePlan': ['I requisiti sono cambiati dopo la proposta IA. Il testo precedente resta una bozza; richiedi una nuova proposta o riesamina esplicitamente il piano.', 'Les exigences ont changé depuis la proposition IA. Le texte précédent reste un brouillon ; demandez une nouvelle proposition ou réexaminez explicitement le plan.', 'Requirements changed after the AI proposal. The previous text remains a draft; request a new proposal or explicitly review the plan.', 'Los requisitos cambiaron tras la propuesta IA. El texto anterior sigue como borrador; solicita una nueva propuesta o revisa explícitamente el plan.'],
  'reviewKeptPlan': ['Ho riesaminato il piano per i nuovi requisiti', 'J’ai réexaminé le plan selon les nouvelles exigences', 'I reviewed the plan for the changed requirements', 'He revisado el plan para los nuevos requisitos'],
  'toolOpenInfo': ['Apri solo una bozza modificabile nel Cantiere esistente. Verrà copiato soltanto il testo della richiesta sopra; nessuna generazione o verifica automatica.', 'Ouvrez uniquement un brouillon modifiable dans l’atelier existant. Seul le texte de la demande ci-dessus sera copié ; aucune génération ni validation automatique.', 'Open only an editable draft in the existing Workshop. Only the request text above will be copied; no automatic generation or verification.', 'Abre solo un borrador editable en el taller existente. Solo se copiará el texto de la solicitud anterior; sin generación ni verificación automática.'],
  'toolOpenCad': ['Apri bozza modificabile Stampa 3D', 'Ouvrir le brouillon modifiable Impression 3D', 'Open editable 3D printing draft', 'Abrir borrador editable Impresión 3D'],
  'toolOpenApp': ['Apri bozza modificabile Applicazioni', 'Ouvrir le brouillon modifiable Applications', 'Open editable App draft', 'Abrir borrador editable Aplicaciones'],
  'aiPrivacy': ['Invio esplicito: obiettivo, limiti, materiali e criterio di collaudo saranno trasmessi dal broker a un provider esterno gratuito autorizzato; può essere usato un altro provider gratuito idoneo. Non inserire segreti o dati sensibili.', 'Envoi explicite : objectif, contraintes, matériaux et critère de validation seront transmis par le service à un fournisseur externe gratuit autorisé ; un autre fournisseur gratuit éligible peut être utilisé. N’indiquez aucun secret ni donnée sensible.', 'Explicit send: the broker sends your goal, constraints, materials and test criterion to an approved external free provider; another eligible free provider may be used. Do not enter secrets or sensitive data.', 'Envío explícito: el servicio transmite objetivo, límites, materiales y criterio de prueba a un proveedor externo gratuito autorizado; puede recurrir a otro proveedor gratuito apto. No introduzcas secretos ni datos sensibles.'],
  'cancelEvidence': ['Annulla', 'Annuler', 'Cancel', 'Cancelar'],
  'confirmEvidence': ['Conferma evidenza', 'Confirmer la preuve', 'Confirm evidence', 'Confirmar evidencia'],
  'aiDraft': ['Proposta IA modificabile, non verificata. Controllala prima di salvare.', 'Proposition IA modifiable, non vérifiée. Vérifiez-la avant d’enregistrer.', 'Editable, unverified AI proposal. Review before saving.', 'Propuesta IA editable, no verificada. Revísala antes de guardar.'],
  'aiQuestions': ['L’IA chiede chiarimenti; aggiorna i campi prima di riprovare.', 'L’IA demande des précisions ; renseignez les champs avant de réessayer.', 'AI requests clarification; update the fields before retrying.', 'La IA pide aclaraciones; actualiza los campos antes de reintentar.'],
  'aiUnavailable': ['Proposta IA non disponibile. Il piano manuale resta utilizzabile.', 'Proposition IA indisponible. Le plan manuel reste utilisable.', 'AI proposal unavailable. Manual planning remains available.', 'Propuesta IA no disponible. El plan manual sigue disponible.'],
  'useProposal': ['Usa proposta nel piano', 'Utiliser la proposition dans le plan', 'Use proposal in the plan', 'Usar propuesta en el plan'],
  'keepManual': ['Mantieni piano manuale', 'Conserver le plan manuel', 'Keep manual plan', 'Conservar plan manual'],
  'sampleGoal': ['Organizzare un piccolo spazio domestico con contenitori già disponibili.', 'Organiser un petit espace domestique avec des contenants existants.', 'Organize a small household space using existing containers.', 'Organizar un pequeño espacio doméstico con recipientes existentes.'],
  'sampleConstraints': ['Solo uno spazio accessibile e stabile; niente modifiche, elettricità o acquisti. Misura lo spazio reale.', 'Uniquement un espace accessible et stable ; pas de modification, d’électricité ni d’achat. Mesurez l’espace réel.', 'Only an accessible stable space; no modifications, electricity or purchases. Measure the actual space.', 'Solo un espacio accesible y estable; sin modificaciones, electricidad ni compras. Mide el espacio real.'],
  'sampleMaterials': ['Contenitori esistenti, metro, carta ed etichette.', 'Contenants existants, mètre, papier et étiquettes.', 'Existing containers, tape measure, paper and labels.', 'Recipientes existentes, cinta métrica, papel y etiquetas.'],
  'sampleAcceptance': ['I contenitori stanno nello spazio, sono stabili e ogni oggetto è reperibile senza spostare altri contenitori.', 'Les contenants tiennent dans l’espace, sont stables et chaque objet est accessible sans déplacer les autres.', 'Containers fit, are stable, and each item is retrievable without moving other containers.', 'Los recipientes caben, son estables y cada objeto es accesible sin mover los demás.'],
  'sampleStep1': ['Misura lo spazio e i contenitori disponibili; annota le misure effettive.', 'Mesurez l’espace et les contenants disponibles ; notez les dimensions réelles.', 'Measure the space and available containers; record actual dimensions.', 'Mide el espacio y los recipientes disponibles; anota las medidas reales.'],
  'sampleStep2': ['Raggruppa gli oggetti per uso e scegli solo contenitori che entrano senza ostacoli.', 'Regroupez les objets par usage et choisissez uniquement les contenants qui tiennent sans obstacle.', 'Group items by use and choose only containers that fit without obstruction.', 'Agrupa los objetos por uso y elige solo recipientes que caben sin obstáculos.'],
  'sampleStep3': ['Disponi ed etichetta i contenitori senza modificare lo spazio; verifica la stabilità.', 'Disposez et étiquetez les contenants sans modifier l’espace ; vérifiez la stabilité.', 'Arrange and label the containers without modifying the space; check stability.', 'Coloca y etiqueta los recipientes sin modificar el espacio; comprueba la estabilidad.'],
};

/// Prepare only an editable local draft from the presently saved owner
/// specification and the exact current step. This does not save, send or
/// execute anything, and never truncates requirements or copies prior evidence.
String? prepareGuidedToolBrief(
  WorkshopWebGuidedProject project,
  GuidedToolCapability capability,
  String Function(String) label,
) {
  if (project.ownerReportedPass || project.allStepsRecorded ||
      project.tools.length >= WorkshopWebGuidedProject.maxTools ||
      (capability != GuidedToolCapability.appBuilder &&
       capability != GuidedToolCapability.cad)) return null;
  final brief = <String>[
    '${label('goal')}: ${project.goal}',
    '${label('constraints')}: ${project.constraints}',
    '${label('materials')}: ${project.materials}',
    '${label('toolStep')}: ${project.steps[project.evidence.length]}',
    '${label('acceptance')}: ${project.acceptance}',
  ].join('\n');
  return brief.length <= WorkshopWebGuidedProject.maxEvidence ? brief : null;
}

/// Verify one explicit handoff against the latest scoped archive. A live
/// navigation/scope fence must remain valid before and after the single read.
/// No write, provider, or tool execution; null means cancelled navigation.
Future<GuidedToolIntent?> resolveGuidedToolDraft(
    WorkshopWebGuidedProject snapshot, int index, {
    required Future<List<WorkshopWebGuidedProject>> Function() readScopedProjects,
    required bool Function() mayContinue,
  }) async {
  final requested=snapshot.editableToolDraftAt(index);
  if (requested==null || !mayContinue()) return null;
  final rows=await readScopedProjects();
  if (!mayContinue()) return null;
  final matching=rows.where((row)=>row.id==snapshot.id).toList();
  if (matching.length!=1 || matching.single.revision!=snapshot.revision ||
      aivexusCanonicalJson(matching.single.toJson())!=aivexusCanonicalJson(snapshot.toJson()) ||
      matching.single.editableToolDraftAt(index)!=requested) {
    throw StateError('Guided tool request changed');
  }
  return requested;
}

class WorkshopWebGuidedProjectPage extends StatefulWidget {
  const WorkshopWebGuidedProjectPage({super.key, required this.storage, required this.onBack,this.planner,this.onOpenToolDraft,this.navigationToken});
  final WorkshopWebProjectStorage storage;
  final VoidCallback onBack;
  final WorkshopWebGuidedPlanner? planner;
  final void Function(GuidedToolCapability, String)? onOpenToolDraft;
  final Object? Function()? navigationToken;
  @override
  State<WorkshopWebGuidedProjectPage> createState() => _WorkshopWebGuidedProjectPageState();
}

class _WorkshopWebGuidedProjectPageState extends State<WorkshopWebGuidedProjectPage> {
  final _goal = TextEditingController(), _constraints = TextEditingController(),
      _materials = TextEditingController(), _acceptance = TextEditingController(),
      _steps = TextEditingController(), _evidence = TextEditingController(),
      _toolBrief = TextEditingController(), _tutorialTitle = TextEditingController(),
      _tutorialUrl = TextEditingController(), _tutorialSeconds = TextEditingController();
  List<WorkshopWebGuidedProject> _projects = const [];
  WorkshopWebGuidedProject? _active;
  int? _draft, _toolEditorIndex;
  bool _busy = false, _error = false;
  CancellationToken? _planCancellation;
  List<String> _questions = const [], _proposalSteps = const [];
  bool _aiDraft = false, _aiUnavailable = false, _stalePlan = false;
  int _requirementsRevision=0;
  int? _proposalRevision;
  GuidedToolCapability _capability = GuidedToolCapability.webResearch;

  String t(String key) => guidedLabel(context, key);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    try { _planCancellation?.cancel(); } catch (_) {}
    for (final controller in [_goal,_constraints,_materials,_acceptance,_steps,_evidence,_toolBrief,_tutorialTitle,_tutorialUrl,_tutorialSeconds]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    if (_busy) return;
    setState(() { _busy = true; _error = false; });
    try {
      final rows = await widget.storage.loadGuidedProjects();
      if (!mounted) return;
      setState(() { _projects = rows; _active = null; _draft = null; _toolEditorIndex = null; _evidence.clear(); _toolBrief.clear(); _tutorialTitle.clear(); _tutorialUrl.clear(); _tutorialSeconds.clear(); });
    } catch (_) {
      if (mounted) setState(() => _error = true);
    } finally { if (mounted) setState(() => _busy = false); }
  }

  void _start(bool example) {
    for (final controller in [_goal,_constraints,_materials,_acceptance,_steps,_evidence,_toolBrief,_tutorialTitle,_tutorialUrl,_tutorialSeconds]) {
      controller.clear();
    }
    if (example) {
      _goal.text = t('sampleGoal');
      _constraints.text = t('sampleConstraints');
      _materials.text = t('sampleMaterials');
      _acceptance.text = t('sampleAcceptance');
      _steps.text = [t('sampleStep1'), t('sampleStep2'), t('sampleStep3')].join('\n');
    }
    setState(() { _active = null; _draft = 0; _toolEditorIndex = null; _error = false; _questions=const []; _proposalSteps=const []; _aiDraft=false; _aiUnavailable=false; _stalePlan=false; _requirementsRevision=0; _proposalRevision=null; });
  }

  bool _valid(TextEditingController c, int limit) =>
      c.text.trim().isNotEmpty && c.text.length <= limit;

  List<String> get _planSteps => _steps.text.split('\n').map((s) => s.trim())
      .where((s) => s.isNotEmpty).toList();

  Future<void> _change(Future<WorkshopWebGuidedProject> Function() action,
      {bool clearEvidence = false, bool clearTool = false, bool clearTutorial = false}) async {
    if (_busy) return;
    setState(() { _busy = true; _error = false; });
    try {
      final saved = await action();
      if (!mounted) return;
      setState(() {
        _active = saved; _draft = null; _toolEditorIndex = null;
        _projects = [saved, ..._projects.where((p) => p.id != saved.id)];
        if (clearEvidence) _evidence.clear();
        if (clearTool) _toolBrief.clear();
        if (clearTutorial) { _tutorialTitle.clear(); _tutorialUrl.clear(); _tutorialSeconds.clear(); }
      });
    } catch (_) {
      if (mounted) setState(() => _error = true);
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _suggest() async {
    final planner = widget.planner;
    if (_busy || planner == null || widget.storage.accountScope != null ||
        !_valid(_goal,8000) || !_valid(_constraints,4000) ||
        !_valid(_materials,4000) || !_valid(_acceptance,4000)) return;
    final token = CancellationToken();
    final revision = _requirementsRevision;
    _planCancellation = token;
    setState(() { _busy=true; _aiUnavailable=false; _questions=const []; });
    try {
      final result = await planner.suggest(goal:_goal.text, constraints:_constraints.text,
        materials:_materials.text, acceptance:_acceptance.text,
        language:WorkshopWebLanguageScope.maybeOf(context)?.code ?? 'it',
        cancellation:token);
      if (!mounted || token.isCancelled || _planCancellation != token || revision!=_requirementsRevision) return;
      setState(() {
        if (result.questions.isNotEmpty) {
          _questions=result.questions; _draft=1;
        } else {
          _proposalSteps=result.steps; _proposalRevision=revision; _draft=2;
        }
      });
    } catch (_) {
      if (mounted && !token.isCancelled) setState(() => _aiUnavailable=true);
    } finally {
      if (mounted && _planCancellation == token) setState(() { _busy=false; _planCancellation=null; });
    }
  }

  void _save() {
    if (_stalePlan || _proposalSteps.isNotEmpty || !_valid(_goal,8000) || !_valid(_constraints,4000) ||
        !_valid(_materials,4000) || !_valid(_acceptance,4000) ||
        _steps.text.length > 24000 || _planSteps.isEmpty ||
        _planSteps.length > WorkshopWebGuidedProject.maxSteps ||
        _planSteps.any((s) => s.length > WorkshopWebGuidedProject.maxEvidence)) return;
    _change(() => widget.storage.createGuidedProject(WorkshopWebGuidedProject.create(
      id: const Uuid().v4(), goal: _goal.text, constraints: _constraints.text,
      materials: _materials.text, acceptance: _acceptance.text, steps: _planSteps,
    )));
  }

  Widget _field(String key, TextEditingController controller, int limit,
      {int lines = 3, String? label}) => TextField(
    key: Key('guided_$key'), controller: controller, enabled: !_busy,
    minLines: 1, maxLines: lines, maxLength: limit,
    decoration: InputDecoration(labelText: t(label ?? key)),
    onChanged: (_) => setState(() {
      if (const {'goal','constraints','materials','acceptance'}.contains(key)) {
        _requirementsRevision++;
        if (_aiDraft || _stalePlan || _proposalSteps.isNotEmpty) {
          _stalePlan=true;
          _proposalSteps=const []; _proposalRevision=null;
        }
      }
    }),
  );

  Widget _bubble(String text, {bool owner = false, Key? key}) => Align(
    key:key,
    alignment: owner ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
    child: Container(
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.symmetric(vertical: 5),
      decoration: BoxDecoration(
        color: owner ? Theme.of(context).colorScheme.primaryContainer
            : Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(text),
    ),
  );

  Widget _button(String key, String label, VoidCallback? action) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: FilledButton(key: Key('guided_$key'), onPressed: _busy ? null : action, child: Text(t(label))),
  );

  List<Widget> _draftWidgets() {
    final stage = _draft!;
    if (stage == 0) return [
      _bubble(t('goal')), _field('goal',_goal,8000),
      _button('goal_next','next',_valid(_goal,8000) ? () => setState(() => _draft=1) : null),
    ];
    if (stage == 1) return [
      _bubble(_goal.text, owner:true), _bubble(t('safety')),
      if (_questions.isNotEmpty) ...[_bubble(t('aiQuestions')), for(var i=0;i<_questions.length;i++) _bubble(_questions[i],key:Key('guided_question_$i'))],
      if (_aiUnavailable) _bubble(t('aiUnavailable')),
      _field('constraints',_constraints,4000), _field('materials',_materials,4000),
      _field('acceptance',_acceptance,4000),
      _button('clarify_next','next', _valid(_constraints,4000) && _valid(_materials,4000) &&
          _valid(_acceptance,4000) ? () => setState(() => _draft=2) : null),
      if (widget.planner!=null && widget.storage.accountScope==null) ...[
        _bubble(t('aiPrivacy')),
        _button('ask_ai','askAI',_valid(_constraints,4000)&&_valid(_materials,4000)&&
          _valid(_acceptance,4000)?_suggest:null),
      ],
      TextButton(key:const Key('guided_clarify_back'),onPressed:_busy?null:()=>setState(()=>_draft=0),child:Text(t('back'))),
    ];
    return [
      _bubble(_goal.text,owner:true), _bubble(t(_stalePlan?'stalePlan':_aiDraft?'aiDraft':'manual')),
      if (_stalePlan && _proposalSteps.isEmpty) _button('review_kept_plan','reviewKeptPlan',
        _planSteps.isNotEmpty ? ()=>setState((){_stalePlan=false;_aiDraft=true;}):null),
      if (_proposalSteps.isNotEmpty) ...[
        _bubble(t('aiDraft')),
        for (final step in _proposalSteps) _bubble(step),
        _button('use_proposal','useProposal',_proposalRevision==_requirementsRevision ? ()=>setState(() {
          _steps.text=_proposalSteps.join('\n'); _proposalSteps=const []; _proposalRevision=null; _aiDraft=true; _stalePlan=false;
        }):null),
        OutlinedButton(onPressed:_busy?null:()=>setState(()=>_proposalSteps=const []),child:Text(t('keepManual'))),
      ],
      _field('steps',_steps,24000,lines:8),
      _button('save','save', !_stalePlan && _proposalSteps.isEmpty && _planSteps.isNotEmpty &&
        _planSteps.length <= WorkshopWebGuidedProject.maxSteps &&
        _planSteps.every((s) => s.length <= WorkshopWebGuidedProject.maxEvidence) ? _save : null),
      TextButton(key:const Key('guided_plan_back'),onPressed:_busy?null:()=>setState((){_draft=1;_proposalSteps=const [];_proposalRevision=null;}),child:Text(t('back'))),
    ];
  }

  Future<void> _openToolDraft(WorkshopWebGuidedProject project, int index) async {
    final storage = widget.storage;
    final open = widget.onOpenToolDraft;
    final epoch = widget.navigationToken?.call();
    if (_busy || _active != project || open == null || epoch == null ||
        project.editableToolDraftAt(index)==null) return;
    bool mayContinue() => mounted && identical(widget.storage, storage) &&
        _active==project && identical(widget.navigationToken?.call(),epoch);
    setState(() { _busy = true; _error = false; });
    try {
      final requested = await resolveGuidedToolDraft(project,index,
        readScopedProjects:storage.loadGuidedProjects,mayContinue:mayContinue);
      if (requested == null || !mayContinue()) return;
      // Final synchronous scope/epoch check closes the async gap. The real
      // Home callback invalidates this epoch when opening its editor.
      widget.onOpenToolDraft?.call(requested.capability, requested.brief);
    } catch (_) {
      if (mayContinue()) setState(()=>_error=true);
    } finally {
      if (mounted && identical(widget.storage, storage)) setState(()=>_busy=false);
    }
  }

  List<Widget> _activeWidgets(WorkshopWebGuidedProject project) {
    final supportsPreparation = _capability == GuidedToolCapability.appBuilder ||
        _capability == GuidedToolCapability.cad;
    final prepared = supportsPreparation
        ? prepareGuidedToolBrief(project,_capability,t) : null;
    return [
    _bubble(project.goal,owner:true), _bubble('${t('constraints')}: ${project.constraints}'),
    _bubble('${t('materials')}: ${project.materials}'),
    _bubble('${t('acceptance')}: ${project.acceptance}'),
    Text('${project.evidence.length}/${project.steps.length} · v${project.revision}'),
    for (var i=0;i<project.evidence.length;i++) ...[
      _bubble('${i+1}. ${project.steps[i]}'), _bubble(project.evidence[i],owner:true),
    ],
    if (!project.ownerReportedPass && !project.allStepsRecorded) ...[
      _bubble('${project.evidence.length+1}. ${project.steps[project.evidence.length]}'),
      _field('evidence',_evidence,2000),
      if (_toolBrief.text.isNotEmpty) _bubble(t('toolDraftPending')),
      _button('record','record',_valid(_evidence,2000) && _toolBrief.text.isEmpty ? () {
        if (_toolBrief.text.isNotEmpty || _active!=project) return;
        _change(()=>widget.storage.recordGuidedStep(project,_evidence.text),clearEvidence:true);
      } : null),
    ],
    if (project.allStepsRecorded) ...[
      _bubble(t('trial')),
      for (final trial in project.trials) ...[
        _bubble(t(trial.passed?'done':'failed'),key:trial.passed?const Key('guided_final_pass'):null), _bubble(trial.evidence,owner:true),
      ],
      if (!project.ownerReportedPass && project.trials.length<WorkshopWebGuidedProject.maxTrials) ...[
        _field('trial_evidence',_evidence,2000,label:'evidence'),
        _button('trial_fail','fail',_valid(_evidence,2000)?()=>_change(
          ()=>widget.storage.recordGuidedTrial(project,false,_evidence.text),clearEvidence:true):null),
        _button('trial_pass','pass',_valid(_evidence,2000)?()=>_change(
          ()=>widget.storage.recordGuidedTrial(project,true,_evidence.text),clearEvidence:true):null),
      ],
    ],
    _bubble(t('tools')),
    for (var i=0;i<project.tools.length;i++) ...[
      _bubble('${t(project.tools[i].capability.name)} · ${project.tools[i].step+1}: ${project.tools[i].brief}'),
      if (widget.onOpenToolDraft!=null && project.editableToolDraftAt(i)!=null) ...[
        _bubble(t('toolOpenInfo')),
        _button('tool_open_$i',project.tools[i].capability==GuidedToolCapability.cad?'toolOpenCad':'toolOpenApp',
          ()=>_openToolDraft(project,i)),
      ],
      if (project.tools[i].ownerEvidence!=null) _bubble(project.tools[i].ownerEvidence!,owner:true)
      else if (!project.ownerReportedPass) ...[
        if (_toolEditorIndex==i) _GuidedToolEvidenceEditor(
          key:ValueKey('${project.id}:${project.revision}:$i'),
          title:t('toolEvidence'),cancelLabel:t('cancelEvidence'),confirmLabel:t('confirmEvidence'),
          busy:_busy,onCancel:()=>setState(()=>_toolEditorIndex=null),
          onConfirm:(note) {
            if (!mounted || _busy || _active!=project || _toolEditorIndex!=i) return;
            _change(()=>widget.storage.recordGuidedToolEvidence(project,i,note));
          },
        ) else OutlinedButton(
          key:Key('guided_tool_evidence_$i'), onPressed:_busy?null:()=>setState(()=>_toolEditorIndex=i),child:Text(t('toolEvidence'))),
      ],
    ],
    if (!project.ownerReportedPass && !project.allStepsRecorded &&
        project.tools.length<WorkshopWebGuidedProject.maxTools) ...[
      DropdownButton<GuidedToolCapability>(key:const Key('guided_tool_capability'),
        isExpanded:true, value:_capability,
        items:[for(final capability in GuidedToolCapability.values)
          DropdownMenuItem(value:capability,child:Text(t(capability.name)))],
        onChanged:_busy?null:(value){if(value!=null)setState(()=>_capability=value);}),
      if (supportsPreparation && _toolBrief.text.isEmpty) ...[
        if (prepared==null) _bubble(t('toolPrepareLong'))
        else _button('tool_prepare','toolPrepare',() {
          if (_busy || _active!=project || _toolBrief.text.isNotEmpty) return;
          setState(()=>_toolBrief.text=prepared);
        }),
      ],
      _field('tool_brief',_toolBrief,2000,label:'toolBrief'),
      if (_toolBrief.text.isNotEmpty)
        OutlinedButton(key:const Key('guided_tool_discard'),onPressed:_busy?null:() {
          setState(()=>_toolBrief.clear());
        },child:Text(t('toolDiscard'))),
      _button('tool_save','toolSave',_valid(_toolBrief,2000)?()=>_change(
        ()=>widget.storage.requestGuidedTool(project,_capability,_toolBrief.text),clearTool:true):null),
    ],
    _bubble(t('tutorials')),
    for (final ref in project.tutorials) ...[
      _bubble('${ref.step+1}. ${ref.title} ${ref.seconds==null ? '' : '· ${ref.seconds}s'}'),
      SelectableText(ref.url),
    ],
    if (!project.ownerReportedPass && !project.allStepsRecorded &&
        project.tutorials.length<WorkshopWebGuidedProject.maxTutorials) ...[
      _field('tutorial_title',_tutorialTitle,200,label:'tutorialTitle'),
      _field('tutorial_url',_tutorialUrl,1000,label:'tutorialLink'),
      _field('tutorial_seconds',_tutorialSeconds,5,label:'tutorialSeconds'),
      _button('tutorial_save','tutorialSave',_valid(_tutorialTitle,200)&&_valid(_tutorialUrl,1000)&&
        (_tutorialSeconds.text.trim().isEmpty || (int.tryParse(_tutorialSeconds.text.trim())!=null &&
          int.parse(_tutorialSeconds.text.trim())>=0 && int.parse(_tutorialSeconds.text.trim())<=86400))
          ?()=>_change(()=>widget.storage.addGuidedTutorial(project,_tutorialTitle.text,_tutorialUrl.text,
              int.tryParse(_tutorialSeconds.text.trim())),clearTutorial:true):null),
    ],
    OutlinedButton(onPressed:_busy?null:_load,child:Text(t('saved'))),
    ];
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Align(alignment:Alignment.topCenter,child:ConstrainedBox(
      constraints:const BoxConstraints(maxWidth:720),
      child:ListView(key:const Key('guided_project_page'),padding:const EdgeInsets.all(16),children:[
        Row(children:[IconButton(key:const Key('guided_back'),onPressed:_busy?null:widget.onBack,
          tooltip:t('back'),icon:const Icon(Icons.arrow_back)),Expanded(child:Text(t('title'),style:Theme.of(context).textTheme.headlineSmall))]),
        _bubble(t('intro')),
        if (_busy) const LinearProgressIndicator(),
        if (_error) ...[_bubble(t('error')),OutlinedButton(key:const Key('guided_reload'),onPressed:_busy?null:_load,child:Text(t('reload')))],
        if (_active!=null) ..._activeWidgets(_active!)
        else if (_draft!=null) ..._draftWidgets()
        else ...[
          _button('new','new',()=>_start(false)), _button('example','example',()=>_start(true)),
          Text(t('saved')),
          if (_projects.isEmpty&&!_busy) Text(t('empty')),
          for (final project in _projects) ListTile(
            key:Key('guided_saved_${project.id}'),title:Text(project.goal,maxLines:2,overflow:TextOverflow.ellipsis),
            subtitle:Text(project.ownerReportedPass?t('done'):'${project.evidence.length}/${project.steps.length} · v${project.revision}'),
            onTap:_busy?null:()=>setState((){_active=project;_toolEditorIndex=null;_evidence.clear();_toolBrief.clear();_tutorialTitle.clear();_tutorialUrl.clear();_tutorialSeconds.clear();_error=false;})),
        ],
      ]),
    )),
  );
}

/// Inline editor belongs to the account-keyed guided page, not a Navigator
/// overlay. It cannot outlive account switch, and its own controller follows
/// the field subtree's lifecycle. Confirmation is explicit; cancel saves nothing.
class _GuidedToolEvidenceEditor extends StatefulWidget {
  const _GuidedToolEvidenceEditor({super.key,required this.title,
    required this.cancelLabel,required this.confirmLabel,required this.busy,
    required this.onCancel,required this.onConfirm});
  final String title,cancelLabel,confirmLabel;
  final bool busy;
  final VoidCallback onCancel;
  final ValueChanged<String> onConfirm;
  @override
  State<_GuidedToolEvidenceEditor> createState()=>_GuidedToolEvidenceEditorState();
}

class _GuidedToolEvidenceEditorState extends State<_GuidedToolEvidenceEditor> {
  final _controller=TextEditingController();
  @override
  void dispose(){_controller.dispose();super.dispose();}
  @override
  Widget build(BuildContext context)=>Card(child:Padding(
    padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text(widget.title),
      TextField(key:const Key('guided_tool_note'),controller:_controller,maxLength:2000,maxLines:3,
        enabled:!widget.busy,onChanged:(_)=>setState((){})),
      OutlinedButton(key:const Key('guided_tool_cancel'),onPressed:widget.busy?null:widget.onCancel,child:Text(widget.cancelLabel)),
      FilledButton(key:const Key('guided_tool_confirm'),onPressed:widget.busy||_controller.text.trim().isEmpty||_controller.text.length>2000
        ?null:()=>widget.onConfirm(_controller.text),child:Text(widget.confirmLabel)),
    ]),
  ));
}
