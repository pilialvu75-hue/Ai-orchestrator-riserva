# Dal foglio di riferimento alla mesh (laboratorio)

Percorso AIVEXUS originale, offline. Riusa la libreria **OpenCV 4.12**
([Apache-2.0](https://github.com/opencv/opencv/blob/4.12.0/LICENSE)) per
riconoscere una griglia ChArUco e correggere la distorsione. Il calcolo
della mesh riusa il nostro Fit multivista e le librerie già del prototipo.
Le idee della ripresa guidata e del controllo di copertura vengono da
comportamenti documentati, non dai sorgenti GPL di Photogram3D o da app chiuse.
AliceVision/Meshroom resta un candidato separato, non una dipendenza nascosta.

1. Prepara una singola lente calibrata, alla risoluzione di acquisizione.
   Fissa il foglio e l’oggetto; non spostarli tra gli scatti. Deve rimanere
   visibile una porzione sufficiente della griglia da ogni angolo.
2. Scatta 12–40 JPG/PNG intorno all’oggetto con sovrapposizione. Per questa
   versione di laboratorio prepara anche le rispettive sagome binarie PNG:
   bianco per l'oggetto, nero per tutto il resto, senza foglio o supporto.
   Mantieni nome base e geometria dei pixel della foto originale.
3. Il foglio definisce x verso destra, y verso il bordo alto della stampa,
   z verso l'alto. Fornisci un volume che contenga la sagoma in millimetri.
   Le dimensioni del riferimento devono corrispondere al foglio reale.

```bash
# Ambiente isolato; questo percorso usa NumPy 2, l'esperimento TripoSR no.
python -m pip install -r requirements-reference-scan.txt
OPENBLAS_NUM_THREADS=2 python test_reference_session.py
OPENBLAS_NUM_THREADS=2 python scan_reference_session.py foto maschere calibrazione.yml output \
  --limiti 36 -204 -12 164 -76 151 --colonne 9 --righe 11
```

I limiti qui sopra sono soltanto quelli della sedia di test. Non riusarli per
un oggetto diverso. Scansione rifiutata se il riferimento non è leggibile,
la sagoma è tagliata o la copertura è insufficiente. Foto e maschere restano
locali: la directory finale contiene soltanto STL, GLB e metadati.
L'STL mantiene coordinate in millimetri stimate dal foglio, il GLB usa metri;
nessuna stima garantisce tolleranze di produzione.

Provato end-to-end con 24 viste sintetiche della sedia, distorsione simulata,
quattro gambe separate a metà altezza delle gambe, mesh chiusa, scala tra
STL e GLB verificata e rifiuto della foto senza riferimento. Il modulo OpenCV
è provato anche su due foto pubbliche reali con calibrazione del produttore;
queste due foto non costituiscono una scansione multivista. Restano da validare
l'acquisizione su S24 e l'isolamento automatico delle sagome prima del rilascio Web.
