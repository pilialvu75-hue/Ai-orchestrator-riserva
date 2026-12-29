import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:ai_orchestrator/core/config/ai/assistant_reply_language_policy.dart';
import 'package:ai_orchestrator/core/config/ai/system_prompt_config.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_reasoning_output.dart';
import 'package:ai_orchestrator/core/runtime/inference/completion_output.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_web_search_policy.dart';

import 'package:ai_orchestrator/core/runtime/inference/chat_turn.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_inference_model_ids.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_forensics.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';

const String _completeSystemPrompt =
    'You are a helpful assistant. Give complete answers when appropriate.';

// Istruzione per l'abilitazione della ricerca web.
// Viene aggiunta SOLO quando la richiesta richiede dati dinamici o una ricerca
// esplicitamente online. Le domande fattuali stabili restano locali.
const String _webSearchInstruction =
    "IMPORTANTE: Hai accesso a Internet tramite il tag <search>query</search>. "
    "Se l'utente chiede notizie, meteo, fatti recenti, dati in tempo reale o informazioni che cambiano nel tempo, "
    "NON rispondere d'istinto. DEVI invocare una ricerca scrivendo ESCLUSIVAMENTE il tag <search>query di ricerca</search>. "
    "Non aggiungere altro prima o dopo il tag.";

class LocalPromptTemplates {
  LocalPromptTemplates._();

  /// Explicit identities only: Coder V2 does not use the R1 protocol.
  /// Used solely by the opt-in Windows Assistant compatibility path.
  static bool isDeepSeekCoderV2(String modelId) {
    final id = modelId.trim().toLowerCase();
    return id == 'deepseek_coder_v2_lite_instruct' ||
        id == 'deepseek-coder-v2-lite-instruct-q3_k_m.gguf';
  }

  static bool usesDeepSeekR1AssistantOutput(String modelId) =>
      !isDeepSeekCoderV2(modelId) &&
      LocalInferenceModelIds.resolveTemplate(modelId) ==
          LocalInferenceModelIds.templateDeepSeek;

  // The installed completion transport tokenizes with add_special=true.
  // Let its GGUF BOS policy insert BOS once, rather than duplicating it here.
  static String _buildDeepSeekCoderV2Prompt(
      String system, List<ChatTurn> context, String user) {
    final out = StringBuffer();
    if (system.isNotEmpty) out.write('$system\n\n');
    for (final turn in context) {
      switch (turn.role) {
        case ChatRole.system:
          out.write('${turn.content}\n\n');
          break;
        case ChatRole.user:
          out.write('User: ${turn.content}\n\n');
          break;
        case ChatRole.assistant:
          out.write('Assistant: ${turn.content}<｜end▁of▁sentence｜>');
          break;
      }
    }
    out.write('User: $user\n\nAssistant:');
    return out.toString();
  }


  // ===========================================================================
  // CONTEXT BUDGET
  // ===========================================================================
  //
  // AndroidFfiRuntimeProvider usa attualmente nCtx=4096.
  //
  // MemoryWindowManager seleziona già il contesto dell'Assistente prima che
  // questo composer venga chiamato. Manteniamo comunque un bound legacy per
  // altri caller diretti, ma non dobbiamo troncare di nuovo una history valida
  // a soli 12 turni.
  //
  // Il limite in caratteri resta una rete di sicurezza temporanea finché il
  // runtime Local non applicherà il budget finale tramite il tokenizer nativo.
  // Non tronchiamo un messaggio a metà: conserviamo turni completi e recenti.
  static const int _maxContextChars = 11000;
  static const int _maxContextTurns = 80;

