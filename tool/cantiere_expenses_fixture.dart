import 'dart:convert';

import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';

/// Synthetic engineer outputs used only by the Cantiere CI acceptance run.
/// No user data, paid inference, or application workspace from a real device.
final class CantiereExpensesFixture {
  CantiereExpensesFixture(String scaffoldPubspec)
    : _pubspec = _withStorageDependency(scaffoldPubspec);

  static const title = 'Registro spese offline';
  static const instruction =
      'Crea un registro spese offline per Android. Aggiungi, modifica ed elimina '
      'spese con importo, data, categoria e nota. Salva nel dispositivo, filtra '
      'per mese e categoria, mostra il totale esatto e copia i risultati in CSV.';
  static const criteria = <String>[
    '12,30 € più 4,20 € fa 16,50 € nel mese corretto.',
    'Filtra per categoria e mese senza cambiare le spese salvate.',
    'Modifica ed elimina le spese; riapri e verifica la persistenza locale.',
    'Il CSV protegge separatori, virgolette e formule provenienti dalle note.',
    'Rifiuta importi non validi e compila un APK reale.',
  ];

  final String _pubspec;

  static String _withStorageDependency(String original) {
    final text = original.replaceAll('\r\n', '\n');
    const marker = 'dependencies:\n  flutter:\n    sdk: flutter\n';
    if (!text.contains(marker)) {
      throw const FormatException(
        'Flutter scaffold dependencies not recognized.',
      );
    }
    return text.replaceFirst(marker, '${marker}  path_provider: ^2.1.5\n');
  }

  String orchestratorResponse(InferenceRequest request) =>
      'Usa Flutter Material e path_provider già in cache. Il registro deve '
      'funzionare senza rete e le cifre si sommano come centesimi interi.';

  String architectResponse(InferenceRequest request) {
    if (!request.sessionId.contains(':project-plan')) {
      return 'Mantieni lo scaffold. Prepara la dipendenza di archiviazione, poi '
          'modello, dialogo e schermata, quindi avvio e prove del registro offline.';
    }
    Map<String, Object?> task(
      String id,
      String taskTitle,
      String description,
      List<String> depends,
      List<String> paths,
      List<String> checks,
    ) => {
      'id': id,
      'phaseId': 'expenses',
      'title': taskTitle,
      'description': description,
      'dependsOn': depends,
      'affectedPaths': paths,
      'validationCriteria': checks,
    };
    return jsonEncode({
      'phases': [
        {
          'id': 'expenses',
          'title': title,
          'description': 'Realizza e valida un registro spese locale.',
          'dependsOn': <String>[],
        },
      ],
      'tasks': [
        task(
          'storage-setup',
          'Archivio locale',
          'Dichiara path_provider nello scaffold.',
          [],
          ['pubspec.yaml'],
          ['Risolvi la dipendenza già disponibile nella cache.'],
        ),
        task(
          'expense-domain',
          'Registro delle spese',
          'Implementa archivio locale, importi e CSV.',
          ['storage-setup'],
          ['lib/expense_book.dart'],
          criteria.take(4).toList(),
        ),
        task(
          'expense-dialog',
          'Inserimento spesa',
          'Implementa il dialogo di inserimento e modifica.',
          ['expense-domain'],
          ['lib/expense_dialog.dart'],
          ['Rifiuta input non valido.'],
        ),
        task(
          'expense-page',
          'Schermata del registro',
          'Collega elenco, filtri, modifica, eliminazione ed esportazione.',
          ['expense-dialog'],
          ['lib/expense_page.dart'],
          ['Il filtro alimenta elenco, totale ed esportazione CSV.'],
        ),
        task(
          'expense-entry',
          'Avvio del registro',
          'Avvia il registro locale e segnala eventuali errori di lettura.',
          ['expense-page'],
          ['lib/main.dart'],
          ['Mantieni avvio locale senza accesso di rete.'],
        ),
        task(
          'expense-verification',
          'Collaudo',
          'Verifica salvataggio, filtri, totali, esportazione e input improprio.',
          ['expense-entry'],
          ['test/widget_test.dart'],
          criteria,
        ),
      ],
    });
  }

