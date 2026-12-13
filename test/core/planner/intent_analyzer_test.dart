import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/core/orchestrator/intent_analyzer.dart';
import 'package:ai_orchestrator/core/orchestrator/task_type.dart';

void main() {
  const analyzer = IntentAnalyzer();

  group('IntentAnalyzer – existing command keywords', () {
    test('apri → command', () {
      expect(analyzer.analyze('apri la fotocamera'), TaskType.command);
    });

    test('chiama → command', () {
      expect(analyzer.analyze('chiama Mario'), TaskType.command);
    });

    test('lancia → command', () {
      expect(analyzer.analyze('lancia l\'app'), TaskType.command);
    });
  });

  group('IntentAnalyzer – planning keywords', () {
    test('pianifica → plan', () {
      expect(analyzer.analyze('pianifica il progetto'), TaskType.plan);
    });

    test('decomponi → plan', () {
      expect(analyzer.analyze('decomponi il task'), TaskType.plan);
    });

    test('orchestrate → plan', () {
      expect(analyzer.analyze('orchestrate this goal'), TaskType.plan);
    });

    test('orchestrazione → plan', () {
      expect(
        analyzer.analyze('ho bisogno di una orchestrazione'),
        TaskType.plan,
      );
    });

    test('pianificazione → plan', () {
      expect(analyzer.analyze('voglio una pianificazione'), TaskType.plan);
    });
  });

  group('IntentAnalyzer – coding keywords', () {
    test('implementa → coding', () {
      expect(analyzer.analyze('implementa la funzione di login'), TaskType.coding);
    });

    test('implement → coding', () {
      expect(analyzer.analyze('implement a retry mechanism'), TaskType.coding);
    });

    test('refactor → coding', () {
      expect(analyzer.analyze('refactor this class'), TaskType.coding);
    });

    test('refactoring → coding', () {
      expect(analyzer.analyze('do a refactoring of the module'), TaskType.coding);
    });

    test('debug → coding', () {
      expect(analyzer.analyze('debug this error'), TaskType.coding);
    });

    test('bugfix → coding', () {
      expect(analyzer.analyze('do a bugfix for issue 42'), TaskType.coding);
    });

    test('script → coding', () {
      expect(analyzer.analyze('write a script for this'), TaskType.coding);
    });

    test('codice → coding', () {
      expect(analyzer.analyze('scrivi del codice per questo'), TaskType.coding);
    });
  });

  group('Document references are not coding instructions', () {
    test('article code and price in attached PDF stay chat', () {
      expect(
        analyzer.analyze('Qual è il prezzo della teiera rossa, la quantità e il codice riportati nel documento? Cita la pagina.'),
        TaskType.chat,
      );
      expect(analyzer.analyze('Qual è il codice TR-07?'), TaskType.chat);
      expect(analyzer.analyze('Spiegami questo codice articolo.'), TaskType.chat);
    });

    test('explicit writing code still uses coding planning', () {
      expect(analyzer.analyze('scrivi del codice per questo'), TaskType.coding);
      expect(analyzer.analyze('genera codice per login'), TaskType.coding);
      expect(analyzer.analyze('implementa la funzione'), TaskType.coding);
    });
  });

  group('Italian person names are conversational, never device commands', () {
    test('the two physical S24 declarations are chat', () {
      expect(analyzer.analyze('Per questa prova, il mio amico si chiama Étienne.'),
          TaskType.chat);
      expect(analyzer.analyze('il nome del mio collega è Mika'), TaskType.chat);
      expect(analyzer.analyze('ed è un idiota'), TaskType.chat);
      expect(analyzer.analyze('come si chiama il mio collega?'), TaskType.chat);
      expect(analyzer.analyze('Come si chiama il mio amico?'), TaskType.chat);
      expect(analyzer.analyze('e che cosa è Mika?'), TaskType.chat);
    });

    test('real device actions still route to executor', () {
      expect(analyzer.analyze('chiama Mario'), TaskType.command);
      expect(analyzer.analyze('apri la fotocamera'), TaskType.command);
      expect(analyzer.analyze('per favore chiama Mario'), TaskType.command);
      expect(analyzer.analyze('lancia la app'), TaskType.command);
    });
  });

  group('IntentAnalyzer – chat fallback', () {
    test('general question → chat', () {
      expect(analyzer.analyze('what is the weather today?'), TaskType.chat);
    });

    test('empty string → chat', () {
      expect(analyzer.analyze(''), TaskType.chat);
    });

    test('unrelated text → chat', () {
      expect(analyzer.analyze('racconta una storia'), TaskType.chat);
    });
  });

  group('Only direct plan/coding action requests leave conversational chat', () {
    test('mentions, questions and negative instructions stay chat', () {
      for (final prompt in [
        'Niente debug per ora, salutami e basta',
        'Debug significa cercare un errore?',
        'Debug is a technical term, can you explain it?',
        'Per favore, non implementare nulla: dimmi come stai',
        'Non fare refactor di questo modulo, spiegami il perché',
        'Spiegami la differenza tra un script e un programma',
        'Ho finito la pianificazione ieri, come stai?',
        'Nel mio script ci sono due funzioni, quale delle due ti sembra più chiara?',
        'Cosa significa implementare una funzione?',
        'Please do not debug it yet; explain the error',
        'Évite le script pour le moment, explique-moi seulement',
      ]) {
        expect(analyzer.analyze(prompt), TaskType.chat, reason: prompt);
      }
    });

    test('explicit polite actions and script requests retain task routing', () {
      expect(analyzer.analyze('Per favore, pianifica il progetto'), TaskType.plan);
      expect(analyzer.analyze('Puoi pianificare il progetto?'), TaskType.plan);
      expect(analyzer.analyze('Vorrei che tu decomponessi il task'), TaskType.plan);
      expect(analyzer.analyze('Per favore, implementa la funzione'), TaskType.coding);
      expect(analyzer.analyze('Puoi implementare la funzione?'), TaskType.coding);
      expect(analyzer.analyze('Mi scrivi uno script per riordinare i file?'), TaskType.coding);
      expect(analyzer.analyze('Can you refactor this class?'), TaskType.coding);
      expect(analyzer.analyze('Écris un script qui affiche un texte'), TaskType.coding);
    });

    test('independent device commands and explicit web searches are unchanged', () {
      expect(analyzer.analyze('apri la fotocamera'), TaskType.command);
      expect(analyzer.analyze('cerca Arlecchino'), TaskType.webSearch);
      expect(analyzer.analyze('notizie di oggi'), TaskType.webSearch);
    });
  });

  group('IntentAnalyzer – command takes precedence over plan', () {
    test('apri + pianifica → command', () {
      // command keywords are checked first
      expect(
        analyzer.analyze('apri e poi pianifica il progetto'),
        TaskType.command,
      );
    });
  });
}