  static String compose({
    required String modelId,
    required String prompt,
    String? systemPrompt,
    List<ChatTurn> context = const [],
    bool enforceLegacyContextBound = true,
    bool emitDiagnostics = true,
    bool preserveHistoryPrefix = false,
    bool assistantModelCompatibility = false,
  }) {
    if (!emitDiagnostics) {
      return runZoned(
        () => compose(
          modelId: modelId,
          prompt: prompt,
          systemPrompt: systemPrompt,
          context: context,
          enforceLegacyContextBound: enforceLegacyContextBound,
          emitDiagnostics: true,
          preserveHistoryPrefix: preserveHistoryPrefix,
          assistantModelCompatibility: assistantModelCompatibility,
        ),
        zoneValues: const <Object?, Object?>{
          #suppressLocalPromptDiagnostics: true,
        },
      );
    }
    var cleanedSystemPrompt = _clean(systemPrompt);
    var userPrompt = prompt.trim();
    // A changing minute in the system prefix invalidates the cached history.
    // Keep the current clock intact, next to the current question instead.
    final clockPattern = RegExp(
      r'Device system time \(local\): [^\n]+?Verify changing external facts with current sources\.',
    );
    final clock = clockPattern.firstMatch(cleanedSystemPrompt ?? '');
    if (clock != null) {
      final currentClock = clock.group(0)!;
      cleanedSystemPrompt = _clean(cleanedSystemPrompt!.replaceFirst(clockPattern, ''));
      userPrompt = '[CURRENT DEVICE CONTEXT]\n$currentClock\n\n$userPrompt';
    }

    // Fresh evidence varies per request. Desktop Assistant can keep it after
    // history so a changed source does not invalidate the historical KV prefix.
    // The trusted evidence policy remains in the system turn; source text is
    // still untrusted data and is preserved verbatim with its URLs.
    if (preserveHistoryPrefix) {
      const marker = '[WEB SEARCH RESULTS]\n';
      final sourceStart = cleanedSystemPrompt?.indexOf(marker) ?? -1;
      if (sourceStart >= 0) {
        final evidence = cleanedSystemPrompt!.substring(sourceStart);
        cleanedSystemPrompt = _clean(cleanedSystemPrompt.substring(0, sourceStart));
        userPrompt = '$evidence\n\n$userPrompt';
      }
    }

    /*
     * IMPORTANT:
     *
     * The web-search protocol must NOT be injected into every prompt.
     *
     * Stable factual questions should be answered locally when possible.
     * Search is reserved for explicit web intent or information whose value is
     * expected to change with time.
     */
    final enableWebSearch =
        !AssistantWebSearchPolicy.isOfflineOnly(cleanedSystemPrompt) &&
        !AssistantWebSearchPolicy.hasInjectedContext(
          prompt: prompt,
          // Inspect the original system evidence before moving it after history.
          systemPrompt: systemPrompt,
        ) &&
        AssistantWebSearchPolicy.shouldSearch(prompt);

    final baseSystemPrompt =
        cleanedSystemPrompt ?? _completeSystemPrompt;

    final finalSystemPrompt = enableWebSearch
        ? '$baseSystemPrompt\n\n$_webSearchInstruction'
        : baseSystemPrompt;

    // -------------------------------------------------------------------------
    // Context cleaning
    // -------------------------------------------------------------------------
    //
    // Prima eliminiamo turni vuoti/esclusi.
    // Poi applichiamo il budget di contesto mantenendo i turni più recenti.
    //
    // IMPORTANTE:
    // il contesto filtrato non modifica request.context;
    // viene usata esclusivamente la lista locale per questa composizione.
    final cleanedContext = context
        .where(
          (turn) =>
              !turn.excludeFromContext &&
              turn.content.trim().isNotEmpty,
        )
        .map(
          (turn) => turn.copyWith(
            content: turn.role == ChatRole.assistant
                ? CompletionOutput.cleanTrailingMarkers(turn.content).trim()
                : turn.content.trim(),
          ),
        )
        .toList(growable: false);

    final boundedContext = enforceLegacyContextBound
        ? _boundContext(
            cleanedContext,
            maxChars: _maxContextChars,
            maxTurns: _maxContextTurns,
          )
        : List<ChatTurn>.unmodifiable(cleanedContext);

    final template =
        LocalInferenceModelIds.resolveTemplate(modelId);

    final originalContextChars = cleanedContext.fold<int>(
      0,
      (sum, turn) => sum + turn.content.length,
    );

    final boundedContextChars = boundedContext.fold<int>(
      0,
      (sum, turn) => sum + turn.content.length,
    );

    final webSystemPromptChars =
        enableWebSearch ? finalSystemPrompt.length : 0;

    _emit(
      '[PROMPT_BEGIN] '
      'model=$modelId '
      'prompt_chars=${userPrompt.length}',
    );

    _emit(
      '[PROMPT_SYSTEM_SIZE] '
      'chars=${finalSystemPrompt.length}',
    );

    _emit(
      '[PROMPT_CONTEXT_SIZE] '
      'turns=${boundedContext.length} '
      'chars=$boundedContextChars '
      'original_turns=${cleanedContext.length} '
      'original_chars=$originalContextChars',
    );

    _emit(
      '[PROMPT_CONTEXT_BOUND] '
      'applied=${boundedContext.length != cleanedContext.length || boundedContextChars != originalContextChars} '
      'mode=${enforceLegacyContextBound ? 'legacy_chars' : 'runtime_tokens'} '
      'max_chars=${enforceLegacyContextBound ? _maxContextChars : 0} '
      'max_turns=${enforceLegacyContextBound ? _maxContextTurns : cleanedContext.length}',
    );

    _emit(
      '[PROMPT_WEB_RESULTS_SIZE] '
      'chars=$webSystemPromptChars',
    );

    _emit(
      '[PROMPT_WEB_SEARCH] '
      'enabled=$enableWebSearch '
      'reason=${enableWebSearch ? 'dynamic_or_explicit_query' : 'ordinary_conversation'}',
    );

    if (assistantModelCompatibility &&
        (modelId.toLowerCase().contains('spark_x2_5') || modelId.toLowerCase().contains('spark-x2.5'))) {
      final composed = _buildSparkAssistantPrompt(finalSystemPrompt, boundedContext, userPrompt);
      _logFinalPromptMetrics(composed, userPrompt.length);
      return composed;
    }

    switch (template) {
      case LocalInferenceModelIds.templateNemotron:
        return _buildNemotronPrompt(
          systemPrompt: finalSystemPrompt,
          context: boundedContext,
          userPrompt: userPrompt,
        );

      case 'llama3':
        return _buildLlama3Prompt(
          systemPrompt: finalSystemPrompt,
          context: boundedContext,
          userPrompt: userPrompt,
          includeBos: !assistantModelCompatibility,
        );

      case LocalInferenceModelIds.templateQwen:
      case 'qwen': // Historical alias.
        return _buildQwenChatPrompt(
          systemPrompt: finalSystemPrompt,
          context: boundedContext,
          userPrompt: userPrompt,
          suppressThinking:
              LocalInferenceModelIds.isQwen3Thinking(modelId),
        );

      case 'deepseek':
        if (assistantModelCompatibility && isDeepSeekCoderV2(modelId)) {
          final composed = _buildDeepSeekCoderV2Prompt(
              finalSystemPrompt, boundedContext, userPrompt);
          _logFinalPromptMetrics(composed, userPrompt.length);
          return composed;
        }
        return _buildDeepSeekR1Prompt(
          systemPrompt: finalSystemPrompt,
          context: boundedContext,
          userPrompt: userPrompt,
          includeBos: !assistantModelCompatibility,
        );

      case 'gemma':
        if (assistantModelCompatibility) {
          final composed = _buildGemmaAssistantPrompt(finalSystemPrompt, boundedContext, userPrompt);
          _logFinalPromptMetrics(composed, userPrompt.length);
          return composed;
        }
        return _buildGemmaPrompt(
          systemPrompt: finalSystemPrompt,
          context: boundedContext,
          userPrompt: userPrompt,
        );

      case 'phi3':
        return _buildPhi3Prompt(
          systemPrompt: finalSystemPrompt,
          context: boundedContext,
          userPrompt: userPrompt,
        );

      case 'mistral':
        return _buildMistralPrompt(
          systemPrompt: finalSystemPrompt,
          context: boundedContext,
          userPrompt: userPrompt,
        );

      case 'zephyr':
        return _buildZephyrPrompt(
          systemPrompt: finalSystemPrompt,
          context: boundedContext,
          userPrompt: userPrompt,
        );

      default:
        final buffer = StringBuffer();

        buffer.writeln('');
        buffer.writeln('System: $finalSystemPrompt');
        buffer.writeln();

        for (final turn in boundedContext) {
          buffer.writeln(
            '${_roleName(turn.role)}: ${turn.content}',
          );
        }

        if (boundedContext.isNotEmpty) {
          buffer.writeln();
        }

        buffer.write('User: $userPrompt');

        final composed = buffer.toString();

        _logFinalPromptMetrics(
          composed,
          userPrompt.length,
        );

        return composed;
    }
  }