  String engineerResponse(InferenceRequest request) {
    final session = request.sessionId;
    Map<String, String> change(
      String path,
      String content, {
      String type = 'modification',
    }) => {'path': path, 'type': type, 'content': content};
    final List<Map<String, String>> changes;
    if (session.endsWith(':storage-setup')) {
      changes = [change('pubspec.yaml', _pubspec)];
    } else if (session.endsWith(':expense-domain')) {
      changes = [change('lib/expense_book.dart', _book, type: 'addition')];
    } else if (session.endsWith(':expense-dialog')) {
      changes = [change('lib/expense_dialog.dart', _dialog, type: 'addition')];
    } else if (session.endsWith(':expense-page')) {
      changes = [change('lib/expense_page.dart', _page, type: 'addition')];
    } else if (session.endsWith(':expense-entry')) {
      changes = [change('lib/main.dart', _main)];
    } else if (session.endsWith(':expense-verification')) {
      changes = [change('test/widget_test.dart', _tests)];
    } else {
      throw StateError('Unexpected expenses task identity: $session');
    }
    return jsonEncode({
      'summary': 'Esegui il compito del registro spese offline.',
      'explanation': 'Stadia solo le modifiche previste dal piano.',
      'analysis': 'La UI non richiede rete o permessi per i dati.',
      'changes': changes,
      'validationNotes': criteria,
      'warnings': <String>[],
    });
  }

  String reviewerResponse(InferenceRequest request) {
    final isValidation = request.sessionId.contains(':validation:');
    return jsonEncode({
      if (isValidation) 'valid': true else 'approved': true,
      'summary': 'Output deterministico approvabile per la prova CI.',
      if (isValidation) 'checks': criteria else 'findings': <String>[],
      'warnings': <String>[],
    });
  }
}

const String _main = r'''
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'expense_book.dart';
import 'expense_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final directory = await getApplicationSupportDirectory();
    final book = ExpenseBook(
      File('${directory.path}${Platform.pathSeparator}registro.json'),
    );
    await book.open();
    runApp(ExpenseApp(book: book));
  } catch (_) {
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: Text(
              'Impossibile aprire il registro. I dati non sono stati sovrascritti.',
            ),
          ),
        ),
      ),
    );
  }
}

class ExpenseApp extends StatelessWidget {
  const ExpenseApp({super.key, required this.book});
  final ExpenseBook book;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: ExpensePage(book: book),
  );
}
''';

