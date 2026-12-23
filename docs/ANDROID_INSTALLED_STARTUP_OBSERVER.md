# Diagnosi avvio Android, build già installata

Solo su un dispositivo autorizzato con ADB già disponibile. Questo controllo
verifica il pacchetto e il codice build attesi, quindi osserva soltanto
il PID di `com.aiorchestrator` in quattro istanti. Non richiede una nuova APK,
non forza arresti o riavvii, e non legge né Logcat né dump di Activity o
file privati dell’app. I PID non sono stampati, salvati o inviati.

1. Sul computer collegato al dispositivo, avvia
   `python3 scripts/android_installed_startup_observer.py` (su Windows si può usare
   `py -3` al posto di `python3`). La build attesa è 505708; una build diversa
   interrompe la prova prima di campionare il processo. Per una versione nota
   diversa usare `--expected-version-code CODICE`.
2. Segui i prompt. Apri dall’icona e osserva quante schermate compaiono.
   Poi premi Home, apri un’altra app e torna ad AI Orchestrator dai Recenti.
   Annota quando vedi la doppia schermata e se la chat aperta resta.
3. Se vuoi misurare la velocità, usa un cronometro separato: dal tocco
   sull’icona (oppure da Recenti, annotandolo separatamente) fino a quando
   la chat è utilizzabile. Non misurare fino alla scomparsa del logo e non
   usare i prompt del terminale come cronometro. Confronta solo prove con la
   stessa condizione iniziale: processo assente osservato oppure già attivo,
   stesso telefono e stesse impostazioni, senza forzare l’arresto. Non fare
   downgrade per ottenere il confronto.
4. Condividi soltanto le categorie finali, il tempo approssimativo se rilevato
   e se hai visto la seconda schermata; niente screenshot o nomi delle chat.

Interpretazione:

* `different-process-observed`: apertura e ritorno mostrano PID diversi.
  È un cambio del processo app, non un riavvio del telefono. Non indica
  da solo la causa del cambio.
* `same-process-observed`: i due campioni hanno lo stesso PID. Non dimostra
  che MainActivity o il motore Flutter siano rimasti invariati. Per
  distinguerli serve il test locale con build debug documentato nella PR #1479.
* `insufficient-observation`: PID mancante all’apertura o al ritorno;
  nessuna conclusione sulla ripresa.

La finestra del ritorno usa gli stessi campioni, senza nuove letture:
- `observed-pid-changed-before-return`: il PID era già cambiato prima
  di tornare dai Recenti e coincide con quello al ritorno.
- `observed-pid-changed-around-return`: i campioni prima e dopo il ritorno
  hanno PID diversi. Non dimostra che il tocco abbia causato il cambio.
- `process-observed-after-background-absence`: processo non osservato in
  background e poi osservato al ritorno, anche se il valore del PID coincide.
- `no-pid-change-observed` o `no-process-observed-after-return`: nessun
  cambio di PID nei campioni oppure campione finale mancante. Non sono una
  prova di continuità dell’Activity; un PID può anche essere riutilizzato.

I nove casi deterministici si eseguono con:
`python3 scripts/android_installed_startup_observer.py --self-test`.
Le fixture non sono una prova su un Galaxy reale.