  // ===========================================================================
  // CONTEXT BOUNDING
  // ===========================================================================

  /// Mantiene il contesto più recente entro un budget conservativo.
  ///
  /// Il metodo:
  ///
  /// - non modifica la lista originale;
  /// - non tronca singoli messaggi;
  /// - mantiene i turni più recenti;
  /// - rispetta un limite sia di caratteri sia di numero di turni;
  /// - evita che una history molto lunga consumi tutto il context window.
  static List<ChatTurn> _boundContext(
    List<ChatTurn> context, {
    required int maxChars,
    required int maxTurns,
  }) {
    if (context.isEmpty) {
      return const [];
    }

    if (maxChars <= 0 || maxTurns <= 0) {
      return const [];
    }

    var usedChars = 0;
    var selected = <ChatTurn>[];

    /*
     * Partiamo dalla fine perché il contesto più recente ha il maggior
     * valore per una conversazione multi-turno.
     *
     * Non interrompiamo un messaggio a metà.
     */
    for (var index = context.length - 1;
        index >= 0 && selected.length < maxTurns;
        index--) {
      final turn = context[index];
      final contentLength = turn.content.length;

      if (contentLength == 0) {
        continue;
      }

      /*
       * Se il singolo turno supera il budget totale, non lo tronchiamo.
       * In questo caso non possiamo conservarlo insieme al resto della
       * history senza violare la regola "messaggi completi".
       *
       * Il prompt corrente resterà comunque sempre presente.
       */
      if (contentLength > maxChars) {
        continue;
      }

      if (usedChars + contentLength > maxChars) {
        continue;
      }

      selected.add(turn);
      usedChars += contentLength;
    }

    selected = selected.reversed.toList();

    return List<ChatTurn>.unmodifiable(selected);
  }

  static String? _clean(String? value) {
    if (value == null) {
      return null;
    }

    final trimmed = value.trim();

    return trimmed.isEmpty ? null : trimmed;
  }