const String _page = r'''
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'expense_book.dart';
import 'expense_dialog.dart';

class ExpensePage extends StatefulWidget {
  const ExpensePage({super.key, required this.book});
  final ExpenseBook book;

  @override
  State<ExpensePage> createState() => _ExpensePageState();
}

class _ExpensePageState extends State<ExpensePage> {
  String? _month, _category;
  bool _busy = false;

  Future<void> _change(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Impossibile salvare la modifica.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([Expense? row]) async {
    final input = await showDialog<(int, String, String, String)>(
      context: context,
      builder: (context) => ExpenseDialog(row: row),
    );
    if (!mounted || input == null) return;
    await _change(
      () => widget.book.save(row?.id, input.$1, input.$2, input.$3, input.$4),
    );
  }

  @override
  Widget build(BuildContext context) {
    final months =
        widget.book
            .view()
            .map((row) => row.date.substring(0, 7))
            .toSet()
            .toList()
          ..sort();
    final selectedMonth = months.contains(_month) ? _month : null;
    final rows = widget.book.view(month: selectedMonth, category: _category);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Registro spese offline'),
        actions: [
          IconButton(
            tooltip: 'Copia CSV',
            icon: const Icon(Icons.copy),
            onPressed: () async {
              try {
                await Clipboard.setData(
                  ClipboardData(text: ExpenseBook.csv(rows)),
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(const SnackBar(content: Text('CSV copiato.')));
                }
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Copia CSV non disponibile.')),
                  );
                }
              }
            },
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Aggiungi spesa',
        onPressed: _busy ? null : () => _edit(),
        child: const Icon(Icons.add),
      ),
      body: Column(
        children: [
          Wrap(
            children: [
              DropdownButton<String>(
                key: const Key('month'),
                value: selectedMonth,
                hint: const Text('Tutti i mesi'),
                items: [
                  const DropdownMenuItem(
                    value: '',
                    child: Text('Tutti i mesi'),
                  ),
                  for (final m in months)
                    DropdownMenuItem(value: m, child: Text(m)),
                ],
                onChanged: (v) => setState(() => _month = v == '' ? null : v),
              ),
              DropdownButton<String>(
                key: const Key('category'),
                value: _category,
                hint: const Text('Tutte le categorie'),
                items: [
                  const DropdownMenuItem(
                    value: '',
                    child: Text('Tutte le categorie'),
                  ),
                  for (final c in categories)
                    DropdownMenuItem(value: c, child: Text(c)),
                ],
                onChanged: (v) =>
                    setState(() => _category = v == '' ? null : v),
              ),
            ],
          ),
          Text('Totale: ${amountLabel(ExpenseBook.total(rows))} €'),
          Expanded(
            child: ListView(
              children: [
                for (final row in rows)
                  ListTile(
                    key: ValueKey(row.id),
                    title: Text(
                      '${row.category} · ${amountLabel(row.cents)} €',
                    ),
                    subtitle: Text('${row.date} ${row.note}'),
                    onTap: _busy ? null : () => _edit(row),
                    trailing: IconButton(
                      tooltip: 'Elimina spesa',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: _busy
                          ? null
                          : () => _change(() async {
                              final confirm = await showDialog<bool>(
                                context: context,
                                builder: (dialog) => AlertDialog(
                                  title: const Text('Eliminare questa spesa?'),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(dialog, false),
                                      child: const Text('Annulla'),
                                    ),
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(dialog, true),
                                      child: const Text('Elimina'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirm == true)
                                await widget.book.remove(row.id);
                            }),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
''';

const String _dialog = r'''
import 'package:flutter/material.dart';

import 'expense_book.dart';

class ExpenseDialog extends StatefulWidget {
  const ExpenseDialog({required this.row});
  final Expense? row;

  @override
  State<ExpenseDialog> createState() => _ExpenseDialogState();
}

class _ExpenseDialogState extends State<ExpenseDialog> {
  final _form = GlobalKey<FormState>();
  late String _amount = widget.row == null
      ? ''
      : amountLabel(widget.row!.cents);
  late String _date =
      widget.row?.date ?? DateTime.now().toIso8601String().substring(0, 10);
  late String _category = widget.row?.category ?? categories.first;
  late String _note = widget.row?.note ?? '';

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.row == null ? 'Nuova spesa' : 'Modifica spesa'),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              key: const Key('amount-input'),
              initialValue: _amount,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Importo'),
              onChanged: (value) => _amount = value,
              validator: (value) => amountToCents(value ?? '') == null
                  ? 'Inserisci un importo positivo con al massimo due decimali.'
                  : null,
            ),
            TextFormField(
              initialValue: _date,
              decoration: const InputDecoration(labelText: 'Data (AAAA-MM-GG)'),
              onChanged: (value) => _date = value,
              validator: (value) =>
                  isDate(value ?? '') ? null : 'Data non valida.',
            ),
            DropdownButton<String>(
              value: _category,
              items: [
                for (final c in categories)
                  DropdownMenuItem(value: c, child: Text(c)),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _category = value);
              },
            ),
            TextFormField(
              initialValue: _note,
              decoration: const InputDecoration(labelText: 'Nota'),
              maxLength: 200,
              onChanged: (value) => _note = value,
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Annulla'),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState!.validate()) {
            Navigator.pop(context, (
              amountToCents(_amount)!,
              _date,
              _category,
              _note,
            ));
          }
        },
        child: const Text('Salva'),
      ),
    ],
  );
}
''';

