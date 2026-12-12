# Foto → 3D: laboratorio a più viste

Questo ramo aggiunge un percorso locale sperimentale, **non** una funzione
attiva su AIVEXUS Web. Il prototipo da una foto resta una bozza generativa.
Il nuovo percorso usa l'intersezione delle sagome viste dalle diverse camere,
senza inventare geometria dove le sagome la escludono; non misura le
concavità che nessuna silhouette mostra e non è una scansione metrica.

## Decisioni derivate dal confronto

- [Polycam Object Mode](https://learn.poly.cam/hc/en-us/articles/27425185907348-How-to-Use-Object-Mode):
  separare la bozza da foto singola dalla scansione solida, girare intorno
  all’oggetto con sovrapposizione, non tagliare le parti sottili.
- [RealityScan: revisione](https://dev.epicgames.com/documentation/en-us/realityscan-mobile/RealityScan-Review-Scan)
  e [ripresa](https://dev.epicgames.com/documentation/en-us/realityscan-mobile/Photogrammetry-Camera-Movement):
  verificare la copertura prima di generare. Nel laboratorio la distribuzione
  delle camere è verificata; un semicerchio o poche viste non genera un file.
  Nel futuro flusso mobile mostrare gli angoli mancanti sulla base delle pose
  effettivamente registrate, non sulla base di quante foto sono state caricate.
- [KIRI Engine: casi in cui Photo Scan fallisce](https://www.kiriengine.app/faq/common-photo-scan-failure-reasons):
  un oggetto lucido, uniforme o trasparente offre meno punti riconoscibili.
  Niente fallback silenzioso: una serie non utilizzabile deve richiedere
  scatti migliori o una selezione più pulita del soggetto.
- [COLMAP](https://colmap.github.io/tutorial) è una base open source per stimare
  le pose da normali foto sovrapposte. Il comando separato
  `check_capture.py` stima pose su CPU e segnala foto duplicate o insufficienti.
  Nel percorso mesh invece le pose e i limiti sono ancora **forniti**: non
  abilitare l’upload a più viste finché pose, selezione del volume e maschere
  non funzionano insieme su normali immagini da telefono.

## Prove ripetibili

Installare le dipendenze del pilota (numpy, Pillow, scikit-image, scipy e trimesh).
Per questa variante non serve scaricare il modello TripoSR né installare Torch.

```bash
OPENBLAS_NUM_THREADS=2 python test_multiview.py
# Scaricare i due archivi ufficiali, non ridistribuiti nel repository:
# https://vision.middlebury.edu/mview/data/data/dinoSparseRing.zip
# https://vision.middlebury.edu/mview/data/data/templeSparseRing.zip
OPENBLAS_NUM_THREADS=2 python benchmark_multiview.py dino dinoSparseRing.zip dino-run
OPENBLAS_NUM_THREADS=2 python benchmark_multiview.py temple templeSparseRing.zip temple-run
```

[Middlebury Multi-View Stereo Evaluation](https://vision.middlebury.edu/mview/data/):
i due casi usano esclusivamente le 16 immagini, le calibrazioni e i limiti
pubblicati per il rispettivo SparseRing. Nessun modello di riferimento e
nessuna immagine di altri gruppi sono usati per ricostruire o stimare qualità.

- La sedia sintetica conserva quattro gambe, misurate con una sezione
  orizzontale, e un modello unico e chiuso. Mezzo giro (195° scoperti)
  non produce STL: il messaggio indica le viste calibrate 12 e 1 e suggerisce
  uno scatto a metà dell’arco scoperto. La numerazione si riferisce all’ordine
  delle viste nel file di calibrazione, non al loro ordine angolare.
- Gli export indicano `stato: bozza_da_verificare` e
  `prontezza_stampa: non_verificata`. La chiusura della mesh non prova
  che tutte le gambe, i manici o gli spazi vuoti siano stati ricostruiti.
- Il dinosauro fotografato esporta una mesh chiusa da 16 viste. Gli 80 mm sono
  un controllo dell’esportazione, non una misura del dinosauro. Non è stato
  confrontato con la scansione laser originale.
  Riesecuzione locale: 16 foto, 8 settori coperti, 24,04° di vuoto massimo;
  STL chiuso da 89.278 triangoli, classificato come bozza. Le prime 4 viste
  lasciano circa 290° scoperti e vengono rifiutate (suggerimento tra 4 e 1).
- Il tempio viene rifiutato: il ritaglio da sfondo nero include la base della
  scena. La CLI non chiude artificialmente il volume ai bordi.
- Nessun collaudo con foto normali del Galaxy o stampa fisica. Il sito resta
  invariato. Il prossimo gate è una serie di foto da telefono senza
  calibrazione fornita, prima di dare un collegamento a Roberto.

## Diagnosi delle pose, senza esportazione della mesh

```bash
python -m pip install -r requirements-multiview-pose.txt
OPENBLAS_NUM_THREADS=2 python check_capture.py /path/alle/foto
```

Dalla cartella legge 12–48 JPG o PNG, usa al massimo quattro thread per COLMAP
e non contatta servizi esterni. Conta le immagini che è riuscito a collocare,
ma non dà per buone la copertura né le maschere. Tutto il materiale di lavoro
di COLMAP viene rimosso alla conclusione. La resa migliore si verifica
separatamente ruotando l'oggetto e controllando gli elementi sottili.

Esito delle foto pubbliche senza leggere i file di calibrazione: tempio 13/16,
1.240 punti, errore medio 0,22 px; dinosauro opaco 3/16, rifiutato. Le
immagini duplicate esatte sono rifiutate prima di stimare le pose.
Il prossimo passo è provare acquisizioni più fitte, con riferimenti opachi e
stabili quando l'oggetto è uniforme, oltre a isolare la pedana dallo scontorno.