  // Text-only branch of NVIDIA's official Nano 4B chat template:
  // https://huggingface.co/nvidia/NVIDIA-Nemotron-3-Nano-4B-BF16/blob/main/tokenizer_config.json
  // Use enable_thinking=false for the interactive local assistant. This is a
  // generation prefix, not Qwen's /no_think instruction.
  static String _buildNemotronPrompt({
    required String systemPrompt,
    required List<ChatTurn> context,
    required String userPrompt,
  }) {
    final buffer = StringBuffer();
    void appendTurn(String role, String content) {
      buffer.write('<|im_start|>$role\n$content<|im_end|>\n');
    }

    appendTurn('system', systemPrompt);
    for (final turn in context) {
      var content = turn.content;
      if (turn.role == ChatRole.assistant) {
        // All historical assistant turns precede the current user prompt.
        // Keep final answers and omit completed historical reasoning.
        final closingThink = content.lastIndexOf('</think>');
        if (closingThink >= 0) {
          content = content.substring(closingThink + '</think>'.length);
        } else {
          final openingThink = content.indexOf('<think>');
          if (openingThink >= 0) {
            content = content.substring(0, openingThink);
          }
        }
        content = '<think></think>${content.trim()}';
      }
      appendTurn(_roleName(turn.role), content);
    }
    appendTurn('user', userPrompt);
    buffer.write('<|im_start|>assistant\n<think></think>');
    final composed = buffer.toString();
    _logFinalPromptMetrics(composed, userPrompt.length);
    return composed;
  }

  static String _buildLlama3Prompt({
    required String systemPrompt,
    required List<ChatTurn> context,
    required String userPrompt,
    bool includeBos = true,
  }) {
    final buffer = StringBuffer();

    if (includeBos) {
      buffer.writeln('');
      buffer.write('<|begin_of_text|>');
    }
    buffer.write(
      '<|start_header_id|>system<|end_header_id|>\n\n',
    );

    buffer.write(systemPrompt);
    buffer.write('<|eot_id|>');

    for (final turn in context) {
      buffer.write(
        '<|start_header_id|>${_roleName(turn.role)}'
        '<|end_header_id|>\n\n',
      );

      buffer.write(turn.content);
      buffer.write('<|eot_id|>');
    }

    buffer.write(
      '<|start_header_id|>user<|end_header_id|>\n\n',
    );

    buffer.write(userPrompt);
    buffer.write('<|eot_id|>');

    buffer.write(
      '<|start_header_id|>assistant<|end_header_id|>\n\n',
    );

    final composed = buffer.toString();

    _logFinalPromptMetrics(
      composed,
      userPrompt.length,
    );

    return composed;
  }

  static String _buildQwenChatPrompt({
    required String systemPrompt,
    required List<ChatTurn> context,
    required String userPrompt,
    bool suppressThinking = false,
  }) {
    final buffer = StringBuffer();

    buffer.writeln('');
    buffer.write('<|im_start|>system\n');

    buffer.write(systemPrompt);
    buffer.write('\n<|im_end|>\n');

    for (final turn in context) {
      buffer.write(
        '<|im_start|>${_roleName(turn.role)}\n',
      );

      buffer.write(turn.content);
      buffer.write('\n<|im_end|>\n');
    }

    final effectiveUserPrompt = suppressThinking
        ? '/no_think\n$userPrompt'
        : userPrompt;

    buffer.write('<|im_start|>user\n');
    buffer.write(effectiveUserPrompt);
    buffer.write('\n<|im_end|>\n');
    buffer.write('<|im_start|>assistant\n');

    final composed = buffer.toString();

    _logFinalPromptMetrics(
      composed,
      userPrompt.length,
    );

    return composed;
  }