const String _book = r'''
import 'dart:convert';
import 'dart:io';

const categories = ['Alimentari', 'Trasporti', 'Casa', 'Altro'];

int? amountToCents(String input) {
  final match = RegExp(r'^(\d{1,7})(?:[,.](\d{1,2}))?

const String _tests = r'''
import 'dart:io';

import 'package:cantiere_first_app/expense_book.dart';
import 'package:cantiere_first_app/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'CRUD, exact cents, filters, CSV and persistence across reopen',
    () async {
      final directory = await Directory.systemTemp.createTemp('book_test_');
      try {
        final file = File(
          '${directory.path}${Platform.pathSeparator}registro.json',
        );
        final book = ExpenseBook(file);
        await book.open();
        await book.save(
          null,
          amountToCents('12,30')!,
          '2026-12-01',
          'Alimentari',
          'un; "test"',
        );
        await book.save(
          null,
          amountToCents('4.20')!,
          '2026-12-02',
          'Trasporti',
          '',
        );
        await book.save(null, 800, '2026-11-10', 'Casa', '=2+2');
        final december = book.view(month: '2026-12');
        expect(ExpenseBook.total(december), 1650);
        expect(
          book.view(month: '2026-12', category: 'Trasporti').single.cents,
          420,
        );
        expect(ExpenseBook.csv(december), contains('"un; ""test"""'));
        expect(ExpenseBook.csv(book.view(month: '2026-11')), contains("'=2+2"));
        final copied = ExpenseBook(file);
        await copied.open();
        expect(copied.view(), hasLength(3));
        await copied.save(2, 500, '2026-12-02', 'Trasporti', 'Modificata');
        await copied.remove(1);
        final reopened = ExpenseBook(file);
        await reopened.open();
        expect(reopened.view(month: '2026-12').single.note, 'Modificata');
        expect(ExpenseBook.total(reopened.view()), 1300);
        expect(amountToCents('0'), isNull);
        expect(amountToCents('1,001'), isNull);
        expect(isDate('2026-02-31'), isFalse);
        await expectLater(
          reopened.save(null, -1, '2026-12-02', 'Casa', ''),
          throwsFormatException,
        );
        expect(ExpenseBook.total(reopened.view()), 1300);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  testWidgets('shows an empty offline ledger and rejects an invalid amount', (
    tester,
  ) async {
    await tester.pumpWidget(ExpenseApp(book: ExpenseBook(File('unused.json'))));
    expect(find.text('Totale: 0,00 €'), findsOneWidget);
    await tester.tap(find.byTooltip('Aggiungi spesa'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('amount-input')), '0');
    await tester.tap(find.text('Salva'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Inserisci un importo positivo'),
      findsOneWidget,
    );
  });
}
''';
)
      .firstMatch(input.trim());
  if (match == null) return null;
  final cents =
      int.parse(match[1]!) * 100 + int.parse((match[2] ?? '').padRight(2, '0'));
  return cents > 0 ? cents : null;
}

String amountLabel(int cents) =>
    '${cents ~/ 100},${(cents % 100).toString().padLeft(2, '0')}';

bool isDate(String value) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}

const String _tests = r'''
import 'dart:io';

import 'package:cantiere_first_app/expense_book.dart';
import 'package:cantiere_first_app/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'CRUD, exact cents, filters, CSV and persistence across reopen',
    () async {
      final directory = await Directory.systemTemp.createTemp('book_test_');
      try {
        final file = File(
          '${directory.path}${Platform.pathSeparator}registro.json',
        );
        final book = ExpenseBook(file);
        await book.open();
        await book.save(
          null,
          amountToCents('12,30')!,
          '2026-12-01',
          'Alimentari',
          'un; "test"',
        );
        await book.save(
          null,
          amountToCents('4.20')!,
          '2026-12-02',
          'Trasporti',
          '',
        );
        await book.save(null, 800, '2026-11-10', 'Casa', '=2+2');
        final december = book.view(month: '2026-12');
        expect(ExpenseBook.total(december), 1650);
        expect(
          book.view(month: '2026-12', category: 'Trasporti').single.cents,
          420,
        );
        expect(ExpenseBook.csv(december), contains('"un; ""test"""'));
        expect(ExpenseBook.csv(book.view(month: '2026-11')), contains("'=2+2"));
        final copied = ExpenseBook(file);
        await copied.open();
        expect(copied.view(), hasLength(3));
        await copied.save(2, 500, '2026-12-02', 'Trasporti', 'Modificata');
        await copied.remove(1);
        final reopened = ExpenseBook(file);
        await reopened.open();
        expect(reopened.view(month: '2026-12').single.note, 'Modificata');
        expect(ExpenseBook.total(reopened.view()), 1300);
        expect(amountToCents('0'), isNull);
        expect(amountToCents('1,001'), isNull);
        expect(isDate('2026-02-31'), isFalse);
        await expectLater(
          reopened.save(null, -1, '2026-12-02', 'Casa', ''),
          throwsFormatException,
        );
        expect(ExpenseBook.total(reopened.view()), 1300);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  testWidgets('shows an empty offline ledger and rejects an invalid amount', (
    tester,
  ) async {
    await tester.pumpWidget(ExpenseApp(book: ExpenseBook(File('unused.json'))));
    expect(find.text('Totale: 0,00 €'), findsOneWidget);
    await tester.tap(find.byTooltip('Aggiungi spesa'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('amount-input')), '0');
    await tester.tap(find.text('Salva'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Inserisci un importo positivo'),
      findsOneWidget,
    );
  });
}
''';
).hasMatch(value)) return false;
  final date = DateTime.tryParse(value);
  return date != null && date.toIso8601String().substring(0, 10) == value;
}

class Expense {
  Expense(this.id, this.cents, this.date, this.category, this.note) {
    if (id < 1 ||
        cents < 1 ||
        cents > 999999999 ||
        !isDate(date) ||
        !categories.contains(category) ||
        note.length > 200) {
      throw const FormatException('Spesa non valida.');
    }
  }

  final int id;
  final int cents;
  final String date;
  final String category;
  final String note;

  factory Expense.fromJson(Map<String, dynamic> json) => Expense(
    json['id'] as int,
    json['cents'] as int,
    json['date'] as String,
    json['category'] as String,
    json['note'] as String,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'cents': cents,
    'date': date,
    'category': category,
    'note': note,
  };
}

class ExpenseBook {
  ExpenseBook(this.file);

  final File file;
  List<Expense> _rows = [];

  Future<void> open() async {
    if (!await file.exists()) return;
    final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    if (json['version'] != 1) {
      throw const FormatException('Versione del registro non supportata.');
    }
    final rows = (json['expenses'] as List<dynamic>)
        .map((row) => Expense.fromJson(row as Map<String, dynamic>))
        .toList();
    if (rows.map((row) => row.id).toSet().length != rows.length) {
      throw const FormatException('Spese duplicate nel registro.');
    }
    _rows = rows;
  }

  List<Expense> view({String? month, String? category}) {
    return _rows.where((row) {
      return (month == null || row.date.startsWith('$month-')) &&
          (category == null || row.category == category);
    }).toList()..sort((a, b) {
      final dates = b.date.compareTo(a.date);
      return dates != 0 ? dates : b.id.compareTo(a.id);
    });
  }

  Future<void> save(
    int? id,
    int cents,
    String date,
    String category,
    String note,
  ) async {
    final largestId = _rows.fold(0, (max, row) => row.id > max ? row.id : max);
    final replacement = Expense(
      id ?? largestId + 1,
      cents,
      date,
      category,
      note,
    );
    if (id != null && !_rows.any((row) => row.id == id)) {
      throw const FormatException('Spesa non trovata.');
    }
    final next = _rows.where((row) => row.id != replacement.id).toList()
      ..add(replacement);
    await _write(next);
  }

  Future<void> remove(int id) async =>
      _write(_rows.where((row) => row.id != id).toList());

  Future<void> _write(List<Expense> next) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.next');
    await temp.writeAsString(
      jsonEncode({'version': 1, 'expenses': next}),
      flush: true,
    );
    await temp.rename(file.path);
    _rows = next;
  }

  static int total(Iterable<Expense> rows) =>
      rows.fold(0, (sum, row) => sum + row.cents);

  static String csv(Iterable<Expense> rows) {
    String quote(String text) => '"${text.replaceAll('"', '""')}"';
    String safeNote(String text) =>
        RegExp(r'^\s*[=+@-]').hasMatch(text) ? "'$text" : text;
    return [
      'Data;Categoria;Importo;Nota',
      for (final row in rows)
        [
          row.date,
          row.category,
          amountLabel(row.cents),
          safeNote(row.note),
        ].map(quote).join(';'),
    ].join('\r\n');
  }
}
''';

const String _tests = r'''
import 'dart:io';

import 'package:cantiere_first_app/expense_book.dart';
import 'package:cantiere_first_app/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'CRUD, exact cents, filters, CSV and persistence across reopen',
    () async {
      final directory = await Directory.systemTemp.createTemp('book_test_');
      try {
        final file = File(
          '${directory.path}${Platform.pathSeparator}registro.json',
        );
        final book = ExpenseBook(file);
        await book.open();
        await book.save(
          null,
          amountToCents('12,30')!,
          '2026-12-01',
          'Alimentari',
          'un; "test"',
        );
        await book.save(
          null,
          amountToCents('4.20')!,
          '2026-12-02',
          'Trasporti',
          '',
        );
        await book.save(null, 800, '2026-11-10', 'Casa', '=2+2');
        final december = book.view(month: '2026-12');
        expect(ExpenseBook.total(december), 1650);
        expect(
          book.view(month: '2026-12', category: 'Trasporti').single.cents,
          420,
        );
        expect(ExpenseBook.csv(december), contains('"un; ""test"""'));
        expect(ExpenseBook.csv(book.view(month: '2026-11')), contains("'=2+2"));
        final copied = ExpenseBook(file);
        await copied.open();
        expect(copied.view(), hasLength(3));
        await copied.save(2, 500, '2026-12-02', 'Trasporti', 'Modificata');
        await copied.remove(1);
        final reopened = ExpenseBook(file);
        await reopened.open();
        expect(reopened.view(month: '2026-12').single.note, 'Modificata');
        expect(ExpenseBook.total(reopened.view()), 1300);
        expect(amountToCents('0'), isNull);
        expect(amountToCents('1,001'), isNull);
        expect(isDate('2026-02-31'), isFalse);
        await expectLater(
          reopened.save(null, -1, '2026-12-02', 'Casa', ''),
          throwsFormatException,
        );
        expect(ExpenseBook.total(reopened.view()), 1300);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  testWidgets('shows an empty offline ledger and rejects an invalid amount', (
    tester,
  ) async {
    await tester.pumpWidget(ExpenseApp(book: ExpenseBook(File('unused.json'))));
    expect(find.text('Totale: 0,00 €'), findsOneWidget);
    await tester.tap(find.byTooltip('Aggiungi spesa'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('amount-input')), '0');
    await tester.tap(find.text('Salva'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Inserisci un importo positivo'),
      findsOneWidget,
    );
  });
}
''';
