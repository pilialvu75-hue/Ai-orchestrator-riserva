# AIVEXUS Studio 3D

## Fase 13.1 — Audit

Il Cantiere riconosce già il tipo `cad` tramite `AivexusProjectExtension` e lo salva come bozza. Il passaggio a Studio è attualmente disponibile per i progetti software Web. Conserviamo il tipo esistente e aggiungiamo il percorso CAD a Studio.

Le funzioni di revisione e selezione della versione usano D1 e conservano la generazione precedente. Il contratto attuale verifica applicazioni HTML in Chromium e consegna i sorgenti ZIP. La conversione CAD richiede un risultato tipizzato con sorgente SCAD e STL. I download e le versioni devono usare gli stessi controlli di proprietà. L'anteprima 3D dovrà leggere lo STL verificato.

Il contratto degli allegati esiste già in `AivexusAttachmentStore`. Il percorso da foto dovrà produrre gli stessi parametri CAD, indicando misure confermate, stimate e sconosciute. Il caricamento e la rimozione dei metadati precedono ogni eventuale elaborazione cloud autorizzata.

## Fase 13.2 — Primo motore

Il primo percorso accetta cinque dimensioni numeriche in millimetri, produce OpenSCAD con un modello fisso e converte la geometria in STL con la CLI. La CI esegue la conversione per 80 × 60 × 30 e 90 × 60 × 30 mm, controllando ingombro e vertici della cavità. Pareti da 2 mm, fondo da 3 mm. La prova copre il motore CAD. Anteprima, versioni in Studio, analisi da foto e compatibilità FDM dipendono dai successivi collaudi.

Il prossimo passo è integrare il risultato CAD nei contratti del runner e delle versioni, mantenendo i controlli esistenti sui progetti software. La prima anteprima dovrà usare il file STL salvato. Il controllo manifold e il profilo stampante sono criteri di consegna delle fasi successive.

## Checkpoint Web precedente

- La PR #1299 è su main al commit `7ab222b130ffff0cd9616058c31f528f3b18bdf2`. Il deploy privato #45974918311 è riuscito.
- Contatore Semplice. Versione iniziale `4c528359-2640-4986-9c53-bedd0d4effeb`, versione rivista `54216260-40c8-42eb-afc4-2f1092b2e3e3`. La v2 è verificata in Studio e consegnata sul link privato. Il collaudo manuale ha prodotto 0, 1, 0, 1, 0 con Decrementa, Incrementa, Decrementa, Incrementa e Azzera.
- Cloudflare Access mostra il criterio dedicato ai tre tester sull'applicazione Aivexus Production. Nessuna email inviata.
- La #1246 rimane aperta. Il catalogo NVIDIA documenta accesso gratuito per prototipazione. Serve evidenza dell'account per i job completi e per l'assenza di fatturazione automatica.

## Fasi 13.3–13.5 — Flusso in bozza

Dal dettaglio di un progetto Stampa 3D il pannello Web apre STL ASCII locali e le revisioni private del progetto. Un job CAD riceve cinque misure, usa OpenSCAD, conserva SCAD e STL con SHA-256 e rende disponibile l'anteprima dopo l'importazione del risultato. La selezione della revisione attiva è persistente. Il primo comando testuale opera sulle dimensioni della revisione scelta, con sintassi italiana limitata.

La migrazione 013 archivia le revisioni e la selezione. La 014 registra l'invio al runner e vincola il risultato al ticket. Per il collaudo privato occorrono entrambe le migrazioni, una versione di main che contenga il workflow CAD, le chiavi già usate dal runner Web e il flag Pages `AIVEXUS_WEB_CAD_RUNNER_ENABLED=true`. La bozza può essere verificata in CI senza impostare il flag.

Il collaudo privato deve partire dal pannello del Cantiere, generare 80 × 60 × 30 mm, chiedere «Allarga la scatola di 10 mm», verificare la seconda versione, ripristinare la prima e riscaricare entrambi i formati. La validazione attuale controlla dimensioni e bordi chiusi con orientamento coerente. Restano profilo stampante, verifica in slicer e percorso da fotografia.

## Collaudo del rilevatore con fotografie reali

Il collaudo locale ha decodificato i JPEG di Wikimedia Commons e ridimensionato il lato lungo a 1000 pixel, come fa il pannello foto. Il rilevatore e il controllo della cavità sono le funzioni del modulo Web. Sistema di coordinate con origine in alto a sinistra.

