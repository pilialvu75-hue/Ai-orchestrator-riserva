# Sagome guidate Foto → 3D (laboratorio)

`foreground_masks.py` accetta una foto RGB e un rettangolo del soggetto
`[x0,y0,x1,y1]` in pixel. Isola un ritaglio con contesto, usa MobileSAM
su CPU, quindi rimette la sagoma binaria sul reticolo originale. Respinge
rettangoli fuori campo, risultati troppo piccoli o troppo estesi e punteggi
bassi. Il punteggio del modello non prova che gambe o manici siano presenti.
È un modulo di laboratorio, non una funzione pubblicata nel browser, e non
sceglie da solo quale sedia l'utente intende.

- [MobileSAM](https://github.com/ChaoningZhang/MobileSAM) e
  [esportazione ONNX usata](https://huggingface.co/moonbox-dev/MobileSAM-ONNX/tree/b9c04f7aa9855152521728def8ac956f8746ed03/fp16)
  dichiarano Apache-2.0. I due modelli non sono nel codice AIVEXUS. Il
  modulo controlla SHA-256 prima di caricare. Le foto non sono inviate
  al fornitore dei modelli.
- [Objectron](https://github.com/google-research-datasets/Objectron)
  fornisce video di oggetti e annotazioni posa/riquadro. Solo esperimento
  locale con i dati indicizzati; nessun video o fotogramma distribuito.
  I rettangoli di questa prova provengono dalle annotazioni del dataset,
  non da un algoritmo che stima automaticamente il soggetto.
- Test di contratto: `python test_foreground_masks.py` in un ambiente con
  OpenCV headless, NumPy, Pillow e onnxruntime. Per provare l'inferenza vera,
  ottenere encoder.onnx e decoder.onnx dall'esportazione pinnata sopra.

## Esito delle acquisizioni pubbliche

Gli ID `chair/batch-1/0` e `cup/batch-1/0` coprono solo una parte del giro:
9 viste per ciascuno dopo avere eliminato i quasi duplicati. U2NETP tendeva
a scegliere il tavolino invece della sedia o a includere il cibo dietro la
tazza; il riquadro di MobileSAM ha isolato il soggetto giusto nei campioni
esaminati. Il motore multivista rifiuta entrambe le acquisizioni: copertura
angolare insufficiente, quindi nessuna STL.

`chair/batch-1/26` offre 24 direzioni quasi su tutto il giro (vuoto
angolare massimo ~16°). Ombre e gambe sottili provocano sagome incoerenti
in alcune viste. Il motore non deve abbassare il controllo per fabbricare
una superficie chiusa. Per il rilascio, verificare sia le quattro gambe sia
il flusso di selezione/scatto dal telefono, su un’anteprima riservata.

Nello stesso giro, il controllo conservativo con ritaglio ha tenuto 14 sagome
su 24; le viste rimaste lasciano circa 105° senza copertura. Quindi la serie
viene rifiutata. Il baseline e MobileSAM senza ritaglio hanno generato più
sagome, ma la loro intersezione non dava una forma 3D coerente.