  /// Template ufficiale DeepSeek-R1 / DeepSeek-R1-Distill-*.
  ///
  /// Basato sul chat_template ufficiale del tokenizer
  /// DeepSeek-R1-Distill-Qwen.
  ///
  /// Struttura:
  ///
  /// <｜begin▁of▁sentence｜>{system}
  /// <｜User｜>{user}
  /// <｜Assistant｜>{assistant}<｜end▁of▁sentence｜>
  /// ...
  /// <｜User｜>{current user}
  /// <｜Assistant｜><think>
  ///
  /// IMPORTANTE:
  ///
  /// - NON usare ChatML Qwen.
  /// - NON inserire EOS dopo i messaggi USER, inclusa la history.
  /// - I messaggi ASSISTANT già completati ricevono EOS.
  /// - La generazione corrente viene aperta con
  ///   <｜Assistant｜><think>\n.
  /// - Il BOS viene emesso esplicitamente.
  /// - DeepSeek-R1-Distill non usa /no_think.
  static String _buildDeepSeekR1Prompt({
    required String systemPrompt,
    required List<ChatTurn> context,
    required String userPrompt,
    bool includeBos = true,
  }) {
    const bos = '<｜begin▁of▁sentence｜>';
    const userTag = '<｜User｜>';
    const assistantTag = '<｜Assistant｜>';
    const eos = '<｜end▁of▁sentence｜>';

    final buffer = StringBuffer();

    if (includeBos) buffer.write(bos);

    if (systemPrompt.trim().isNotEmpty) {
      buffer.write(systemPrompt.trim());
    }

    for (final turn in context) {
      final content =
          _cleanDeepSeekAssistantContent(turn.content);

      if (content.isEmpty) {
        continue;
      }

      switch (turn.role) {
        case ChatRole.system:
          buffer.write(content);
          break;

        case ChatRole.user:
          // Official DeepSeek-R1-Distill chat template does not append EOS
          // after user turns. EOS terminates completed assistant turns only.
          buffer.write(userTag);
          buffer.write(content);
          break;

        case ChatRole.assistant:
          buffer.write(assistantTag);
          buffer.write(content);
          buffer.write(eos);
          break;
      }
    }

    buffer.write(userTag);
    buffer.write(userPrompt);

    buffer.write(assistantTag);
    buffer.write('<think>\n');

    final composed = buffer.toString();

    _logFinalPromptMetrics(
      composed,
      userPrompt.length,
    );

    _emit(
      '[PROMPT_TEMPLATE_DEEPSEEK] '
      'bos=$includeBos '
      'reasoning_prompt=true '
      'context_turns=${context.length}',
    );

    return composed;
  }

  /// Rimuove il reasoning dalle risposte DeepSeek già presenti
  /// nella history.
  ///
  /// Conserviamo la risposta finale dopo </think>, evitando di
  /// trascinare il chain-of-thought nella conversazione successiva.
  static String _cleanDeepSeekAssistantContent(
    String content,
  ) {
    final trimmed = content.trim();

    if (trimmed.isEmpty) {
      return '';
    }

    final closingThink = trimmed.lastIndexOf('</think>');

    if (closingThink >= 0) {
      final finalAnswer =
          trimmed.substring(
            closingThink + '</think>'.length,
          ).trim();

      if (finalAnswer.isNotEmpty) {
        return finalAnswer;
      }

      return '';
    }

    return trimmed;
  }

  /// Template Mistral Instruct.
  ///
  /// Per la famiglia Mistral manteniamo il protocollo storico
  /// [INST] ... [/INST] con BOS <s> e EOS </s>.
  ///
  /// Formato tipico:
  ///
  /// <s>[INST] system
  ///
  /// user [/INST] assistant</s>
  /// [INST] next user [/INST] next assistant</s>
  ///
  /// Il system prompt viene incorporato nel primo blocco USER,
  /// coerentemente con il chat template Mistral 7B Instruct.
  static String _buildMistralPrompt({
    required String systemPrompt,
    required List<ChatTurn> context,
    required String userPrompt,
  }) {
    const bos = '<s>';
    const eos = '</s>';
    const instOpen = '[INST]';
    const instClose = '[/INST]';

    final buffer = StringBuffer();

    buffer.write(bos);

    var systemText = systemPrompt.trim();

    final turns = <ChatTurn>[];

    for (final turn in context) {
      if (turn.role == ChatRole.system) {
        final content = turn.content.trim();

        if (content.isNotEmpty) {
          systemText = systemText.isEmpty
              ? content
              : '$systemText\n\n$content';
        }

        continue;
      }

      turns.add(turn);
    }

    /*
     * Mistral Instruct richiede alternanza user/assistant.
     *
     * Non ricostruiamo artificialmente turni mancanti e non
     * duplichiamo la history.
     */
    final normalizedTurns = <ChatTurn>[];
    ChatRole? previousRole;

    for (final turn in turns) {
      if (previousRole == turn.role) {
        final previous = normalizedTurns.removeLast();

        final mergedContent =
            '${previous.content.trim()}\n\n${turn.content.trim()}';

        normalizedTurns.add(
          previous.copyWith(
            content: mergedContent.trim(),
          ),
        );
      } else {
        normalizedTurns.add(turn);
        previousRole = turn.role;
      }
    }

    for (final turn in normalizedTurns) {
      if (turn.role == ChatRole.user) {
        var userContent = turn.content.trim();

        if (systemText.isNotEmpty &&
            buffer.length == bos.length) {
          userContent =
              '$systemText\n\n$userContent';
        }

        buffer.write(
          '$instOpen $userContent $instClose',
        );
      } else if (turn.role == ChatRole.assistant) {
        buffer.write(
          ' ${turn.content.trim()}$eos',
        );
      }
    }

    var currentUserContent = userPrompt;

    if (systemText.isNotEmpty &&
        normalizedTurns.isEmpty) {
      currentUserContent =
          '$systemText\n\n$currentUserContent';
    }

    buffer.write(
      '$instOpen $currentUserContent $instClose',
    );

    final composed = buffer.toString();

    _logFinalPromptMetrics(
      composed,
      userPrompt.length,
    );

    _emit(
      '[PROMPT_TEMPLATE_MISTRAL] '
      'bos=true '
      'inst=true '
      'context_turns=${normalizedTurns.length}',
    );

    return composed;
  }


