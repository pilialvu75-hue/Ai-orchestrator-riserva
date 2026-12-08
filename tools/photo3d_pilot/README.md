# AIVEXUS Foto → 3D · prototipo locale
Non è il sito pubblico AIVEXUS Web. Questo servizio si avvia solo su 127.0.0.1.
Non pubblicare questo server di sviluppo su Internet. Non invia le foto a servizi esterni.

## Avvio in Linux (Python 3.12)
1. Crea un ambiente virtuale e installa le dipendenze in requirements.txt; PyTorch CPU
   si installa separatamente con
   `python -m pip install torch==2.6.0 --index-url https://download.pytorch.org/whl/cpu`.
2. Metti i file del motore nella cartella runtime. Controlla tutti gli SHA-256
   con `(cd runtime && sha256sum -c ../models.sha256)` prima dell'uso.
   Estrai code.tgz in runtime/code (rimuovi il primo livello, con tar --strip-components=1).
   I file del motore non sono inclusi nello ZIP: il checkpoint pesa circa 1,68 GB.
3. Esegui `python pilot_web.py` e apri http://127.0.0.1:8787/.
4. Carica una foto JPEG, PNG o WebP fino a 12 MB. Se conosci l'altezza del soggetto,
   inseriscila in millimetri. Attendi, ruota il modello e scarica STL o GLB.
   I risultati sono temporanei: scaricali prima di chiudere il servizio.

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
