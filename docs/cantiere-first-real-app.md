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
