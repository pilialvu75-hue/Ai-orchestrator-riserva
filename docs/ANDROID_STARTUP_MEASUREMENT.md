# Misurare l’avvio di AI Orchestrator su Android

Il logo statico non cambia attese o ordine di bootstrap; il suo test
widget verifica il primo frame, non i tempi effettivi sul Galaxy.

Confrontare 505682 e il candidato su un dispositivo Android **di prova** con
i due APK equivalenti per tipo di build, impostazioni, stato della cache
e modello. Annotare almeno cinque campioni per tipo di avvio e confrontare
mediana e casi estremi. Non disinstallare, cancellare dati o forzare l’arresto
sul telefono personale. Non cambiare consensi o credenziali per il test.

- **A freddo:** su un dispositivo di prova, con processo non in esecuzione,
  avviare dall’icona. Per la sola prima apparizione dell’app usare TTID
  con Android Studio o `adb shell am start -W` verso la sua attività
  launcher. Consultare
  [Android Developers](https://developer.android.com/topic/performance/issues/launch-time)
  per le differenze fra TTID e TTFD.
- **Tornando dai Recenti:** Home, altra app, poi Recenti. Separare
  ritorno alla stessa schermata, ricreazione Activity e cambio del processo.
  Non trattare un ritorno all’Activity già attiva come un altro avvio a freddo.
- **Usabilità:** misurare dall’apertura alla prima schermata che risponde,
  senza digitare dati. Se appare il consenso, annotarne la comparsa come
  stato distinto; non saltarlo. Non attribuire a TTID il successivo tempo
  necessario a rendere la schermata utilizzabile.

Per scomporre il tempo, su una build di prova e profilo vuoto, confrontare
le differenze temporali fra i soli marcatori già presenti:
`[BOOT] init begin`, `[WARMUP] startup checks begin`,
`[WARMUP] startup checks complete`, `[BOOT] init complete`.
Prima di `init begin` c’è anche l’inizializzazione della persistenza locale
dei log; durante il warmup sono previste verifiche di database, modalità e
modello, poi la verifica del runtime locale se selezionato. Sono fasi da
misurare, non cause già provate. Un ritorno normale in primo piano non
riesegue lo stesso bootstrap. Conservare solo tempi/categorie, non Logcat
grezzo, testo delle chat, payload o credenziali. Senza campioni sul dispositivo
non attribuire un’accelerazione alla modifica grafica.