  // Assistant-only text templates, verified against the installed GGUF
  // /apply-template output. The canonical Workshop composer stays unchanged.
  static String _buildGemmaAssistantPrompt(
      String system, List<ChatTurn> context, String user) {
    final turns = <MapEntry<String, String>>[];
    var instructions = system.trim();
    for (final turn in context) {
      if (turn.role == ChatRole.system) {
        instructions += '\n\n${turn.content.trim()}';
      } else {
        turns.add(MapEntry(
            turn.role == ChatRole.assistant ? 'model' : 'user', turn.content.trim()));
      }
    }
    turns.add(MapEntry('user', user));
    // Gemma has no system role. Put trusted instructions in the first user
    // turn. A history window may start with an assistant answer; retain that
    // answer after an instruction-only user turn rather than losing it.
    if (turns.first.key != 'user') {
      turns.insert(0, MapEntry('user', instructions));
    } else {
      turns[0] = MapEntry('user', '$instructions\n${turns.first.value}');
    }
    final normalized = <MapEntry<String, String>>[];
    for (final turn in turns) {
      if (normalized.isNotEmpty && normalized.last.key == turn.key) {
        final previous = normalized.removeLast();
        normalized.add(MapEntry(turn.key, '${previous.value}\n\n${turn.value}'));
      } else {
        normalized.add(turn);
      }
    }
    final out = StringBuffer();
    for (final turn in normalized) {
      out.write('<start_of_turn>${turn.key}\n${turn.value}<end_of_turn>\n');
    }
    out.write('<start_of_turn>model\n');
    return out.toString();
  }

  static String _buildSparkAssistantPrompt(
      String system, List<ChatTurn> context, String user) {
    const start = '<｜start▁of▁sentence｜>';
    const end = '<｜end▁of▁sentence｜>';
    final out = StringBuffer();
    out.write('$start<|System|>\nyou are a helpful assistant.');
    if (system.trim().isNotEmpty) out.write('\n\n${system.trim()}');
    out.write(end);
    for (final turn in context) {
      if (turn.role == ChatRole.assistant) {
        var content = turn.content.trim();
        final closing = content.lastIndexOf('</think>');
        if (closing >= 0) content = content.substring(closing + '</think>'.length).trimLeft();
        out.write('$start<|Bot|></think>$content$end');
      } else {
        final role = turn.role == ChatRole.system ? 'System' : 'User';
        out.write('$start<|$role|>${turn.role == ChatRole.system ? '\n' : ''}${turn.content}$end');
      }
    }
    out.write('$start<|User|>$user$end$start<|Bot|></think>');
    return out.toString();
  }

  static String _buildGemmaPrompt({
    required String systemPrompt,
    required List<ChatTurn> context,
    required String userPrompt,
  }) {
    final buffer = StringBuffer();

    buffer.writeln('');

    buffer.write(
      '<start_of_turn>system\n'
      '$systemPrompt\n'
      '<end_of_turn>\n',
    );

    for (final turn in context) {
      buffer.write(
        '<start_of_turn>${_gemmaRoleName(turn.role)}\n',
      );

      buffer.write('${turn.content}\n');
      buffer.write('<end_of_turn>\n');
    }

    buffer.write(
      '<start_of_turn>user\n'
      '$userPrompt\n'
      '<end_of_turn>\n',
    );

    buffer.write('<start_of_turn>model\n');

    final composed = buffer.toString();

    _logFinalPromptMetrics(
      composed,
      userPrompt.length,
    );

    return composed;
  }

  static String _buildPhi3Prompt({
    required String systemPrompt,
    required List<ChatTurn> context,
    required String userPrompt,
  }) {
    final buffer = StringBuffer();

    buffer.write(
      '<|system|>\n'
      '${systemPrompt.trim()}\n'
      '<|end|>\n',
    );

    for (final turn in context) {
      buffer.write(
        '<|${_roleName(turn.role)}|>\n',
      );

      buffer.write('${turn.content}\n');
      buffer.write('<|end|>\n');
    }

    buffer.write(
      '<|user|>\n'
      '$userPrompt\n'
      '<|end|>\n',
    );

    buffer.write('<|assistant|>\n');

    final composed = buffer.toString();

    _logFinalPromptMetrics(
      composed,
      userPrompt.length,
    );

    return composed;
  }

  static String _buildZephyrPrompt({
    required String systemPrompt,
    required List<ChatTurn> context,
    required String userPrompt,
  }) {
    final buffer = StringBuffer();

    buffer.writeln('');

    buffer.write(
      '<|system|>\n'
      '$systemPrompt\n'
      '</s>\n',
    );

    for (final turn in context) {
      final tag = _zephyrRoleName(turn.role);

      buffer.write(
        '$tag\n'
        '${turn.content}\n'
        '</s>\n',
      );
    }

    buffer.write(
      '<|user|>\n'
      '$userPrompt\n'
      '</s>\n',
    );

    buffer.write('<|assistant|>\n');

    final composed = buffer.toString();

    _logFinalPromptMetrics(
      composed,
      userPrompt.length,
    );

    return composed;
  }

