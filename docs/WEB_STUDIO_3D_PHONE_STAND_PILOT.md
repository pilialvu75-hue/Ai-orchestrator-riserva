# Studio 3D: supporto per Galaxy Z Fold, primo collaudo
Questo blocco è un prototipo interno, non una nuova pagina o un nuovo servizio.
Riprende il runner OpenSCAD, la verifica delle maglie chiuse e il lettore STL dello
Studio 3D. Per la progettazione parametrica, il [supporto di DrLex](https://github.com/DrLex0/print3d-customizable-smartphone-holder/blob/master/SmartPhoneHolder.scad)
è un riferimento per larghezza, spessore e verifica dell'incastro; il codice
del modello qui è originale e non incorpora quel file. [Zoo](https://zoo.dev/docs/faq)
è un riferimento per il flusso conversazionale con parametri modificabili, non
una dipendenza o un servizio chiamato da AIVEXUS.

Prova: «Crea un supporto per un telefono Samsung Z Fold». Chiedere modello,
aperto/chiuso ed eventuale cover soltanto se mancanti. Il piccolo catalogo di
collaudo contiene Fold6 e Fold7, nelle due configurazioni, da [Samsung UK](https://www.samsung.com/uk/support/mobile-devices/galaxy-z-fold7-vs-galaxy-z-fold6-comparison/).
Non richiedere misure già note. Se il testo propone, ad esempio, «Z Fold6 o Z
Fold7», mostra i due modelli nel menu e usa quello scelto senza chiedere di
riscrivere il testo. Un modello diverso non sostituisce una scelta esplicita. Con una cover, misurare larghezza e spessore
effettivi nella zona d'appoggio; non applicare una correzione inventata.

I test eseguono OpenSCAD, controllano ingombro, geometria della sede e bordi chiusi.
La quota di gioco è una scelta del prototipo, separata dai dati Samsung. Non
equivale a una verifica di calzata reale, stabilità o resistenza. Il prototipo
accetta formulazioni circoscritte e non è un modellatore generale.

Una funzione nel percorso CAD esistente offre la risoluzione delle misure al
solo proprietario se `AIVEXUS_WEB_CAD_PHONE_STAND_PILOT=true`, senza invocare
il runner o consumare quote di generazione. Dal numero di modello esatto individua la scheda Samsung Mobile Press, anche
se il dispositivo non è nel catalogo locale. Non invia la richiesta
dell’utente, cookie o dati del progetto. Legge solo schede ufficiali con
titolo coerente e rifiuta quote discordanti. Per Fold6/Fold7 usa anche il
confronto Samsung come seconda fonte se la scheda non si legge. Distingue `live`, `verified_cache` (fino a 15 minuti) e `reference_catalog`
(se il sito non risponde o cambia struttura). Senza equivalenti verificati chiede solo larghezza e spessore nella zona di appoggio, del telefono o della cover a seconda della configurazione. Chiede solo le quote mancanti e le marca come misurate dall’utente, non come dati Samsung. Non è un motore di ricerca Web generico.

## Anteprima privata in Studio CAD

Con `AIVEXUS_WEB_CAD_PHONE_STAND_PILOT=true`, il proprietario trova il modulo in
Studio, distinto da foto e scatola. La frase salvata viene ripresa nella
scheda. Si chiedono soltanto i dati mancanti, e l’anteprima mostra ingombro,
gioco e provenienza prima di scaricare l’STL. L’anteprima e lo STL usano lo
stesso modello parametrico e il visualizzatore già presente; il confronto
con il percorso OpenSCAD resta nel collaudo. Non serve inviare processi al
runner o caricare immagini. Per ora il supporto non entra nello storico delle
revisioni CAD. Il flag va mantenuto spento fuori dal collaudo privato.

## Prova del pacchetto da distribuire

La build Web e il flusso di distribuzione privata ripetono lo stesso test di
Studio in Chromium sulle risorse già compilate in `build/web`, prima di
toccare D1 o caricare il sito. Il controllo verifica che l'HTML invochi il
modulo CAD, che il pacchetto Flutter contenga il collegamento al progetto e
che il modulo si apra, chieda solo i dati mancanti e produca l'STL anche dopo
una scelta esplicita di modello. Il trasporto è simulato in locale: non
richiede credenziali e non vale come accesso Cloudflare o prova sul sito.
Il controllo HTTP proprietario resta separato; nessun flag o accesso cambia.

Per aggiornare il sito protetto senza mutare il DB, avviare `deploy_private`
con la conferma `DEPLOY_PRIVATE_CANTIERE` e, per il collaudo Fold, selezionare
`require_fold_owner_pilot`. Il flusso legge le impostazioni Pages già
esistenti e blocca l'upload se non può verificare il flag Fold in produzione;
non imposta il flag e non stampa i valori letti. Il deploy manuale non
eredita la migrazione 017 dalla richiesta GitOps storica. Restano obbligatori
il controllo di sola lettura dello schema D1 esistente e i confini Access.
