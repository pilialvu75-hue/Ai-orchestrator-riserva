# Repository Instructions (Anti-Regression Rules)

## Primary Rule / Regola Principale
Make ONLY the minimal, surgical changes explicitly requested in the Issue. Do NOT refactor, rewrite, reformat, or "improve" existing working code outside the exact scope of the task.
(Applica SOLO le modifiche minime e chirurgiche richieste nell'Issue. NON riscrivere, riordinare o modificare codice funzionante fuori dallo scopo del task.)

## Strict Prohibitions / Divieti Assoluti
1. **No collateral edits / Zero modifiche collaterali:** Do NOT modify unrelated files, functions, classes, or configurations.
2. **Preserve signatures & contracts / Preserva firme e contratti:** Do NOT rename existing functions, variables, routes, or change their input/output parameters unless explicitly asked.
3. **No speculative fixes / Nessun fix "creativo":** If you discover an unrelated bug or improvement, DO NOT fix it in this PR. Report it in a dedicated "Segnalazioni fuori scopo" section of the PR description AND with a comment on the originating Issue (or, if you are working in a direct conversation with the repository owner, report it there as well).
   (Se scopri un bug o un miglioramento non correlato, NON correggerlo in questa PR. Segnalalo in una sezione dedicata "Segnalazioni fuori scopo" nella descrizione della PR E con un commento nell'Issue di partenza — oppure, se stai lavorando in una conversazione diretta con il proprietario, segnalalo anche lì.)
4. **Ask/Stop on conflict / Fermati in caso di conflitto:** If fixing Task A risks breaking existing behavior (B or C), stop and clearly explain the impact in your PR summary.

## Safety Rules / Regole di Sicurezza
5. **Restore point first / Punto di ripristino prima di tutto:** Before any set of changes, make sure a restore point exists (a dedicated branch pointing at the exact starting commit). Never modify or delete restore-point branches. Work on a separate branch; never commit fixes directly to the default branch unless explicitly asked.
   (Prima di ogni serie di modifiche, assicurati che esista un punto di ripristino: un branch dedicato che punta al commit esatto di partenza. Non modificare né cancellare mai i branch di ripristino. Lavora su un branch separato; non committare fix direttamente sul branch di default, salvo richiesta esplicita.)
6. **No secrets, no new dependencies / Niente segreti, niente nuove dipendenze:** Never commit secrets, tokens, keystores, or credentials. Do not add, remove, or upgrade dependencies unless the Issue explicitly requires it.
7. **Preserve data and compatibility / Preserva dati e compatibilità:** Do not change stored data formats, file formats, versioning schemes, or update channels unless explicitly asked. If a change affects saved data or upgrades from previous versions, stop and explain the impact first.
8. **Minimal diff / Diff minimo:** Do not commit generated files, build outputs, binaries, or formatting-only changes. Every changed line must be justified by the Issue.

## Verification / Verifica
9. **Run existing tests / Esegui i test esistenti:** Before finishing, run the existing tests relevant to the changed code and report the result honestly. Never weaken, delete, or rewrite a test just to make it pass; if a test fails because of your change, fix the change or stop and explain.
   (Prima di finire, esegui i test esistenti pertinenti al codice modificato e riporta l'esito onestamente. Non indebolire, cancellare o riscrivere mai un test solo per farlo passare; se un test fallisce a causa della tua modifica, correggi la modifica oppure fermati e spiega.)
10. **Declare assumptions / Dichiara le assunzioni:** If the Issue is ambiguous, state your interpretation and assumptions in the PR description instead of silently guessing.

## Language / Lingua
11. **Descriptions in Italian / Descrizioni in italiano:** Write PR descriptions, commit messages, status documents, and new explanatory comments in Italian. Keep English only for technical identifiers and terms that must stay in English for compatibility.
    (Scrivi descrizioni delle PR, messaggi di commit, documenti di stato e nuovi commenti esplicativi in italiano. Mantieni l'inglese solo per identificatori tecnici e termini che devono restare in inglese per compatibilità.)

## Verification & PR Summary / Verifica e Riepilogo
Before finishing, always provide in the Pull Request description (in Italian):
- **File modificati:** elenco esatto dei file toccati e il motivo.
- **Impatto:** conferma esplicita se altre funzioni collegate possono risentirne.
- **Come verificare:** passi semplici e chiari per testare la modifica senza leggere codice.
- **Test eseguiti:** quali test sono stati eseguiti e con quale esito (oppure perché non è stato possibile eseguirli).
- **Segnalazioni fuori scopo:** bug o miglioramenti non correlati scoperti durante il lavoro, non corretti in questa PR.
- **Rollback:** come tornare al punto di ripristino se la modifica crea errori o regressioni.
