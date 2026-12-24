# Primo collaudo reale del Cantiere: Registro spese offline

Obiettivo: vedere il Cantiere trasformare una richiesta di complessità media
in una vera applicazione su Samsung S24 (APK) e ASUS Windows
(installatore o pacchetto completo avviabile). Un file compilato da una
fixture CI o da una sessione esterna al Cantiere è solo un controllo tecnico,
non il pass di questo collaudo.

## Richiesta da inserire nel Cantiere

Crea Registro spese, un’app offline. Posso aggiungere, modificare ed eliminare
una spesa con importo, data, categoria e nota facoltativa. Mostrami la lista
filtrabile per mese e categoria, il totale del filtro e permettimi di
esportare le sole righe filtrate in CSV. Salva i dati in locale e mantienili
dopo riavvio e aggiornamento. Usa euro ma non collegarti a banche, account,
cloud o reti esterne. Genera un APK per Android e un pacchetto Windows
avviabile o installabile. Non richiedere un IDE esterno.

## Dati e verifiche ripetibili

1. Crea “Supermercato”, €12,30, 2 dicembre 2026, categoria Alimentari;
   “Trasporto”, €4,20, 2 dicembre 2026, Trasporti; “Altro”, €23,50,
   29 novembre 2026, Altro.
2. Il filtro dicembre mostra due voci, €16,50. Con categoria Alimentari
   mostra solo la relativa spesa, €12,30. Il CSV contiene solo l'intestazione
   e la riga filtrata; una nota con virgola e virgolette deve esportarsi integra.
3. Modifica Supermercato a €13,30: dicembre €17,50. Elimina Trasporto:
   dicembre una voce, €13,30. Rifiuta un importo non valido o mancante.
4. Chiudi completamente e riapri: il totale e le righe non cambiano.
5. Richiedi al Cantiere una piccola revisione (ordinamento per importo) e
   verifica che ricompili mantenendo i dati. Su Android verifica continuità
   del pacchetto e della firma; su Windows prova il risultato offline.

## Gate

Per dispositivo salvare commit/build, host, modo di generazione e
compilazione, ultimo passaggio riuscito, nome del pacchetto con SHA-256,
esito di installazione o avvio e delle verifiche. Progresso o ZIP di sorgenti
non valgono come app installabile. Non usare dati reali, token o repo pubblici
per il materiale del collaudo. Non dichiarare local/offline se la build
ha usato rete, o HYBRID senza prova di entrambi i percorsi.

## Rete facoltativa e costo del percorso

- **Online o HYBRID:** usare GitHub, moduli e ricerca quando fanno
  risparmiare tempo o memoria senza indebolire riservatezza e qualità.
  Annotare tempo totale inclusi attese/download/compilazione, e picco
  di RAM dove misurabile. Non dare per scontato che il remoto sia più rapido.
- **Senza rete:** dopo preparazione esplicita di modelli, compilatori e
  dipendenze, spegnere Wi-Fi e dati e partire da una nuova richiesta
  equivalente. Creare e installare il risultato, poi ripetere una modifica,
  ricompilare e riaprire i dati. Nessuna ricerca Internet, autorizzazione
  GitHub, compilazione remota o conferma di qualità dipendente dalla rete.
- **S24 e ASUS:** prove separate. Il compilatore desktop/CI non è prova di
  un compilatore Android sul telefono. Una build etichettata locale
  non è prova di assenza di rete: Gradle può ancora provare scaricamenti
  se le cache non sono state preparate.
- **Cache mancante o rete bloccata:** conservare il progetto e indicare
  il componente mancante o l'errore del repository. Non chiedere al modello
  di riscrivere il codice per un problema esterno e non azzerare il lavoro.

## Fixture CI sintetica

Il job Android prepara per impostazione predefinita il Registro spese:
dipendenza, registro, dialogo, schermata, avvio e test vengono applicati
come sei compiti sintetici separati tramite il gate di approvazione del
Cantiere, senza aumentare il limite del contesto di revisione. La verifica locale del
codice prova totali in centesimi, validazione, filtri, modifica ed eliminazione,
riapertura su disco e CSV. Lo scaffold conserva la propria identità; il CSV
viene copiato negli appunti, senza permessi di archiviazione condivisa. La sola
dipendenza aggiunta è path_provider, già usata e scaricata dal progetto host.
Impostare `CANTIERE_FIRST_APP_FIXTURE=counter` per mantenere la vecchia fixture
base durante un confronto del flusso. Il job, non la fixture, produce l'APK
con Build Lab. Nessuna di queste prove dimostra l'inferenza di un vero modello,
il funzionamento su Windows o un'installazione e un aggiornamento sul S24.

La verifica del CLI pubblicato di Craft Anything resta un job separato della
stessa CI, con il controllo di versione e digest prima dell'esecuzione.
Un problema dell'asset esterno non impedisce più la build della fixture.
Il job Android registra SHA-256 dell'APK e del certificato, verifica il launcher
e dichiara esplicitamente `device_installation_tested: false` e
`network_isolated: false`: la compilazione CI può scaricare dipendenze.

La fixture e le prove sintetiche provengono dal collaudo del 13 dicembre,
[run 49134166563 / job 151143973163](https://github.com/pilialvu75-hue/Ai-orchestrator-riserva/actions/runs/49134166563/job/151143973163)
della PR #1441; questa qualificazione ne recupera il percorso di test senza
abilitare alcun nuovo repository, provider remoto o permesso di pubblicazione.
Il pacchetto Windows e il collaudo fisico ASUS/S24 restano da verificare.
