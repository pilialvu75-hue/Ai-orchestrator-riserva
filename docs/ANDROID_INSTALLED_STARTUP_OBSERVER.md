# Diagnosi avvio Android, build già installata

Questo controllo è per la build Android di distribuzione (`com.aiorchestrator`)
già installata sul dispositivo di test. Non richiede una nuova APK, non avvia
comandi di modifica, non forza arresti o riavvii, non legge Logcat o i file
privati dell’app. Agire solo su un dispositivo autorizzato per il test con ADB
già disponibile. Il filtro del servizio Android è limitato al pacchetto:
l’output dei comandi non viene stampato, salvato o inviato.

1. Sul computer collegato al dispositivo, avvia:
   `python3 scripts/android_installed_startup_observer.py`.
2. Segui i prompt. Apri dall’icona e osserva quante schermate compaiono.
   Poi premi Home, apri un’altra app e torna ad AI Orchestrator dai Recenti.
   Annota quando vedi la doppia schermata e se la chat aperta resta.
3. Condividi solo le categorie finali, insieme all'osservazione visiva.

Interpretazione:

* `different-process-observed`: le due istantanee hanno PID diversi. È un
  cambio di processo app osservato, non un riavvio del telefono; non indica
  da solo la causa del cambio.
* `different-task-record-in-same-process-observed`: PID uguale, record di
  `MainActivity` diverso. Utile per concentrarsi sul ripristino dell’Activity.
* `same-process-and-task-record-observed`: i due campioni concordano; non
  esclude che una Activity o un motore Flutter sia stato ricreato fra le
  istantanee. Se compaiono due schermate solo all'apertura e prima il
  processo non era rilevabile, confrontare `LaunchTheme` Android e
  `SplashScreen` Flutter; il risultato non prova che siano loro la causa.
* `same-process-task-record-unconfirmed` / `insufficient-observation`:
  il solo PID non basta o il formato non era riconoscibile. Per maggiore
  precisione resta disponibile la traccia locale debug nella PR #1479.

I cinque casi deterministici si eseguono con:
`python3 scripts/android_installed_startup_observer.py --self-test`.
Le fixture non sono una prova su un Galaxy reale.
