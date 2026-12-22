# AIVEXUS Foto → 3D · prototipo locale
Non è il sito pubblico AIVEXUS Web. Questo servizio si avvia solo su 127.0.0.1.
Non pubblicare questo server di sviluppo su Internet. Non invia le foto a servizi esterni.

## Avvio in Linux (Python 3.12)
1. Crea un ambiente virtuale e installa le dipendenze in requirements.txt; PyTorch CPU
   si installa separatamente con
   `python -m pip install torch==2.6.0 --index-url https://download.pytorch.org/whl/cpu`.
2. Esegui `python fetch_runtime.py`. Scarica e verifica i file pubblici
   del motore una sola volta. I file non sono inclusi nello ZIP:
   il checkpoint pesa circa 1,68 GB. La generazione non richiede rete.
3. Esegui `python pilot_web.py` e apri http://127.0.0.1:8787/.
4. Scegli una foto JPEG, PNG, WebP o HEIC fino a 12 MB, oppure scattala
   direttamente dal telefono quando il browser supporta la fotocamera e può
   raggiungere un futuro deployment privato. Se conosci l'altezza del soggetto,
   inseriscila in millimetri. La barra mostra i quattro passaggi effettivi,
   non un tempo inventato. Ruota il modello e scarica STL, GLB o entrambi
   nello ZIP. Lo ZIP non include la foto. I risultati sono temporanei:
   scaricali prima di chiudere il servizio.

Se è dato un valore, lo STL è scalato a quell’altezza in unità normalmente lette
come millimetri dagli slicer; il formato STL non ne dichiara l’unità. Senza misura
lo STL ha scala arbitraria. Da una singola foto il retro e lo spessore sono
stimati, non misurati. Controlla lo scontorno, la forma e i supporti. Non
sostituisce un CAD quotato o la misurazione di un pezzo tecnico.

## Runtime e attribuzioni
- TripoSR (Stability AI e Tripo AI, MIT), sorgente `107cefdc`:
  https://codeload.github.com/VAST-AI-Research/TripoSR/tar.gz/107cefdc
- Checkpoint e configurazione del modello:
  https://huggingface.co/stabilityai/TripoSR/tree/5b521936
- Il file dino.json è la configurazione usata da TripoSR. Non caricare altri pesi:
  https://huggingface.co/facebook/dino-vitb16/resolve/main/config.json
- U2NETP: https://github.com/danielgatis/rembg/releases/download/v0.0.0/u2netp.onnx
- Foto di esempio captured.jpeg: repository TripoSR, cartella examples.

Decoder HEIC: https://github.com/bigcat88/pillow_heif

## Collaudo ripetibile su foto pubbliche

```bash
python benchmark_photo.py --fetch-public /tmp/aivexus-foto3d-input
python benchmark_photo.py --jobs 2 /tmp/aivexus-foto3d-input /tmp/aivexus-foto3d-results
python compare_benchmark.py /tmp/aivexus-foto3d-input /tmp/aivexus-foto3d-results
python test_input_quality.py
```

Solo il primo comando usa la rete. Le 8 foto pubbliche vengono verificate per
SHA-256 e sono usate esclusivamente come dati di prova; nessun upload di immagini.
I file dei partecipanti non vanno inseriti nel banco di prova pubblico.
- Wikimedia Commons: [sedia Jeanneret](https://commons.wikimedia.org/wiki/File:Chair_by_Pierre_Jeanneret_(PJ-SI-06-A),_P!_Galerie.jpg),
  [sedia Eames](https://commons.wikimedia.org/wiki/File:Eames_Wood_Chair.jpg),
  [bicicletta](https://commons.wikimedia.org/wiki/File:Cykel.JPG),
  [papera](https://commons.wikimedia.org/wiki/File:Yellow_Rubber_Duck.jpg),
  [tazza fra oggetti](https://commons.wikimedia.org/wiki/File:White_Ceramic_Mug_Filled_With_Coffee_Beside_Coffee_Beans_(43087322071).jpg)
  (autori e licenze nelle schede delle immagini).
- [Controlli originali TripoSR](https://github.com/VAST-AI-Research/TripoSR/tree/107cefdc/examples):
  peluche, sedia di riferimento e teiera.

Il benchmark controlla gli STL, le dimensioni a 80 mm, i GLB e la chiusura
della superficie. La scheda con foto, scontorno e quattro viste è per revisione
visiva: verificare sagoma, parti sottili e presenza di pezzi dello sfondo.
Un export valido **non** è un pass visivo o una prova di stampa. Non usare una
bozza da singola foto come ricostruzione metrica né per parti funzionali.

### Esito di riferimento con la pipeline a risoluzione 96

8/8 hanno esportato STL a 80 mm e GLB con topologia chiusa secondo il motore.
Revisione in quattro viste: 4/8 utilizzabili come **bozze visive** (non come
repliche o modelli validati per la stampa).

| Caso | Revisione visiva |
| --- | --- |
| Papera e peluche | Sagoma complessiva riconoscibile (2/2). |
| Sedia di riferimento | Schienale e gambe presenti; posizione delle gambe posteriori stimata. |
| Teiera di riferimento | Manico e beccuccio presenti; finitura approssimata. |
| Sedia Jeanneret | Rimane soprattutto la seduta; struttura a tondino persa. |
| Sedia Eames | Seduta e schienale, gambe in gran parte mancanti. |
| Bicicletta | Ruote e parti del telaio deformate; aperture perse. |
| Tazza fra altri oggetti | Lo scontorno sceglie un soggetto diverso dalla tazza. |

Il controllo del ritaglio aiuta con le bande ai bordi e la verifica visiva
prima dell’esportazione evita di confondere un file valido con una
ricostruzione verificata. Non corregge la perdita dei dettagli sottili:
non abilitare l’anteprima riservata per la sedia reale se il nuovo motore
non conserva gambe, seduta, schienale e spazi aperti da più angoli.