  static void _emit(String message) {
    if (Zone.current[#suppressLocalPromptDiagnostics] == true) {
      return;
    }
    RuntimeEventLog.instance.emit(message);
  }

  static void _logFinalPromptMetrics(
    String composed,
    int userPromptChars,
  ) {
    _emit(
      '[PROMPT_FINAL_SIZE] chars=${composed.length}',
    );

    _emit(
      '[PROMPT_FINAL_TOKENS] '
      'estimate=${(composed.length / 4).ceil()}',
    );

    _emit(
      '[PROMPT_SENT] '
      'hash=${secureForensicHash(composed)} '
      'prompt_chars=$userPromptChars',
    );
  }

  static String _roleName(ChatRole role) {
    switch (role) {
      case ChatRole.assistant:
        return 'assistant';

      case ChatRole.system:
        return 'system';

      case ChatRole.user:
        return 'user';
    }
  }

  static String _gemmaRoleName(ChatRole role) {
    switch (role) {
      case ChatRole.assistant:
        return 'model';

      case ChatRole.system:
        return 'system';

      case ChatRole.user:
        return 'user';
    }
  }

  static String _zephyrRoleName(ChatRole role) {
    switch (role) {
      case ChatRole.assistant:
        return '<|assistant|>';

      case ChatRole.system:
        return '<|system|>';

      case ChatRole.user:
        return '<|user|>';
    }
  }
}

// Pure helper, no I/O, no native allocation. All eligibility checked by caller.
class StockQwenWarmPrefixMemo {
  const StockQwenWarmPrefixMemo._({
    required this.nativeHandle, required this.sessionId,
    required this.modelId, required this.modelPath, required this.historyRevision,
    required this.expectedHistoryDigest, required this.decorations,
  });
  final int nativeHandle, historyRevision;
  final String sessionId, modelId, modelPath, expectedHistoryDigest;
  // One nullable prefix per historical user turn; no raw user/assistant text.
  final List<String?> decorations;
  bool matches(int handle, String session, String model, String path,
      int revision, List<ChatTurn> history) =>
    handle > 0 && nativeHandle == handle && sessionId == session &&
    modelId == model && modelPath == path && historyRevision == revision &&
    expectedHistoryDigest == StockQwenWarmPrefixPlan.digest(history) &&
    decorations.length == history.length ~/ 2;
}

class StockQwenWarmPrefixPlan {
  StockQwenWarmPrefixPlan._({
    required this.nativeHandle, required this.sessionId,
    required this.modelId, required this.modelPath, required this.historyRevision,
    required this.history, required this.rawPrompt,
    required this.currentDecoration, required this.priorDecorations,
  });
  final int nativeHandle, historyRevision;
  final String sessionId, modelId, modelPath, rawPrompt, currentDecoration;
  final List<ChatTurn> history; // only staged inside current request
  final List<String?> priorDecorations;
  static String digest(List<ChatTurn> history) => sha256.convert(utf8.encode(
      jsonEncode(history.map((turn) => [turn.role.name, turn.content,
          turn.excludeFromContext]).toList(growable: false)))).toString();
  static bool _validHistory(List<ChatTurn> turns) =>
      turns.length.isEven && turns.length <= 32 &&
      turns.fold<int>(0, (sum, turn) => sum + turn.content.length) <= 32768 &&
      turns.asMap().entries.every((entry) =>
          entry.value.role == (entry.key.isEven ? ChatRole.user : ChatRole.assistant) &&
          !entry.value.excludeFromContext &&
          entry.value.content.trim().isNotEmpty &&
          entry.value.content == entry.value.content.trim() &&
          (entry.value.role != ChatRole.assistant ||
            CompletionOutput.cleanTrailingMarkers(entry.value.content).trim() ==
                entry.value.content));

