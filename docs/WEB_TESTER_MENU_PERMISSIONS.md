# Profili tester: anteprima non attivata

- Il ruolo proprietario rimane invariato. Un invito non concede accesso Cloudflare e non promuove ad amministratore.
- Vista Gestione accessi: App e Game non selezionati; Stampa 3D, Immagini e Fumetti selezionati. È possibile cambiare la selezione prima di creare l'invito. Le funzioni non ancora qualificate rimangono inaccessibili anche se selezionate.
- Scadenza dell'invito in attesa 1–30 giorni; dopo accettazione con email/JWT Access verificati, gli inviti con profilo restano validi fino a revoca (scadenza server sentinella anno 9999). Ogni richiesta protetta verifica il vincolo al subject. I vecchi inviti non cambiano mask, durata o permessi.
- App e Game: nuovo profilo non è un cliente applicativo generico: i percorsi proposals e le risorse proprietario non vengono sbloccati. Il profilo prepara una selezione esplicita, non un'autorizzazione a cambiare la disponibilità o usare un provider.
- Immagini e CAD: stessi limiti personali esistenti (10/giorno) e tetti globali esistenti; ogni riserva usa l'effettivo menu autorizzato nel database. Nessun fallback a pagamento.
- Fumetti: prima di chiamare il provider, quote atomiche distinte (storie, immagini incluse ritratti e vignette), 10 tentativi/persona/giorno per categoria e limite globale configurabile 1–20 per categoria. Tentativi falliti contano nel tetto, richiesta ripetuta non ridispatcha. La vignetta deve appartenere a una storia valida completata dal medesimo subject nel giorno di quota (Parigi) e avere un indice valido; ritratti prima dello storyboard conservano una sola foto di riferimento. Dati del fumetto non memorizzati nella tabella quote, nessun accesso alle immagini altrui. Le storie e le immagini conservano i modelli gratuiti e i guardrail esistenti.
- Un proprietario può concedere/rimuovere separatamente Fumetti a un vecchio tester per invito accettato, senza alterarne la scadenza o il grant congiunto Immagini/3D. Nessun tester preesistente viene automaticamente modificato.

## Procedura operativa (non eseguita da questa PR)

1. Verificare codice, test CI, migrazione 020 su D1 isolato e backup; la migrazione è additiva e non modifica righe esistenti. Non ripubblicare versioni vecchie dopo attivazione: il ritorno deve mantenere il gate delle API per la scadenza sentinella oppure revocare esplicitamente i nuovi profili prima del rollback. Lasciare intatta la policy Cloudflare privata con consentiti nominali.
2. Approvare e applicare `scripts/web/sql/020_web_tester_menu_permissions.sql` alla base D1 corretta prima di attivare `AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED=true`. Flag assente/spento mantiene la UI e i percorsi legacy; i nuovi profili già creati sono negati lato backend nel candidato con flag spento.
3. Per Fumetti, verificare capacità gratuita aggregata **indipendentemente** e senza aggiungere spesa. Oltre ai flag gratuiti esistenti servono `AIVEXUS_WEB_TESTER_COMIC_ZERO_COST_VERIFIED=true`, `AIVEXUS_WEB_TESTER_COMIC_STORY_DAILY_GLOBAL_CAP` e `AIVEXUS_WEB_TESTER_COMIC_VISUAL_DAILY_GLOBAL_CAP` positivi e verificati. Non usare il valore 20 come indicazione di costo reale. In assenza di uno dei requisiti, il menu rimane non disponibile e le chiamate tester sono rifiutate.
4. Collaudare su account invitato test: adesione con email firmata, selezione menu, visibilità, tentativi diretti non autorizzati, cap/idempotenza, separazione storie/pannelli, revoca. Non usare produzione o provider a pagamento per il collaudo.
5. Con autorizzazione esplicita e capacità verificata, il proprietario usa il nuovo interruttore Fumetti per il singolo invito legacy di Valentin. Non cambiare automaticamente altri tester.

## Limiti

La PR non configura D1 o Cloudflare, non pubblica Pages, non imposta i flag, non genera davvero immagini. I menu futuri richiedono un nuovo gate specifico, un collaudo e un budget gratuito verificato; non ereditano privilegi raw-provider. La pagina tester dedicata mostra separatamente permesso e disponibilità. Il profilo è una bozza fino a verifica completa del checkout Flutter e CI.
