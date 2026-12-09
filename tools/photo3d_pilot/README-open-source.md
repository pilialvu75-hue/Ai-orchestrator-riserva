# Codice riutilizzabile per la scansione 3D

- [Meshroom](https://github.com/alicevision/Meshroom) / [AliceVision](https://github.com/alicevision/AliceVision):
  prima scelta come motore multivista esterno. I sorgenti della pipeline sono
  disponibili, con fasi di posa, profondità e ricostruzione separate. Meshroom
  dichiara MPL-2.0; verificare anche la licenza dei componenti effettivamente
  distribuiti. La [documentazione hardware](https://meshroom-manual.readthedocs.io/en/latest/first-steps/install/requirements.html)
  distingue MVS accelerata su NVIDIA e Draft Meshing su CPU. Nessun test della
  pipeline completa su ASUS in questa fase.
- [Photogram3D](https://github.com/iuriikruglov/photogram3d): add-on Blender con
  sorgente, utile come confronto per flusso foto/video, ritaglio e scala.
  `pipeline.py` e `solve_check.py` sono riferimenti di architettura, non
  importati nel sito: add-on GPL, OpenMVS AGPL. L’[interfaccia COLMAP di OpenMVS](https://github.com/cdcseacave/openMVS/blob/develop/docs/pipelines.md)
  è una via di confronto separata da valutare prima di un servizio ospitato.
- [OpenScanCloud](https://github.com/OpenScan-org/OpenScanCloud): esempio di
  uploader, non un motore indipendente verificato in questo repository.
  Il suo flusso documentato trasferisce i file fuori dal dispositivo:
  non usarlo con le foto private di AIVEXUS.
- [OpenCV ChArUco](https://docs.opencv.org/4.12.0/d9/df5/classcv_1_1aruco_1_1CharucoDetector.html):
  ingrediente per ottenere la posizione della camera da un foglio di
  riferimento, quando l’oggetto non è abbastanza ricco di dettagli. Il
  [sorgente OpenCV 4.12](https://github.com/opencv/opencv/blob/4.12.0/LICENSE)
  è Apache-2.0. Il modulo non decide quali parti sono l’oggetto e non genera mesh.

## Verifica riproducibile del riferimento

In un ambiente separato (questa versione di OpenCV richiede NumPy 2):

```bash
python -m pip install -r requirements-charuco.txt
python test_charuco_pose.py
python check_charuco_pose.py foto.jpg calibrazione.yml
```

Serve la calibrazione della stessa lente e risoluzione e la misura reale
del foglio. Su due [immagini reali pubblicate da OpenCV](https://github.com/opencv/opencv/tree/4.12.0/doc/tutorials/objdetect/charuco_detection/images)
e con la [calibrazione del tutorial](https://github.com/opencv/opencv/blob/4.12.0/samples/cpp/tutorial_code/objectDetection/tutorial_camera_charuco.yml),
passano 24/24 angoli a 0,209 px e, con occlusione parziale, 16/16 a 0,172 px
(errore RMS di riproiezione, non precisione della mesh). Un test sintetico
verifica la posa nota; un’immagine senza foglio viene respinta.

Il passo seguente è stimare le pose di una serie acquisita con un telefono,
correggere la distorsione di foto e maschere nello stesso sistema di coordinate,
poi passare le viste valide al laboratorio multivista. Non attivare il sito
sulla base di questi due soli scatti.