  static StockQwenWarmPrefixPlan? prepare({
    required bool eligible, required int nativeHandle, required int historyRevision,
    required String sessionId, required String modelId, required String modelPath,
    required String rawPrompt, required String systemPrompt,
    required List<ChatTurn> history, StockQwenWarmPrefixMemo? previous,
  }) {
    if (!eligible || nativeHandle <= 0 ||
        !const ['qwen3_1_7b', 'qwen3_4b'].contains(modelId) ||
        sessionId.isEmpty || modelPath.isEmpty ||
        rawPrompt.isEmpty || rawPrompt.length > 2048 || rawPrompt != rawPrompt.trim() ||
        // Never add cold work to long or pre-existing conversations. Seed only
        // a short first turn; an exact memo is required for appended history.
        (previous == null && (history.isNotEmpty || rawPrompt.length > 256)) ||
        AssistantReasoningOutput.requestsLiteralThinkTags(rawPrompt) ||
        rawPrompt.toLowerCase().contains('<!--meta') ||
        rawPrompt.toLowerCase().contains('[turn context]') ||
        rawPrompt.toLowerCase().contains('[/turn context]') ||
        history.any((turn) => turn.content.toLowerCase().contains('<!--meta') ||
            turn.content.toLowerCase().contains('[turn context]') ||
            turn.content.toLowerCase().contains('[/turn context]')) ||
        !_validHistory(history) ||
        AssistantWebSearchPolicy.shouldSearch(rawPrompt)) return null;
    final stockHinted = AssistantReplyLanguagePolicy.withCurrentTurnHint(
        systemPrompt: SystemPromptConfig.defaultPrompt, userPrompt: rawPrompt);
    if (!systemPrompt.startsWith('$stockHinted\n\n')) return null;
    final clock = systemPrompt.substring(stockHinted.length + 2);
    // Exact app-owned temporal suffix; a changed/custom/memory/web string fails.
    final clockMatch = RegExp(r'^Device system time \(local\): [^\n;]+; UTC offset: [+-]\d{2}:\d{2}; timezone label: [^\n;]+\. For current date/time, answer directly using this device clock \(not independently verified\)\. Do not invent a location\. Verify changing external facts with current sources\.$').firstMatch(clock);
    if (clockMatch == null || clockMatch.end != clock.length) return null;
    if (previous != null && !previous.matches(nativeHandle, sessionId,
        modelId, modelPath, historyRevision, history)) return null;
    final languageHint = stockHinted.substring(SystemPromptConfig.defaultPrompt.length).trim();
    final decoration = '[TURN CONTEXT]\n$clock\n'
        '${languageHint.isEmpty ? '' : '$languageHint\n'}'
        '[/TURN CONTEXT]\n\n';
    return StockQwenWarmPrefixPlan._(
        nativeHandle: nativeHandle, sessionId: sessionId, modelId: modelId,
        modelPath: modelPath, rawPrompt: rawPrompt, historyRevision: historyRevision,
        currentDecoration: decoration,
        history: List.unmodifiable(history),
        priorDecorations: List.unmodifiable(previous?.decorations ??
            List<String?>.filled(history.length ~/ 2, null)));
  }

  List<ChatTurn> decoratedHistory() => [
    for (var i = 0; i < history.length; i++)
      if (i.isEven && priorDecorations[i ~/ 2] != null)
        history[i].copyWith(content: '/no_think\n'
            '${priorDecorations[i ~/ 2]}${history[i].content}')
      else history[i],
  ];
  String render({bool baseOnly = false}) =>
      LocalPromptTemplates._buildQwenChatPrompt(
          systemPrompt: SystemPromptConfig.defaultPrompt +
              '\n\n[TURN CONTEXT] blocks describe their own turns. Use the latest block for current time and reply language.',
          context: baseOnly ? const [] : decoratedHistory(),
          userPrompt: '$currentDecoration$rawPrompt',
          suppressThinking: true);
  StockQwenWarmPrefixMemo? complete(String deliveredAssistant) {
    // Match the Assistant wrapper's existing leading-Qwen reasoning cleanup.
    // Do not retain hidden tokens or change delivered output. If incomplete,
    // no memo; the exact next-history digest is still the authoritative gate.
    final String visible;
    try {
      final filter = AssistantReasoningFilter();
      visible = (filter.add(deliveredAssistant) ?? '') + (filter.finish() ?? '');
    } on AssistantReasoningIncomplete {
      return null;
    }
    final text = CompletionOutput.cleanTrailingMarkers(visible).trim();
    if (text.isEmpty || text == '\u200B') return null;
    final appended = [...history,
        ChatTurn(role: ChatRole.user, content: rawPrompt),
        ChatTurn(role: ChatRole.assistant, content: text)];
    if (!_validHistory(appended)) return null;
    return StockQwenWarmPrefixMemo._(
        nativeHandle: nativeHandle, sessionId: sessionId, modelId: modelId,
        modelPath: modelPath, historyRevision: historyRevision,
        expectedHistoryDigest: digest(appended),
        decorations: List.unmodifiable([...priorDecorations, currentDecoration]));
  }
}

/// Single process-local memo; consumed at each new request. An epoch protects
/// against delayed completion after release/background/cancel.
class StockQwenWarmPrefixCache {
  StockQwenWarmPrefixMemo? _memo;
  int _epoch = 0;
  int get epoch => _epoch;
  StockQwenWarmPrefixMemo? take() {
    final old = _memo;
    _memo = null;
    return old;
  }
  void invalidate() {
    _memo = null;
    _epoch++;
  }
  void commit(StockQwenWarmPrefixMemo? memo, int epoch, int historyRevision) {
    if (epoch == _epoch && memo?.historyRevision == historyRevision) _memo = memo;
  }
}
