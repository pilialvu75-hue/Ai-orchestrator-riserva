# Android: distinguere doppia schermata da un riavvio

Usare un emulatore o un dispositivo di test collegato con ADB e una build
**debug** di questa revisione. Il tracciamento non è attivo in release, non
scrive alcun file e non passa per Diagnostics remoto. Comprende solo un
contatore di Activity per processo e nomi di eventi predefiniti; non legge
payload degli intent, campi dello stato salvato, conversazioni o credenziali.

1. Prima di aprire l'app, avviare questa cattura sul computer di test:
   `adb logcat -T 1 -v brief -s AO_STARTUP_LOCAL:I '*:S' | python3 scripts/android_startup_lifecycle.py`
2. Aprire normalmente AI Orchestrator dal launcher. Premere Home, aprire
   un'altra app e tornare ad AI Orchestrator dai Recenti. Ripetere tornando
   dall'icona del launcher. Non cancellare i dati, non forzare l'arresto e
   non riavviare il telefono. Interrompere solo il processo `adb logcat`
   dal terminale in cui gira, lasciando che Python riceva EOF e stampi i
   conteggi; non interrompere l'intera pipeline con Ctrl-C.
3. Interpretare esclusivamente questa breve finestra:
   - `one-process-one-activity-observed`: se compaiono due schermate,
     non è un secondo processo o una seconda MainActivity in questa
     traccia. Indagare LaunchTheme Android e SplashScreen/route Flutter.
   - `multiple-activities-in-one-process`: creazione/ripristino di un'altra
     Activity nello stesso processo. Il contatore di distruzioni dovute
     alla configurazione aiuta a distinguere una ricreazione prevista,
     ma non stabilisce da solo la causa.
   - `multiple-processes`: è stato osservato un nuovo PID. Verificare
     successivamente la causa con le categorie della cronologia uscite
     già esistente; non equivale al riavvio del telefono.
   - `no-startup-evidence`: build, finestra o filtro non adatti; non è un
     risultato negativo del test.

Eseguire i quattro casi sintetici del filtro con
`python3 scripts/android_startup_lifecycle.py --self-test`. Il filtro non
mostra righe grezze, nomi né PID. Il test sintetico non dimostra l'esito
sul Galaxy.