| Fotografia | Contorno | Cavità |
| --- | --- | --- |
| [Small box, open](https://commons.wikimedia.org/wiki/File:Small_box,_open.jpg), Meathead Movers, CC BY-SA 2.0 | Rilevato, da (92, 61) a (921, 801) su 1000 × 846 px | Non determinata. La vista obliqua e le alette non corrispondono al modello richiesto dal rilevatore. |
| [Rectangular plastic food containers](https://commons.wikimedia.org/wiki/File:Rectangular_plastic_food_containers.JPG), BrokenSphere / Wikimedia Commons, CC BY-SA 2.5 | Non rilevato su 1000 × 719 px | Contenitori impilati, senza contorno unico accettato. |
| [Shimano Deore Rear Derailleur](https://commons.wikimedia.org/wiki/File:Shimano_Deore_Rear_Derailleur.JPG), Armchair, CC BY-SA 3.0 | Non rilevato su 906 × 1000 px | Pezzo meccanico complesso fuori dal percorso parametrico della scatola. |

I campioni non includono un riferimento metrico verificato sul piano dell'oggetto. Nessuna delle tre foto ha quindi prodotto una misura in millimetri o uno STL. Il test evidenzia la differenza tra rilevare una sagoma 2D e ricostruire la geometria. Per verificare le dimensioni di una scatola servono viste dello stesso oggetto con un riferimento metrico, inclusa una vista superiore utile per le pareti.
La ripetizione del collaudo con il filtro rettangolare ha escluso la scatola ripresa in obliquo dalle stime automatiche. La sagoma occupava circa il 59% del suo rettangolo esterno. Gli altri due campioni continuano a non produrre un contorno accettato.


## Ingresso da descrizione o da foto (23 dicembre 2026)

Nel menu Nuovo progetto → 3D le due voci **Da descrizione** e **Da foto** hanno lo stesso livello. Per la foto basta il titolo del progetto; misure e dettagli sono facoltativi. Le fotografie sono selezionate nello Studio, rimangono nel browser e non vengono registrate come allegati inesistenti. Il breve descrittivo conserva l'ingresso scelto alla riapertura. Il pilot specifico Galaxy Z Fold resta disponibile per richieste esplicitamente Fold, non per qualsiasi fotografia.

La selezione delle foto analizza le sagome locali e chiede le viste mancanti. Serve almeno una quota reale oppure una misura recuperata da metadati pubblici: il flusso non genera in scala arbitraria. Se non ci sono altre angolazioni, l'utente può confermare un titolo Getty o un codice pubblico e avviare esplicitamente la ricerca Wikimedia. Non trasmette foto personali, descrizione privata, token o credenziali ai siti di ricerca. L'altezza recuperata è indicata come metadato e resta modificabile.

Il riepilogo L × P × H distingue le misure stimate; la creazione STL parte soltanto con la conferma esplicita. Il volume da sagome resta un'approssimazione, non una fotogrammetria completa o un riconoscimento automatico universale dell'oggetto. Non inventare dettagli nascosti o identificazioni: in assenza di dati pubblici verificabili chiedere altre viste o una misura. La prova Chromium usa solo immagini sintetiche, verifica il blob STL effettivo e i bordi chiusi, e simula il catalogo pubblico (nessuna chiamata a provider o caricamento di immagini private).



## Confronto tecnico Meshy e prossimo collaudo (24 dicembre 2026)

Studio 3D dispone già di un ingresso da descrizione e foto, conferma delle
misure, ricostruzione approssimata da sagome di più viste, STL, anteprima,
copia scalata per il piano, controllo FDM per scatole e collaudo OpenSCAD /
PrusaSlicer. Non equivale ancora alla generazione generativa libera di
Meshy, né alla ricostruzione fedele dei dettagli nascosti.

Fonti ufficiali consultate:
[Text to 3D](https://docs.meshy.ai/en/api/v2/text-to-3d),
[Multi-Image to 3D](https://docs.meshy.ai/en/api/v2/multi-image-to-3d),
[Remesh](https://docs.meshy.ai/en/api/v2/remesh),
[printability analysis/repair](https://help.meshy.ai/en/articles/15813389-how-to-check-and-fix-your-model-s-printability).
Sono documentati generazione, ingresso multi-vista, scala, rimodellazione,
formati stampa STL/3MF e analisi/repair; non sono una licenza sul motore
generativo proprietario. Nessuna chiamata API o immagine dell'utente è stata
trasmessa a Meshy.

### Codice pubblico realmente disponibile e riutilizzabile

- [Meshy CLI, commit edc98f1e, licenza MIT Meshy LLC](https://github.com/meshy-dev/meshy-cli/blob/edc98f1ed8291c3d9e96b3c6b46abe95ace02a6a/LICENSE):
  [lettura STL locale](https://github.com/meshy-dev/meshy-cli/blob/edc98f1ed8291c3d9e96b3c6b46abe95ace02a6a/internal/inspect/stl.go)
  verifica struttura binaria/ASCII, coordinate finite, numero di facce e
  ingombri, senza inferenza; [preparazione OBJ locale](https://github.com/meshy-dev/meshy-cli/blob/edc98f1ed8291c3d9e96b3c6b46abe95ace02a6a/internal/objprint/objprint.go)
  ruota Y-up in Z-up, centra, scala e appoggia senza sovrascrivere per default.
  Questi sono candidati reali a un futuro port per importazione OBJ/STL.
  Non è stato importato codice Go: ripetere scala/ingombro/binario già
  presenti in JavaScript o aggiungere un runtime Go non risolve il difetto
  identificato. Qualunque successivo port o incorporazione sostanziale
  conserverà il copyright e il testo MIT originali. La funzione locale non
  contiene la riparazione topologica o il motore generativo.
- [Meshybench, commit 5cce3709](https://github.com/meshy-dev/meshybench/tree/5cce3709d7634a6eea7956e6ecfc025513595a5e),
  [licenza radice](https://github.com/meshy-dev/meshybench/blob/5cce3709d7634a6eea7956e6ecfc025513595a5e/LICENSE):
  MIT per il codice, con eccezioni esplicite per gli asset di esempio.
  Possibile riuso futuro della metodologia di allineamento geometrico su
  modelli di riferimento neutri realizzati in proprio; nessun asset importato.
- [Meshy 3D Agent](https://github.com/meshy-dev/meshy-3d-agent) contiene
  istruzioni per CLI e API, non il motore. Non è stato installato o avviato.
  La generazione via CLI richiede un piano a pagamento; la documentazione
  descrive anche operazioni locali. Non attivare alcuna dipendenza cloud a
  pagamento come conseguenza di questo audit.

### Miglioria circoscritta: analisi locale del volume da foto

Un volume numerico positivo non dimostra che una superficie sia chiusa:
  eliminare la faccia a terra di un tetraedro lascia invariato l'integrale
  usato dal report precedente. Il pannello FDM ora misura sui **medesimi byte
  STL scaricabili** il numero di triangoli, bordi aperti, bordi con oltre due
  incidenze, orientamento incoerente e facce degeneri. Le coordinate float32
  sono confrontate esattamente; nessuna saldatura o riparazione silenziosa.
  Il report, scritto per il toolkit JS esistente, riprende la separazione
  concettuale Meshy fra fatti misurati e idoneità, non codice proprietario o
  direttamente copiato. Il file originale resta disponibile e i controlli di
  dimensione e appoggio restano separati. Se ci sono problemi non viene
  presentato il volume come affidabile. I risultati sono memorizzati per
  singolo buffer originale per evitare di ripetere il conteggio ad ogni
  modifica del profilo stampa.

Il controllo **non certifica la stampabilità**: spessore minimo reale,
  non-manifold ai vertici, autointersezioni, orientamento globale e stabilità
  nel materiale scelto non sono determinati. Nessun repair/remesh automatico;
  una riparazione futura dovrà mostrare le differenze, conservare l'originale
  e ripetere controllo e slicer. Per 3MF serviranno verifica delle unità,
  struttura del pacchetto e collaudo con almeno uno slicer reale; il
  formato non è ancora implementato qui.

Collaudo proposto nel percorso già esistente: tetraedro chiuso, con faccia
mancante ma volume positivo, incidenza tripla, winding incoerente, triangolo
degenere, file troncato/non finito. La prova Chromium da due foto sintetiche
verifica STL, dimensioni, report e nessun invio esterno. Per il successivo
benchmark di ricostruzione usare forme neutre con misure note e fotografie
autorizzate: confronto errore dimensionale, distanza superficie bidirezionale,
bordi chiusi, numero componenti e taglio slicer finale. Non dichiarare una
migliore accuratezza di Meshy senza modello riferimento e stessa scala.
