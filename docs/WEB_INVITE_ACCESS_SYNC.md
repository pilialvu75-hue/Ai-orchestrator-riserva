# Sincronizzazione privata degli inviti AIVEXUS (candidato, non attiva)

Il caso osservato il 24/12: il proprietario aveva creato un invito valido in D1, ma la policy Cloudflare di produzione non includeva l'indirizzo, quindi il servizio OTP non inviava il codice. La correzione manuale della singola email è separata da questa modifica. Il codice non promette la consegna di un'email: problemi di filtro, indirizzo sbagliato o soppressione del mittente devono essere diagnosticati separatamente.

## Flusso proposto
- Continua a creare e revocare inviti tramite l'autenticazione owner esistente, senza credenziali Cloudflare nella UI o Pages runtime.
- GitHub Actions riconcilia la policy privata dedicata ai tester con gli inviti `pending` e `accepted` non scaduti del subject owner verificato. Revocati/scaduti vengono eliminati dalla lista. Il gate D1 esistente resta immediato per tutte le operazioni protette.
- Una singola policy riutilizzabile già esistente, esclusivamente associata all'app `aivexus.pages.dev`, è l'unico oggetto mutabile. L'owner resta autorizzato mediante una policy distinta verificata. Quando non ci sono tester attivi la policy gestita contiene solo l'owner già autorizzato, mai Everyone.
- All'avvio verifica database di produzione, host, app, policy owner, ID e nome policy tester, applicazioni associate e indirizzi preesistenti. Se un indirizzo corrente non risulta nella storia degli inviti owner (o non è l'owner), blocca ogni update; occorre una riconciliazione esplicita, senza rimuovere un legacy tester.
- L'update conserva tutte le altre impostazioni documentate dalla API; usa doppia lettura, concurrency, un solo PUT e verifica dell'effettivo readback. Non esiste un CAS documentato per questa API: se un invito cambia durante l'update, il gate D1 blocca subito gli accessi protetti e la prossima esecuzione ripara la lista. Non ripetere una scrittura incerta.
- La pianificazione proposta è ogni 15 minuti (GitHub può ritardare i run); non promettere OTP immediato. Il menu non indica "sincronizzato" fino a un successivo meccanismo di ricevuta. Nessun invio automatico email, nessun invito creato dal workflow, nessuna modifica alle quote.
- L'automazione resta disabilitata finché il proprietario non abilita esplicitamente la variabile repo `AIVEXUS_INVITE_SYNC_ENABLED=true`. Nessun job con credenziali viene eseguito da PR, fork o branch diverso da main. Il workflow manuale audit è di sola lettura.

## Attivazione controllata (da collaudare, non eseguita)
1. Verificare che gli attuali tester autorizzati corrispondano agli inviti nel D1 live; conservare eventuali legacy e non modificare l'owner. Determinare il subject reale del proprietario dal sistema esistente, senza pubblicare identificativi.
2. Creare un ambiente GitHub separato `web-invite-sync-production`, esclusivamente main, con i segreti dedicati elencati nel workflow. Consentire accesso D1 Read su questo account e una credenziale separata per Access: Policies Write + lettura app; non riusare i token di deploy, non concedere Zero Trust Write globale o API key master. Se Cloudflare non consente un perimetro di risorsa sufficientemente stretto, esplicitare la portata dell'account e chiedere conferma prima della creazione. Nessuna chiave nei log o nel repository.
3. Eseguire `audit` contro gli ID esatti: il risultato contiene solo conteggi, non email. Se il diff iniziale cambierebbe l'audience non già autorizzata, fermarsi e verificare. Testare con un nuovo invito controllato, scaduto, revocato, policy diversa, app estranea, accesso owner e mancata consegna.
4. Abilitare la variabile solo dopo audit e collaudo; verificare il primo run `apply` e la ricezione del codice da un tester reale. In caso di errore, disattivare la variabile; non alterare manualmente l'owner o le protezioni.

Fonti API ufficiali: [D1 query](https://developers.cloudflare.com/api/d1/methods/query/), [Access policy update](https://developers.cloudflare.com/api/zero-trust/access/policies/methods/update/), [uso policy](https://developers.cloudflare.com/api/zero-trust/access/policies/usage/methods/get/), [Access applicazione](https://developers.cloudflare.com/api/zero-trust/access/applications/methods/get/).

Test offline `node --test test/airlab/web_invite_access_sync.mjs`: fixture sintetiche, nessun traffico Cloudflare. Non prova disponibilità, compatibilità account o consegna email.
