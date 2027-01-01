import { mountPhoneStandPilot } from './studio_3d_phone_stand.mjs';
import { reinforcePhotoStl, fitPhotoStl, checkOpenBoxFdm, inspectPhotoStlTopology } from './studio_3d_fdm.mjs';
import { mountStudioPhotoMeasurement } from './studio_3d_photo.mjs';
import { mountStudioStlPreview } from './studio_3d_preview.mjs';

// A single stored UTF-8 text file, with an ASCII name. Some browsers
// refuse direct .ini downloads. Keep the actual slicer filename inside ZIP.
export function supportArchive(mesh=null) {
  const name=new TextEncoder().encode('supporti-automatici.ini');
  const settings=[
      'support_material = 1',
      'support_material_auto = 1',
      'support_material_buildplate_only = 0',
      'support_material_threshold = 45',
      'support_material_interface_layers = 3',
      'perimeters = 3',
      'extra_perimeters = 1',
      'perimeter_generator = arachne'
    ].join('\n')+'\n';
  const data=new TextEncoder().encode(settings);
  const files=[{name,data}];
  if(mesh) files.push({name:new TextEncoder().encode('studio-3d.stl'),data:new Uint8Array(mesh)});
  // Store without compression: the worker already limits STL size to 15 MB.
  const bytes=new Uint8Array(files.reduce((n,f)=>n+76+2*f.name.length+f.data.length,22));
  const out=new DataView(bytes.buffer);
  let pos=0;
  function word(n) {out.setUint16(pos,n,true);pos+=2;}
  function long(n) {out.setUint32(pos,n,true);pos+=4;}
  function append(value) {bytes.set(value,pos);pos+=value.length;}
  function metadata(file) {
    word(20); word(0); word(0); word(0); word(33);
    long(file.crc); long(file.data.length); long(file.data.length); word(file.name.length); word(0);
  }
  for(const file of files) {
    let crc=0xffffffff;
    for(const byte of file.data) {
      crc^=byte;
      for(let i=0;i<8;i++) crc=(crc>>>1)^((crc&1)?0xedb88320:0);
    }
    file.crc=~crc;
    file.offset=pos;
    long(0x04034b50); metadata(file); append(file.name); append(file.data);
  }
  const directory=pos;
  for(const file of files) {
    long(0x02014b50); word(20); metadata(file);
    word(0); word(0); word(0); long(0); long(file.offset); append(file.name);
  }
  const length=pos-directory;
  long(0x06054b50); word(0); word(0); word(files.length); word(files.length);
  long(length); long(directory); word(0);
  return new Blob([bytes],{type:'application/zip'});
}

const french = Object.freeze({
  "Aggiungi viste mancanti": "Ajouter les vues manquantes",
  "Azzera foto locali": "Effacer les photos locales",
  "Foto locali selezionate: ": "Photos locales sélectionnées : ",
  "Foto locali rimosse.": "Photos locales supprimées.",
  "La stessa foto non può rappresentare due viste.": "Une même photo ne peut pas représenter deux vues.",

  "Modello originale: ": "Modèle original : ",
  "Copia con base (prima della scala): ": "Copie avec socle (avant redimensionnement) : ",
  "Volume non affidabile: il controllo dei bordi o delle facce ha rilevato problemi.": "Volume non fiable : le contrôle des arêtes ou des faces a détecté des problèmes.",
  "Controllo dei bordi superato": "Contrôle des arêtes réussi",
  "Problemi nei bordi o nelle facce": "Problèmes d’arêtes ou de faces",
  "triangoli": "triangles",
  "bordi aperti": "arêtes ouvertes",
  "bordi non-manifold": "arêtes non-manifold",
  "orientamento incoerente": "orientation incohérente",
  "facce degeneri": "faces dégénérées",
  "Il controllo dei bordi non certifica la stampabilità. Spessori minimi, vertici non-manifold e autointersezioni non verificati; controlla il file nello slicer.": "Le contrôle des arêtes ne certifie pas l’imprimabilité. Épaisseurs minimales, sommets non-manifold et auto-intersections non vérifiés ; inspectez le fichier dans le trancheur.",
  "Analisi geometrica non disponibile per questo STL. Il file originale resta disponibile.": "Analyse géométrique indisponible pour ce STL. Le fichier original reste disponible.",
  "Controllo dei bordi non verificato per questo STL; il risultato geometrico non prova la chiusura.": "Contrôle des arêtes non vérifié pour ce STL ; le résultat géométrique ne prouve pas sa fermeture.",
  "Volume non verificato: controllo dei bordi indisponibile.": "Volume non vérifié : contrôle des arêtes indisponible.",
  "Controllo dei bordi non verificato per la copia con base.": "Contrôle des arêtes non vérifié pour la copie avec socle.",
  "Analisi della copia con base non disponibile.": "Analyse de la copie avec socle indisponible.",
  "Generazione STL in corso…": "Génération STL en cours…",
  "Analizza / cerca viste pubbliche": "Analyser / chercher des vues publiques",
  "Genera STL dopo la conferma": "Générer le STL après confirmation",
  "Ordine delle foto senza nome: fronte, lato, retro, destra, alto. Puoi indicare la vista nei nomi dei file. Prima analizzo le foto, poi aggiungi almeno una misura reale e conferma la generazione.": "Ordre des photos sans nom : face, côté, arrière, droite, dessus. Vous pouvez indiquer la vue dans les noms. Les photos sont d’abord analysées ; ajoutez au moins une dimension réelle et confirmez la génération.",
  "Misure modificate. Ripeti l’analisi.": "Dimensions modifiées. Relancez l’analyse.",
  "Dati pubblici modificati. Ripeti l’analisi.": "Données publiques modifiées. Relancez l’analyse.",
  "Se non hai altre angolazioni, indica un titolo o codice pubblico e scegli la ricerca delle viste.": "Si vous n’avez pas d’autres vues, indiquez un titre ou un numéro public et lancez la recherche.",
  "Inserisci almeno una misura reale prima di generare STL.": "Indiquez au moins une dimension réelle avant de générer le STL.",
  "Controlla le quote e conferma la generazione STL.": "Vérifiez les dimensions et confirmez la génération STL.",
  "Quote proposte (L × P × H): ": "Dimensions proposées (L × P × H) : ",
  "Le quote mancanti sono stimate. Verifica dettagli, appoggio e supporti.": "Les dimensions manquantes sont estimées. Vérifiez les détails, l’appui et les supports.",
  "Controlla titolo e codice pubblici e scegli la ricerca delle viste.": "Vérifiez le titre et le numéro publics, puis lancez la recherche des vues.",
  "Carica una foto per la nuova angolazione selezionata.": "Chargez une photo prise sous le nouvel angle sélectionné.",
  "punti. Segna il contorno esterno in ordine.": "points. Tracez le contour extérieur dans l’ordre.",
  "Segna il primo estremo del riferimento.": "Marquez la première extrémité de la référence.",
  "Segna il secondo estremo del riferimento.": "Marquez la deuxième extrémité de la référence.",
  "Segna il primo estremo dell’oggetto.": "Marquez la première extrémité de l’objet.",
  "Segna il secondo estremo dell’oggetto.": "Marquez la deuxième extrémité de l’objet.",
  "Controlla i due segmenti e la misura di riferimento.": "Vérifiez les deux segments et la dimension de référence.",
  "Stima sul piano della foto: ": "Mesure estimée dans le plan de la photo : ",
  "Verifica prima di usare la misura.": "Vérifiez la mesure avant de l’utiliser.",
  "Apri una foto JPG, PNG o WebP fino a 8 MB e 24 megapixel.": "Ouvrez une photo JPG, PNG ou WebP de 8 Mo et 24 mégapixels maximum.",
  "Carica una foto prima di rilevare la sagoma.": "Chargez une photo avant de détecter le contour.",
  "Contorno incerto o complesso. Usa uno sfondo uniforme oppure traccia il bordo a mano.": "Contour incertain ou complexe. Choisissez un fond uni ou tracez le bord à la main.",
  "Sagoma rilevata. Controlla il bordo e inserisci le misure.": "Contour détecté. Vérifiez le bord et saisissez les dimensions.",
  "Sagoma estrusa. Controlla il modello nell’anteprima 3D.": "Contour extrudé. Vérifiez le modèle dans l’aperçu 3D.",
  "Impossibile generare la sagoma.": "Impossible de générer le modèle à partir du contour.",
  "Segna prima i due estremi del riferimento.": "Marquez d’abord les deux extrémités de la référence.",
  "Contorno incerto. Usa uno sfondo uniforme o segna gli estremi a mano.": "Contour incertain. Choisissez un fond uni ou marquez les extrémités à la main.",
  "La sagoma non è abbastanza rettangolare. Riprova con una foto perpendicolare all’oggetto.": "Le contour n’est pas assez rectangulaire. Réessayez avec une photo prise bien de face.",
  "Cavità non distinguibile. Prova una vista superiore con bordi ben visibili.": "La cavité n’est pas visible. Essayez une vue de dessus avec des bords bien visibles.",
  "Usa una foto frontale per larghezza e altezza.": "Utilisez une photo de face pour la largeur et la hauteur.",
  "Aggiungi una foto laterale per stimare la profondità.": "Ajoutez une photo de côté pour estimer la profondeur.",
  "Aggiungi una foto superiore per stimare le pareti.": "Ajoutez une photo de dessus pour estimer l’épaisseur des parois.",
  "Controlla le stime e inserisci lo spessore del fondo misurato.": "Vérifiez les estimations et saisissez l’épaisseur mesurée du fond.",
  "Servono da 3 a 64 punti, larghezza e spessore da 0,1 a 500 mm.": "Il faut de 3 à 64 points, ainsi qu’une largeur et une épaisseur de 0,1 à 500 mm.",
  "La sagoma deve avere dimensioni comprese tra 0,1 e 500 mm.": "Les dimensions du contour doivent être comprises entre 0,1 et 500 mm.",
  "Rimuovi i punti duplicati o allineati sullo stesso lato.": "Supprimez les points en double ou alignés sur le même côté.",
  "Il contorno si incrocia. Segna i punti seguendo il bordo in ordine.": "Le contour se croise. Marquez les points dans l’ordre en suivant le bord.",
  "Impossibile chiudere la sagoma. Controlla i punti.": "Impossible de fermer le contour. Vérifiez les points.",
  "Carica una foto prima di tracciare la sagoma.": "Chargez une photo avant de tracer le contour.",
  "Scatola aperta · misure in mm": "Boîte ouverte · dimensions en mm",
  "Forma": "Forme",
  "Scatola dritta": "Boîte droite",
  "Contenitore rastremato": "Bac évasé",
  "Base esterna e angoli": "Base extérieure et angles",
  "Larghezza base": "Largeur de la base",
  "Profondità base": "Profondeur de la base",
  "Raggio angoli": "Rayon des angles",
  "Larghezza": "Largeur",
  "Profondità": "Profondeur",
  "Altezza": "Hauteur",
  "Parete": "Paroi",
  "Fondo": "Fond",
  "Genera revisione CAD": "Générer avec ces dimensions",
  "Descrizione quotata": "Description du modèle",
  "Genera da descrizione": "Générer à partir de la description",
  "Confermo le quote della scatola": "Je confirme les dimensions de la boîte",
  "Aggiorna generazione": "Actualiser la génération",
  "Avanzamento generazione CAD": "Progression de la génération 3D",
  "Revisione salvata": "Version enregistrée",
  "Revisione ": "Version ",
  "Imposta come revisione attiva": "Définir comme version active",
  "Scarica STL": "Télécharger le STL",
  "Scarica SCAD": "Télécharger le SCAD",
  "Scarica STL della sagoma": "Télécharger le STL du contour",
  "File STL": "Fichier STL",
  "Anteprima 3D": "Aperçu 3D",
  "Stima da fotografia": "Mesure d’après une photographie",
  "Angolazione": "Angle de vue",
  "Frontale": "De face",
  "Laterale": "De côté",
  "Superiore": "De dessus",
  "Usa una foto frontale e un riferimento sullo stesso piano. La foto resta nel browser.": "Utilisez une photo de face et une référence dans le même plan. La photo reste dans le navigateur.",
  "Foto": "Photo",
  "Riferimento (mm)": "Référence (mm)",
  "Dimensione": "Dimension",
  "Foto da misurare": "Photo à mesurer",
  "Rileva contorno": "Détecter le contour",
  "Azzera punti": "Effacer les points",
  "Usa stima nel progetto": "Utiliser la mesure dans le projet",
  "Rileva sagoma": "Détecter la silhouette",
  "Larghezza reale (mm)": "Largeur réelle (mm)",
  "Spessore (mm)": "Épaisseur (mm)",
  "Genera STL da sagoma": "Générer le STL du contour",
  "Controlli di stampa FDM": "Contrôles d’impression FDM",
  "Volume X": "Volume X",
  "Ugello": "Buse",
  "Altezza strato": "Hauteur de couche",
  "Materiale": "Matériau",
  "Trascina per ruotare, usa Maiusc per spostare la vista. Usa la rotella o i tasti + e − per lo zoom.": "Faites glisser pour faire pivoter le modèle. Maintenez Maj pour déplacer la vue. Utilisez la molette ou les touches + et − pour zoomer.",
  "Compatibile con il volume scelto.": "Compatible avec le volume choisi.",
  "La scatola supera il volume scelto.": "La boîte dépasse le volume choisi.",
  "Pareti compatibili con la soglia di due diametri ugello.": "Parois d’au moins deux diamètres de buse.",
  "Pareti sotto la soglia di due diametri ugello.": "Parois de moins de deux diamètres de buse.",
  "Fondo compatibile con la soglia di tre strati.": "Fond d’au moins trois couches.",
  "Fondo sotto la soglia di tre strati.": "Fond de moins de trois couches.",
  "Caricamento della revisione…": "Chargement de la version…",
  "Impossibile aprire la revisione CAD.": "Impossible d’ouvrir cette version.",
  "Modifica della revisione": "Modifier cette version",
  "Applica modifica": "Appliquer la modification",
  "Allarga la scatola di 10 mm": "Élargis la boîte de 10 mm",
  "Scatola aperta 80×60×30 mm, pareti 2 mm, fondo 3 mm": "Boîte ouverte 80 × 60 × 30 mm, parois 2 mm, fond 3 mm",
  "larghezza": "largeur",
  "profondità": "profondeur",
  "altezza": "hauteur",
  "spessore delle pareti": "épaisseur des parois",
  "spessore del fondo": "épaisseur du fond",
  "parete": "paroi",
  "Puoi indicare queste misure in millimetri? ": "Indiquez ces dimensions en millimètres : ",
  "Puoi confermare le quote qui sopra prima che generi il modello?": "Confirmez les dimensions avant de générer le modèle.",
  " (stima da foto)": " (estimation sur photo)",
  "Riprova a caricare le revisioni": "Recharger les versions",
  "Quota CAD giornaliera esaurita. Riprova dopo mezzanotte (ora di Parigi).": "Quota 3D quotidien atteint. Réessayez après minuit, heure de Paris.",
  "Generazione CAD non autorizzata per questo account.": "Ce compte n’est pas autorisé à générer des modèles 3D.",
  "Modifica non riconosciuta. Prova «Allarga la scatola di 10 mm».": "Modification non reconnue. Essayez « Élargis la boîte de 10 mm ».",
  "Revisione CAD verificata.": "Version 3D vérifiée.",
  "Revisione verificata. Impossibile impostarla come attiva.": "Version vérifiée, mais impossible de la définir comme active.",
  "Generazione CAD in corso. Usa Aggiorna generazione per verificarne l’esito.": "Génération en cours. Sélectionnez Actualiser la génération pour vérifier le résultat.",
  "Generazione CAD non riuscita.": "Échec de la génération 3D.",
  "Impossibile confermare l’avvio della generazione.": "Impossible de confirmer le démarrage de la génération.",
  "Generazione CAD non disponibile. Riprova tra poco.": "Génération 3D indisponible. Réessayez dans un instant.",
  "Generazione CAD recuperata. Usa Aggiorna generazione per verificarne l’esito.": "Génération retrouvée. Sélectionnez Actualiser la génération pour vérifier le résultat.",
  "Revisione attiva salvata.": "Version active enregistrée.",
  "Impossibile salvare la revisione attiva.": "Impossible d’enregistrer la version active.",
  "Completa e conferma le quote della fotografia.": "Complétez et confirmez les dimensions mesurées sur la photo.",
  "Inserisci le quote del contenitore e scegli Genera revisione CAD.": "Saisissez les dimensions du bac, puis sélectionnez Générer avec ces dimensions.",
  "Per usare le quote della fotografia, scegli Genera revisione CAD.": "Pour utiliser les mesures de la photo, sélectionnez Générer avec ces dimensions.",
  "Inserisci una descrizione quotata o una modifica della revisione.": "Saisissez une description avec les dimensions ou une modification de la version.",
  "Cronologia delle revisioni non disponibile. Verifica accesso e connessione, poi riprova.": "Historique indisponible. Vérifiez votre accès et votre connexion, puis réessayez.",
  "Impossibile leggere il file STL ASCII.": "Impossible de lire le fichier STL ASCII.",
  "Traccia ed estrudi una sagoma": "Tracer un contour et lui donner de l’épaisseur",
  "Carica una foto perpendicolare alla sagoma. Rileva o segna il bordo esterno e inserisci la larghezza reale e lo spessore desiderato. I fori interni e le parti nascoste richiedono una ricostruzione separata.": "Chargez une photo prise bien de face. Détectez ou tracez le bord extérieur, puis indiquez la largeur réelle et l’épaisseur souhaitée. Les trous intérieurs et les parties cachées nécessitent une reconstruction séparée.",
  "Indica larghezza, profondità, altezza, pareti e fondo in millimetri.": "Indiquez en millimètres la largeur, la profondeur, la hauteur et l’épaisseur des parois et du fond."
});

class AivexusStlPreview extends HTMLElement {
  connectedCallback() {
    const root = this.shadowRoot ?? this.attachShadow({ mode: 'open' });
    const language = (this.getAttribute('project-lang') ?? navigator.language ?? 'it').toLowerCase().split('-')[0];
    const t = text => language === 'fr' && Object.hasOwn(french, text) ? french[text] : text;
    const local=(it,fr)=>language==='fr'?fr:it;
    root.innerHTML = `
      <style>
        :host { display: block; overflow: auto; color: #e5edf5; background: #111822; font: 16px system-ui; }
        section { box-sizing: border-box; max-width: 900px; margin: auto; padding: 16px; }
        output { display: block; min-height: 1.5em; margin: 12px 0; }
        fieldset { display: flex; flex-wrap: wrap; gap: 12px; margin-bottom: 12px; }
        [data-phone-stand-pilot] textarea { display: block; box-sizing: border-box; width: 100%; }
        [data-phone-stand-pilot] label { display: block; margin: 0.6em 0; }
        section.photo-project { display: flex; flex-direction: column; }
        section.photo-project > [data-photo] { order: -1; }
        section.photo-project > :is([data-phone-stand-pilot],form) { order: 2; }
        section.photo-project > [data-profile-download]:not([hidden]), [data-fit-download]:not([hidden]), [data-base-download]:not([hidden]) {
          align-self: flex-start; background:#184762; padding:10px 14px; border-radius:6px; margin:4px 6px 6px 0;
        }
        section.photo-project > canvas { max-height: 55vh; object-fit: contain; }
        a { color: #87dbff; display: inline-block; padding: 8px 0; }
        a[hidden] { display: none; }
        [data-auto-photo] label { display: inline-block; margin: 4px 8px 4px 0; }
        [data-auto-photo] input[type=file] { max-width: 100%; }
        [data-auto-photo] summary { cursor:pointer; padding:8px 0; }
        input[type=number] { width: 5em; }
        fieldset[hidden] { display: none; }
        canvas[hidden] { display: none; }
        canvas { width: 100%; height: auto; display: block; touch-action: none; }
        [data-entry] { order:-3; padding:16px; background:#172437; border:1px solid #304459; border-radius:14px; margin-bottom:16px; }
        [data-entry] strong { font-size:1.35rem; }
        [data-entry] nav, [data-brief-fields] {display:flex;flex-wrap:wrap;gap:8px;margin:12px 0}
        [data-entry] button,[data-entry] input,[data-entry] textarea {border:1px solid #54728a; padding:10px; border-radius:8px; background:#0c1928; color:#edf7ff; font:inherit; max-width:100%; box-sizing:border-box}
        [data-entry] button {cursor:pointer;min-height:44px}
        [data-entry] button:is([data-start-text],[data-brief-create]) {background:#8fd7ff;color:#081d2b;font-weight:bold}
        [data-entry] button:disabled {opacity:.55}
        [data-entry] textarea {width:100%;display:block;margin-top:8px}
        [data-entry] input {display:block}
        [data-entry] p {line-height:1.45;color:#cfdff0}
        [data-entry] a {color:#97dbff;margin-right:8px}
        [data-entry] summary {padding:8px 0;cursor:pointer}
        [data-public-options] div {border-top:1px solid #394d60;padding:10px 0}
        [data-entry] [hidden] {display:none}
      </style>
      <section>
        <div data-entry>
          <strong>${local('Cosa vuoi stampare?','Que voulez-vous imprimer ?')}</strong>
          <nav aria-label="${local('Crea un modello','Créer un modèle')}">
            <button type="button" data-start-text>${local('Descrivi l’oggetto','Décrire l’objet')}</button>
            <button type="button" data-start-photo>${local('Carica foto','Ajouter des photos')}</button>
            <button type="button" data-start-file>${local('Apri STL','Ouvrir un STL')}</button>
            <button type="button" data-start-fdm>${local('Verifica stampa','Vérifier l’impression')}</button>
          </nav>
          <div data-brief-panel hidden>
            <label>${local('Descrivi la forma e le misure che conosci','Décrivez la forme et les dimensions connues')}
              <textarea rows="3" maxlength="600" placeholder="${local('Un bicchiere alto 10 cm, diametro 8 cm, parete 2 mm','Un verre de hauteur 10 cm, diamètre 8 cm, paroi 2 mm')}"></textarea>
            </label>
            <p>${local('Solidi semplici: sfera, cilindro, cono, tubo, blocco, scatola aperta e bicchiere cilindrico. Per gli altri oggetti usa le foto o il CAD.','Solides simples : sphère, cylindre, cône, tube, bloc, boîte ouverte et verre cylindrique. Autres objets : photos ou CAO.')}</p>
            <button type="button" data-brief-read>${local('Interpreta la richiesta','Lire la demande')}</button>
            <button type="button" data-brief-cad>${local('Continua nel CAD','Continuer en CAO')}</button>
            <p data-brief-note role="status"></p>
            <div data-brief-fields></div>
            <button data-brief-create type="button" hidden>${local('Crea STL e mostra anteprima','Créer le STL et afficher l’aperçu')}</button>
          </div>
          <details data-public-library>
            <summary>${local('Trova foto e misure online','Chercher des photos et dimensions en ligne')}</summary>
            <p>${local('Invio a Wikidata solo il nome pubblico che inserisci qui. Le tue foto e la descrizione restano locali.','Seul le nom public saisi ici est envoyé à Wikidata. Vos photos et votre texte restent en local.')}</p>
            <label>${local('Nome pubblico o codice Wikidata','Nom public ou code Wikidata')} <input data-public-name maxlength="75"></label>
            <button type="button" data-public-find>${local('Cerca su Wikidata','Rechercher sur Wikidata')}</button>
            <p data-public-notice role="status"></p>
            <div data-public-options></div>
          </details>
        </div>
        <div data-phone-stand-pilot hidden></div>
        <form hidden>
          <fieldset>
            <legend>Scatola aperta · misure in mm</legend>
            <label>Forma <select data-cad-shape><option value="box">Scatola dritta</option><option value="tapered">Contenitore rastremato</option></select></label>
            <fieldset data-tapered hidden disabled>
              <legend>Base esterna e angoli</legend>
              <label>Larghezza base <input name="baseWidth" type="number" min="0.1" step="any" required></label>
              <label>Profondità base <input name="baseDepth" type="number" min="0.1" step="any" required></label>
              <label>Raggio angoli <input name="cornerRadius" type="number" min="0.1" step="any" required></label>
            </fieldset>
            <label>Larghezza <input name="width" type="number" min="0.1" max="500" step="any" value="80" required></label>
            <label>Profondità <input name="depth" type="number" min="0.1" max="500" step="any" value="60" required></label>
            <label>Altezza <input name="height" type="number" min="0.1" max="500" step="any" value="30" required></label>
            <label>Parete <input name="wall" type="number" min="0.1" max="500" step="any" value="2" required></label>
            <label>Fondo <input name="floor" type="number" min="0.1" max="500" step="any" value="3" required></label>
            <button type="submit">Genera revisione CAD</button>
            <div data-edit hidden>
              <label><span data-instruction-label>Descrizione quotata</span>
                <input data-instruction maxlength="300" placeholder="Allarga la scatola di 10 mm">
              </label>
              <button type="submit" data-apply>Genera da descrizione</button>
            </div>
          </fieldset>
          <p data-estimate-note hidden></p>
          <div data-photo-review hidden>
            <p data-photo-question aria-live="polite"></p>
            <label><input type="checkbox" data-photo-confirm> Confermo le quote della scatola</label>
          </div>
          <button type="button" data-refresh hidden>Aggiorna generazione</button>
          <progress data-job-progress aria-label="Avanzamento generazione CAD" max="1" hidden></progress>
          <output data-job role="status"></output>
        </form>
        <label hidden>Revisione salvata <select data-cad-history></select></label>
        <button type="button" data-select hidden>Imposta come revisione attiva</button>
        <a data-file="stl" hidden>Scarica STL</a> <a data-file="scad" hidden>Scarica SCAD</a>
        <a data-profile-download download="sagoma.stl" hidden>Scarica STL della sagoma</a>
        <label>File STL <input type="file" accept=".stl,model/stl"></label>
        <output role="status"></output>
        <canvas width="800" height="560" tabindex="0" aria-label="Anteprima 3D"
          aria-describedby="controls"></canvas>
        <details data-photo hidden>
          <summary>Stima da fotografia</summary>
          <details data-auto-photo>
            <summary>Ricostruzione automatica da foto o catalogo</summary>
            <label>Foto personali · selezione multipla <input data-batch multiple type="file" accept="image/jpeg,image/png,image/webp"></label>
            <label>Aggiungi viste mancanti <input data-add-views multiple type="file" accept="image/jpeg,image/png,image/webp"></label>
            <button type="button" data-clear-views>Azzera foto locali</button>
            <span data-view-count aria-live="polite"></span>
            <p>Ordine delle foto senza nome: fronte, lato, retro, destra, alto. Puoi indicare la vista nei nomi dei file. Prima analizzo le foto, poi aggiungi almeno una misura reale e conferma la generazione.</p>
            <label><input data-relief type="checkbox"> Rilievo leggero dai contrasti della foto · stima influenzata dalle ombre</label>
            <label><input data-rotation type="checkbox"> Oggetto di rivoluzione · stima piena da una sola vista frontale</label>
            <p>Usa due viste ortogonali della stessa posa, con sfondo uniforme. Nella laterale il davanti va a sinistra. Per le viste o l’altezza mancanti cerco su Wikimedia Commons inviando il codice di inventario oppure il titolo pubblico e il nome del museo. Le foto locali restano sul dispositivo.</p>
            <label>Titolo pubblico Getty Museum <input data-museum-title maxlength="65"></label>
            <label>Codice pubblico <input data-accession maxlength="32"></label>
            <label>Larghezza (mm) <input data-width type="number" step="any" min="0.1" max="500"></label>
            <label>Profondità (mm) <input data-depth type="number" step="any" min="0.1" max="500"></label>
            <label>Altezza (mm) <input data-height type="number" step="any" min="0.1" max="500"></label>
            <label>Frontale <input data-front type="file" accept="image/jpeg,image/png,image/webp"></label>
            <label>Laterale <input data-side type="file" accept="image/jpeg,image/png,image/webp"></label>
            <button type="button" data-auto-analyze>Analizza / cerca viste pubbliche</button>
            <button type="button" data-auto-generate disabled>Genera STL dopo la conferma</button>
            <output data-auto-status aria-live="polite"></output>
          </details>
          <p data-photo-measure data-photo-guide role="status"></p>
          <label><input type="checkbox" data-photo-profile-mode> Traccia ed estrudi una sagoma <span>· Ricostruzione multivista</span></label>
          <label data-photo-measure>Angolazione <select data-photo-view>
            <option value="front">Frontale</option><option value="side">Laterale</option><option value="top">Superiore</option>
          </select></label>
          <p data-photo-measure>Usa una foto frontale e un riferimento sullo stesso piano. La foto resta nel browser.</p>
          <label>Foto <input data-photo-file type="file" accept="image/jpeg,image/png,image/webp"></label>
          <label data-photo-measure>Riferimento (mm) <input data-photo-reference type="number" min="0.1" step="any"></label>
          <label data-photo-measure>Dimensione <select data-photo-axis>
            <option value="width">Larghezza</option><option value="depth" disabled>Profondità</option>
            <option value="height">Altezza</option><option value="wall" disabled>Parete</option>
          </select></label>
          <canvas hidden aria-label="Foto da misurare"></canvas>
          <output data-photo-status role="status"></output>
          <button type="button" data-photo-measure data-photo-detect>Rileva contorno</button>
          <button type="button" data-photo-reset>Azzera punti</button>
          <button type="button" data-photo-measure data-photo-apply disabled>Usa stima nel progetto</button>
          <div data-photo-profile hidden>
            <p>Carica una foto perpendicolare alla sagoma. Rileva o segna il bordo esterno e inserisci la larghezza reale e lo spessore desiderato. I fori interni e le parti nascoste richiedono una ricostruzione separata.</p>
            <button type="button" data-profile-detect>Rileva sagoma</button>
            <label>Larghezza reale (mm) <input data-profile-width type="number" min="0.1" max="500" step="any"></label>
            <label>Spessore (mm) <input data-profile-thickness type="number" min="0.1" max="500" step="any"></label>
            <button type="button" data-profile-generate>Genera STL da sagoma</button>
            <details data-photo-volume>
              <summary>Stima un volume da due o tre foto</summary>
              <p>Usa viste ortogonali della stessa posa. Nella foto laterale il davanti deve essere a sinistra, in quella superiore (facoltativa) in alto. Rileva o traccia ogni bordo, poi acquisisci la vista. Il risultato è una stima a griglia delle superfici visibili nelle sagome.</p>
              <label>Vista <select><option value="front">frontale</option><option value="side">laterale</option><option value="top">superiore</option></select></label>
              <button type="button" data-volume-save>Acquisisci questa vista</button>
              <button type="button" data-volume-reset>Azzera viste</button>
              <label>Larghezza reale (mm) <input type="number" min="0.1" max="500" step="any"></label>
              <label>Profondità reale (mm) <input type="number" min="0.1" max="500" step="any"></label>
              <label>Altezza reale (mm) <input type="number" min="0.1" max="500" step="any"></label>
              <button type="button" data-volume-generate>Genera STL dalle viste</button>
              <output data-volume-status aria-live="polite"></output>
            </details>
          </div>
        </details>
        <details data-fdm hidden>
          <summary>Controlli di stampa FDM</summary>
          <form data-fdm-profile>
            <label>Volume X <input data-bed type="number" min="1" max="2000" step="any" value="220" required></label>
            <label>Y <input data-bed type="number" min="1" max="2000" step="any" value="220" required></label>
            <label>Z <input data-bed type="number" min="1" max="2000" step="any" value="250" required></label>
            <label>Ugello <input data-nozzle type="number" min="0.1" max="3" step="any" value="0.4" required></label>
            <label>Altezza strato <input data-layer type="number" min="0.05" max="3" step="any" value="0.2" required></label>
            <label>Materiale <select data-material><option>PLA</option><option>PETG</option><option>ABS</option></select></label>
          </form>
          <a data-base-download hidden download="statuetta-con-base.stl">Scarica con base</a>
          <a data-fit-download hidden download="volume-in-scala.stl">Scarica copia in scala</a>
          <a data-thin hidden download="originale-senza-rinforzo.stl">Scarica originale senza rinforzo</a>
          <ul data-fdm-report aria-live="polite"></ul>
        </details>
        <details data-path-check>
          <summary>${language==='fr'?'STL et vérification du G-code FDM':'STL e verifica del G-code FDM'}</summary>
          <p>${language==='fr'?'Choisissez le STL avant renfort, à la taille et dans l’orientation prévues. Le renfort est local et conserve le fichier source.':'Scegli lo STL prima del rinforzo, nelle dimensioni e nell’orientamento di stampa. Il rinforzo è locale e conserva il file sorgente.'}</p>
          <label>${language==='fr'?'Modèle actif':'Modello attivo'} <select data-source-variant><option value="">${language==='fr'?'STL externe':'STL esterno'}</option></select></label>
          <label><input data-auto-fdm type="checkbox" checked> ${language==='fr'?'Calculer les supports et les renforts au choix du modèle':'Calcola supporti e rinforzi alla selezione del modello'}</label>
          <label>STL (15 MB) <input data-input-mesh type="file" accept=".stl"></label>
          <label>${language==='fr'?'Buse':'Ugello'} (mm) <input data-check-nozzle type="number" step="any" min="0.1" max="1" value="0.4" required></label>
          <label>${language==='fr'?'Paroi minimale':'Parete minima'} (mm)
            <input data-check-wall type="number" step="any" min="0.1" max="1" placeholder="${language==='fr'?'Auto : 2 passages':'Auto: 2 passate'}">
          </label>
          <p>${language==='fr'?'Facultatif : de la buse à 1 mm. Le renfort peut réduire les jeux. Vérifiez les alésages.':'Facoltativo: dal diametro ugello fino a 1 mm. Il rinforzo può ridurre i giochi. Verifica gli accoppiamenti.'}</p>
          <p>${language==='fr'?'En mode automatique, paroi cible de deux diamètres de buse (1 mm maximum). Les supports amovibles figurent dans la simulation, jamais dans le STL.':'In automatico la parete obiettivo è pari a due diametri ugello (massimo 1 mm). I supporti rimovibili sono nella simulazione. Lo STL resta separato.'}</p>
          <p data-path-result></p>
          <a data-slicer-pack hidden download="studio-3d-prusaslicer.zip">${language==='fr'?'STL et profil PrusaSlicer (.zip)':'Scarica STL e profilo PrusaSlicer (.zip)'}</a>
          <a data-path-copy hidden download="studio-3d-fdm.stl">${language==='fr'?'Télécharger le STL renforcé':'Scarica STL rinforzato'}</a>
          <p>${language==='fr'?'Après découpage, ajoutez le G-code texte PrusaSlicer 2.x du même objet. Un seul objet non pivoté, couches constantes, extrusion absolue ou relative. Indiquez le centre XY en mm.':'Dopo lo slicing aggiungi il G-code testuale PrusaSlicer 2.x dello stesso pezzo. Un solo oggetto senza rotazioni, strati costanti ed estrusione assoluta o relativa. Indica il centro XY in mm.'}</p>
          <p>${language==='fr'?'Pour les surplombs, activez les supports automatiques dans PrusaSlicer. Contrôlez les contacts avant impression.':'Per gli sbalzi attiva i supporti automatici in PrusaSlicer. Verifica i punti di contatto prima della stampa.'}
            <a download="supporti-automatici.zip" data-support-preset>${language==='fr'?'Télécharger le profil supports et renforts (.zip avec .ini)':'Scarica profilo supporti e rinforzi (.zip con .ini)'}</a>
          </p>
          <label>X <input data-centre type="number" value="110" step="any" required></label>
          <label>Y <input data-centre type="number" value="110" step="any" required></label>
          <button type="button" data-local-cancel hidden>${language==='fr'?'Annuler le calcul':'Annulla calcolo'}</button>
          <p data-fdm-inspection></p>
          <a data-fdm-report hidden download="aivexus-print-review.json">${language==='fr'?'Télécharger le diagnostic local':'Scarica diagnosi locale'}</a>
          <details data-repair-panel>
            <summary>${language==='fr'?'Diagnostic et réparation STL':'Diagnosi e riparazione STL'}</summary>
            <p>${language==='fr'?'Une seule coque. Supprime les doublons et les faces sans surface, corrige leur orientation. Utilisez une copie.':'Un solo guscio. Elimina i duplicati e le facce senza area, corregge il verso delle facce. Lavora su una copia.'}</p>
            <label><input data-close-triangle type="checkbox"> ${language==='fr'?'Combler un seul triangle manquant. Vérifiez les ouvertures fonctionnelles.':'Chiudi un solo triangolo mancante. Controlla prima i fori funzionali.'}</label>
            <button type="button" data-repair-print>${language==='fr'?'Créer une copie réparée':'Crea copia riparata'}</button>
            <a data-fixed-file hidden download="studio-3d-repair.stl">${language==='fr'?'Télécharger la copie':'Scarica la copia riparata'}</a>
            <p role="status" data-fixed-status></p>
          </details>
          <details>
            <summary>${language==='fr'?'Comparer un rapport Meshy':'Confronta un rapporto Meshy'}</summary>
            <label>Meshy · Analyze Printability (JSON v1) <input data-meshy-report type="file" accept=".json"></label>
            <p role="status" data-meshy-status></p>
          </details>
          <button type="button" data-local-slice>${language==='fr'?'Générer le G-code avec supports et renforts automatiques':'Genera G-code con supporti e rinforzi automatici'}</button>
          <p>${language==='fr'?'Simulation locale FDM · plateau 220 × 220 mm · hauteur 350 mm · PLA 1,75 mm · remplissage plein, supports automatiques à 45°, sans chauffe. Ne pas envoyer à une imprimante.':'Simulazione locale FDM · piano 220 × 220 mm · altezza 350 mm · PLA 1,75 mm · riempimento pieno, supporti automatici a 45°, senza riscaldamento. Non inviare alla stampante.'}</p>
          <a data-local-download hidden download="aivexus-preview.gcode.txt">${language==='fr'?'Télécharger la simulation':'Scarica G-code per simulazione'}</a>
          <label>G-code (160 MB) <input type="file" data-input-path accept=".gcode,.gco"></label>
          <p data-path-status role="status"></p>
          <p>${language==='fr'?'Estimation sur cinq points par section fine détectée avec le diamètre de buse, hors supports. Vérifiez le placement et les trajectoires dans le trancheur. Aucune commande exécutée.':'Stima su cinque punti per sezione sottile rilevata rispetto al diametro ugello, supporti esclusi. Controlla posizione e percorsi nello slicer. Nessun comando viene eseguito.'}</p>
        </details>
        <p id="controls">Trascina per ruotare, usa Maiusc per spostare la vista.
          Usa la rotella o i tasti + e − per lo zoom.</p>
      </section>
    `;
    const section = root.querySelector('section');
    section.lang = language;
    if (language === 'fr') {
      const walker = document.createTreeWalker(section, NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        const node = walker.currentNode;
        const key = node.nodeValue.trim().replace(/\s+/g, ' ');
        if (key && t(key) !== key) node.nodeValue = node.nodeValue.replace(node.nodeValue.trim(), t(key));
      }
      for (const element of section.querySelectorAll('[aria-label], [placeholder]')) {
        for (const name of ['aria-label', 'placeholder']) {
          if (element.hasAttribute(name)) element.setAttribute(name, t(element.getAttribute(name)));
        }
      }
    }
    const input = root.querySelector('input[accept=".stl,model/stl"]');
    const status = root.querySelector('output:not([data-job]):not([data-photo-status]):not([data-volume-status]):not([data-auto-status])');
    const canvas = root.querySelector('canvas');
    const history = root.querySelector('[data-cad-history]');
    const useRevision = root.querySelector('[data-select]');
    let activeRevisionId;
    let revisionsById = new Map();
    const projectId = this.getAttribute('project-id');
    const requests = new AbortController();
    this.requests = requests;
    // Each selection owns one worker. Changing the mesh also clears the old
    // slice, so a report from another scale cannot be mistaken for this one.
    const auditPanel=root.querySelector('[data-path-check]');
    // Match the STL download flow: embedded browsers can ignore data links.
    const preset=auditPanel.querySelector('[data-support-preset]');
    const presetUrl=URL.createObjectURL(supportArchive());
    preset.href=presetUrl;
    requests.signal.addEventListener('abort',()=>URL.revokeObjectURL(presetUrl),{once:true});
    const auditStl=auditPanel.querySelector('[data-input-mesh]');
    const auditCode=auditPanel.querySelector('[data-input-path]');
    const auditResult=auditPanel.querySelector('[data-path-status]');
    const auditLink=auditPanel.querySelector('[data-path-copy]');
    const slicerPack=auditPanel.querySelector('[data-slicer-pack]');
    const auditSource=auditPanel.querySelector('[data-source-variant]');
    const auditHint=auditPanel.querySelector('[data-path-result]');
    const simulation=auditPanel.querySelector('[data-local-download]');
    const sources=new Map();

    const cancelSlice=auditPanel.querySelector('[data-local-cancel]');
    let activeWorker;
    const inspection=auditPanel.querySelector('[data-fdm-inspection]');
    const reportLink=auditPanel.querySelector('[data-fdm-report]');
    const fixedLink=auditPanel.querySelector('[data-fixed-file]');
    const fixedInfo=auditPanel.querySelector('[data-fixed-status]');
    const patchField=auditPanel.querySelector('[data-close-triangle]');
    const meshReport=auditPanel.querySelector('[data-meshy-report]');
    const meshStatus=auditPanel.querySelector('[data-meshy-status]');
    let fixedMesh,external;
    function clearFix() {
      if(fixedLink.hasAttribute('href')) URL.revokeObjectURL(fixedLink.href);
      fixedLink.removeAttribute('href');
      fixedLink.hidden=true;
      fixedInfo.textContent='';
      fixedMesh=null;
    }
    function clearImported() {
      clearFix();
      patchField.checked=false;
      meshReport.value='';
      external=null;
      meshStatus.textContent='';
    }
    function resetAudit() {
      if(slicerPack.href) URL.revokeObjectURL(slicerPack.href);
      slicerPack.removeAttribute('href');
      slicerPack.hidden=true;
      if(simulation.href) URL.revokeObjectURL(simulation.href);
      simulation.hidden=true;
      simulation.removeAttribute('href');
      if(reportLink.hasAttribute('href')) URL.revokeObjectURL(reportLink.href);
      reportLink.hidden=true;
      reportLink.removeAttribute('href');
      inspection.textContent='';
      cancelSlice.hidden=true;
      activeWorker?.terminate();
      activeWorker=null;
      if(auditLink.hasAttribute('href')) URL.revokeObjectURL(auditLink.href);
      auditLink.hidden=true;
      auditLink.removeAttribute('href');
      auditResult.textContent='';
      auditHint.textContent='';
    }
    function clearAuditSources() {
      clearImported();
      resetAudit();
      auditStl.value='';
      auditCode.value='';
      auditPanel.querySelector('[data-check-wall]').value='';
      sources.clear();
      auditSource.options.length=1;
    }
    function addAuditSource(id,label,mesh) {
      if(sources.has(id)) return;
      sources.set(id,new Blob([mesh],{type:'model/stl'}));
      const option=document.createElement('option');
      option.value=id;
      option.textContent=label;
      auditSource.append(option);
      if(sources.size===1) auditSource.value=id;
    }
    function runAudit(auto=false) {
      const slice=auto===true;
      resetAudit();
      const repair=auto==='repair';
      if(repair) clearFix();
      const stl=fixedMesh || sources.get(auditSource.value) || auditStl.files[0];
      const gcode=slice?null:auditCode.files[0];
      if(!stl) {
        auditResult.textContent=local('Scegli lo STL prima del rinforzo.','Choisissez le STL avant renfort.');
        return;
      }
      const nozzle=auditPanel.querySelector('[data-check-nozzle]').valueAsNumber;
      const wallField=auditPanel.querySelector('[data-check-wall]');
      const wall=wallField.value==='' && !wallField.validity.badInput ?
        ((slice||auditPanel.querySelector('[data-auto-fdm]').checked)?Math.min(1,2*nozzle):nozzle) : wallField.valueAsNumber;
      // A manually entered wall stays authoritative. Leave the automatic
      // value implicit so that changing nozzle also recalculates the target.
      const centre=[...auditPanel.querySelectorAll('[data-centre]')].map(e=>e.valueAsNumber);
      const failure=code=>{
        if(code==='opening') return local('Apertura ambigua. Controlla il foro. Puoi autorizzare la chiusura di un solo triangolo mancante.','Ouverture ambiguë. Vérifiez le trou avant de fermer un triangle manquant.');
        if(code==='shells') return local('Più gusci. Separa i pezzi prima della riparazione.','Plusieurs coques. Séparez les objets avant la réparation.');
        if(code==='nonmanifold'||code==='orientation') return local('Geometria ambigua. Riparazione sospesa per preservare i dettagli.','Géométrie ambiguë. Correction suspendue pour préserver les détails.');
        if(code==='thin') return local('Pareti insufficienti dopo il rinforzo. Modifica lo spessore.','Parois insuffisantes apr\u00e8s renfort. Modifiez la paroi.');
        if(code==='bed') return local('Verifica ugello (0,2–1 mm), centro e volume 220 × 220 × 350 mm.','Vérifiez la buse (0,2–1 mm), le centre et le volume 220 × 220 × 350 mm.');
        if(code==='section') return local('Sezione non risolta. Rivedi le pareti o cambia orientamento.','Section non résolue. Revoyez les parois ou changez d’orientation.');
        if(code==='wall') return local('Parete minima: dal diametro ugello fino a 1 mm.','Paroi minimale : du diamètre de buse à 1 mm.');
        if(code==='alignment') return local('Quote o centratura diverse: controlla posizione, scala e orientamento.','Dimensions ou centrage différents : vérifiez la position, les dimensions et l’orientation.');
        if(code==='topology' || code==='faces') return local('Mesh aperta o incoerente. Correggi lo STL nello slicer.','Maillage ouvert ou incohérent. Corrigez le STL dans le trancheur.');
        if(code==='budget') return local('Modello oltre il limite di calcolo locale. Usa il profilo ZIP in PrusaSlicer e verifica il G-code qui.','Modèle trop complexe. Utilisez le profil ZIP dans PrusaSlicer et vérifiez le G-code ici.');
        if(code==='size') return local('File troppo grande o vuoto.','Fichier trop grand ou vide.');
        if(code==='nozzle') return local('Verifica il diametro ugello.','Vérifiez le diamètre de buse.');
        return local('Controllo non disponibile. Verifica STL e profilo PrusaSlicer a strati costanti.','Contrôle indisponible. Vérifiez le STL et le profil PrusaSlicer à couches constantes.');
      };
      auditResult.textContent=local('Analisi locale in corso…','Analyse locale en cours…');
      try {
        const worker=new Worker(new URL('./studio_3d_gcode.mjs',import.meta.url),{type:'module'});
        activeWorker=worker;
        cancelSlice.hidden=false;
        const stop=()=>{worker.terminate();activeWorker=null;cancelSlice.hidden=true;};
        worker.onerror=()=>{
          if(worker!==activeWorker) return;
          auditResult.textContent=failure('worker');
          stop();
        };
        worker.onmessage=({data})=>{
          if(worker!==activeWorker) return;
          if(data.error) {auditResult.textContent=failure(data.error);stop();return;}
          if(data.repair) {
            const {duplicates,degenerate,reversed,filled}=data.repair;
            fixedMesh=new Blob([data.buffer],{type:'model/stl'});
            fixedLink.href=URL.createObjectURL(fixedMesh);
            fixedLink.hidden=false;
            fixedInfo.textContent=local('Copia selezionata. Duplicati rimossi: ','Copie active. Doublons supprimés : ')+duplicates+
              local(' · Facce degeneri rimosse: ',' · Faces dégénérées retirées : ')+degenerate+
              local(' · Facce riorientate: ',' · Faces réorientées : ')+reversed+
              local(' · Triangoli aggiunti: ',' · Triangles ajoutés : ')+filled;
            stop();
            runAudit();
            return;
          }
          if(data.summary) {
            const {before,remaining,intended_print}=data.summary;
            auditHint.textContent=intended_print.dimensions_mm.map(v=>v.toFixed(2)).join(' × ')+
              ' mm · '+local('Sezioni sottili stimate: ','Sections fines estimées : ')+before+' → '+remaining+'. '+
              local('Minimo orizzontale stimato: ','Minimum horizontal estimé : ')+data.summary.minimum.toFixed(3)+' mm. ';
            const {surfaces,metrics}=data.summary;
            if(surfaces) {
              const {volume_mm3,bed_mm2,overhang_mm2,suggested_up}=surfaces;
              inspection.textContent=local('Volume geometrico: ','Volume géométrique : ')+(volume_mm3/1000).toFixed(2)+
                ' cm³ · '+local('Contatto piano: ','Contact plateau : ')+bed_mm2.toFixed(2)+' mm² · '+
                local('Sbalzi oltre 45°: ','Surplombs au-delà de 45° : ')+overhang_mm2.toFixed(2)+' mm². '+
                (suggested_up?local('Asse consigliato verso l’alto: ','Axe conseillé vers le haut : ')+suggested_up+'. ':
                  local('Nessuna base piana rilevata entro il volume di stampa. ','Aucune base plane dans le volume disponible. '))+
                local('Stima geometrica. Verifica appoggio e supporti.','Estimation géométrique. Vérifiez la base et les supports.');
              const diagnostic={format:'aivexus-print-review-v1',intended_print,metrics,surfaces,
                before,remaining,samples:data.summary.samples,minimum:data.summary.minimum,
                simulation:data.code?{layers:data.count,layer_mm:data.paths.layer,covered:data.paths.covered,
                  total:data.paths.total,supports:data.paths.supports,lost_contours_z:data.unresolved,reinforced_z:data.reinforced,
                  missing_z:[...new Set(data.paths.missing.map(p=>p.z))]}:null};
              reportLink.href=URL.createObjectURL(new Blob([JSON.stringify(diagnostic,null,2)],{type:'application/json'}));
              reportLink.hidden=false;
            }
            if(external && (external.printer!=='FDM'||Math.abs(external.wall-wall)>.001||
              external.dimensions.some((v,i)=>Math.abs(v-intended_print.dimensions_mm[i])>.1))) {
              auditHint.textContent+=local('Profilo o dimensioni diversi dal rapporto Meshy. ','Profil ou dimensions différents du rapport Meshy. ');
            }
            if(remaining) auditHint.textContent+=local('Rinforzo locale incompleto. Mantieni lo STL originale e rivedi le pareti.','Renfort local incomplet. Gardez le STL original et revoyez les parois.');
            if(data.copy && (!data.code || (!data.unresolved.length && !data.paths.missing.length))) {
              auditLink.href=URL.createObjectURL(new Blob([data.copy],{type:'model/stl'}));
              auditLink.hidden=false;
            }
            if(data.code) {
              const {covered,total,missing}=data.paths;
              auditResult.textContent=data.paths.layer.toFixed(3)+local(' mm nominali. ',' mm nominal. ')+data.count+local(' strati · ',' couches · ')+data.segments+
                local(' estrusioni. ',' extrusions. ')+(total?local('Copertura stimata: ','Couverture estimée : ')+covered+'/'+total+'. ':
                  local('Nessuna sezione critica campionata.','Aucune section critique échantillonnée.'));
              if(data.reinforced.length) {
                auditResult.textContent+=local('Rinforzo aggiuntivo nei soli percorsi a Z (mm): ','Renfort des trajectoires uniquement aux hauteurs Z (mm) : ')+
                  data.reinforced.slice(0,20).join(', ')+'. ';
              }
              if(data.unresolved.length) {
                auditResult.textContent+=local('Contorni persi a Z (mm): ','Contours perdus à Z (mm) : ')+data.unresolved.slice(0,20).join(', ')+'. ';
              }
              if(missing.length) {
                auditResult.textContent+=local('Copertura incompleta. Quote Z: ','Couverture incomplète. Hauteurs Z : ')+
                  [...new Set(missing.map(p=>p.z.toFixed(2)))].slice(0,30).join(', ');
              } else {
                if(data.unresolved.length) {stop();return;}
                const {layers,supportMoves,interfaceMoves}=data.paths.supports;
                auditResult.textContent+=' '+(layers?local('Supporti generati su ','Supports générés sur ')+layers+
                  local(' strati. Percorsi di supporto / interfaccia: ',' couches. Trajectoires de support / interface : ')+
                  supportMoves+' / '+interfaceMoves+'. ':local('Nessun supporto generato. ','Aucun support généré. '));
                simulation.href=URL.createObjectURL(new Blob([data.code],{type:'text/plain'}));
                simulation.hidden=false;
              }
              stop();
            } else if(data.handoff) {
              slicerPack.href=URL.createObjectURL(supportArchive(data.copy));
              slicerPack.hidden=false;
              auditResult.textContent=local(
                'Controllo geometrico completato. Simulazione Web troppo complessa. Supporti e copertura ancora da verificare. Estrai lo ZIP, importa il profilo INI in PrusaSlicer, affetta lo STL incluso e carica qui il G-code per verificare i supporti. ',
                'Géométrie contrôlée. Simulation Web trop complexe. Supports et trajectoires à vérifier. Extrayez le ZIP, importez le profil INI dans PrusaSlicer, découpez le STL fourni et chargez ici le G-code pour vérifier les supports. ');
            } else if(!gcode) {
              auditResult.textContent=!before
                ?local('Nessuna sezione critica campionata.','Aucune section critique échantillonnée.')
                :local('Affetta lo STL e carica il G-code per controllare i percorsi.','Découpez le STL et chargez le G-code pour vérifier les trajectoires.');
              stop();
            } else auditResult.textContent=local('Verifica delle estrusioni…','Contrôle des extrusions…');
          } else if(data.paths) {
            const {covered,total,missing}=data.paths;
            const {automatic,layers,supportMoves,interfaceMoves}=data.paths.supports;
            const coverage=total?local('Copertura stimata: ','Couverture estimée : ')+covered+'/'+total:
              local('Nessuna sezione critica campionata','Aucune section critique échantillonnée');
            auditResult.textContent=(missing.length?local('Verifica fallita. ','Échec de la vérification. '):'')+coverage+
              (missing.length ? local('. Rivedi nello slicer le quote Z (mm): ','. Revoyez dans le trancheur les hauteurs Z (mm) : ')+
                [...new Set(missing.map(p=>p.z.toFixed(2)))].join(', ') : '.');
            auditResult.textContent+=' '+(automatic?local('Supporti automatici attivi. ','Supports automatiques actifs. '):
              local('Supporti automatici non confermati. ','Supports automatiques non confirmés. '))+
              (layers?layers+local(' strati con supporti. Percorsi di supporto e interfaccia: ',' couches avec supports. Trajectoires de support et d’interface : ')+
                supportMoves+' / '+interfaceMoves+'. ':local('Nessuna estrusione di supporto rilevata. ','Aucune extrusion de support détectée. '))+
              local('Verifica gli sbalzi nello slicer.','Vérifiez les surplombs dans le trancheur.');
            stop();
          }
        };
        worker.postMessage({stl,gcode,nozzle,wall,centre,slice,repair,patch:patchField.checked});
      } catch {
        resetAudit();
        auditResult.textContent=failure('worker');
      }
    }
    requests.signal.addEventListener('abort',()=>{resetAudit();clearImported();},{once:true});
    auditPanel.querySelector('[data-repair-print]').addEventListener('click',()=>{
      auditCode.value='';
      runAudit('repair');
    });
    patchField.addEventListener('change',()=>{resetAudit();clearFix();});
    meshReport.addEventListener('change',async()=>{
      const file=meshReport.files[0];
      external=null;
      meshStatus.textContent='';
      if(!file) return;
      try {
        if(file.size>2000000) throw Error('size');
        const {readMeshyReport}=await import('./studio_3d_gcode.mjs');
        const report=readMeshyReport(await file.text());
        if(meshReport.files[0]!==file) return;
        external=report;
        meshStatus.textContent='Meshy '+report.printer+' · '+report.dimensions.join(' × ')+
          ' mm · '+local('Parete: ','Paroi : ')+report.wall+' mm · '+
          local('Superficie sottile: ','Surface fine : ')+report.thinPercent.toFixed(2)+'% · '+
          local('Chiuso: ','Fermé : ')+(report.closed?local('sì','oui'):local('no','non'))+
          local(' · Fori: ',' · Trous : ')+report.holes+local(' · Bordi non validi: ',' · Arêtes invalides : ')+report.nonManifold+
          local(' · Facce degeneri: ',' · Faces dégénérées : ')+report.degenerate+
          local(' · Errori / avvisi: ',' · Erreurs / alertes : ')+report.errors+' / '+report.warnings+'. '+
          local('Rapporto esterno. Verifica che il modello sia lo stesso.','Rapport externe. Vérifiez le modèle.');
        if(auditStl.files[0]||sources.has(auditSource.value)) runAudit();
      } catch {
        if(meshReport.files[0]===file) meshStatus.textContent=local('Serve un rapporto Meshy print-analyze v1 completato con le misure di stampa.','Rapport Meshy print-analyze v1 terminé avec dimensions requis.');
      }
    });
    const autoFdm=auditPanel.querySelector('[data-auto-fdm]');
    function analyseSelection() {
      runAudit(autoFdm.checked && !auditCode.files.length);
    }
    autoFdm.addEventListener('change',analyseSelection);
    auditStl.addEventListener('change',()=>{
      clearImported();
      auditSource.value='';
      auditCode.value='';
      analyseSelection();
    });
    auditSource.addEventListener('change',()=>{
      clearImported();
      auditStl.value='';
      auditCode.value='';
      analyseSelection();
    });
    cancelSlice.addEventListener('click',resetAudit);
    auditPanel.querySelector('[data-local-slice]').addEventListener('click',()=>runAudit(true));
    auditCode.addEventListener('change',runAudit);
    auditPanel.querySelectorAll('input[type=number]').forEach(field=>{
      field.addEventListener('input',resetAudit);
      field.addEventListener('change',runAudit);
    });

    let loadNumber = 0;
    const links = root.querySelectorAll('a[data-file]');
    const profileDownload = root.querySelector('[data-profile-download]');
    const fitDownload = root.querySelector('[data-fit-download]');
    const baseDownload = root.querySelector('[data-base-download]');
    const thinLink = root.querySelector('[data-thin]');
    let basedSource, profileSource;
    const setProfileDownload = source => {
      if (profileSource === source && profileDownload.hasAttribute('href')) return;
      if (profileDownload.hasAttribute('href')) URL.revokeObjectURL(profileDownload.href);
      profileDownload.href = URL.createObjectURL(new Blob([source], {type:'model/stl'}));
      profileSource = source;
    };
    const clearFit = () => {
      if (thinLink.hasAttribute('href')) URL.revokeObjectURL(thinLink.href);
      thinLink.removeAttribute('href');
      thinLink.hidden = true;
      if (baseDownload.hasAttribute('href')) URL.revokeObjectURL(baseDownload.href);
      baseDownload.removeAttribute('href');
      baseDownload.hidden = true;
      if (fitDownload.hasAttribute('href')) URL.revokeObjectURL(fitDownload.href);
      fitDownload.removeAttribute('href');
      fitDownload.hidden = true;
    };
    const clearProfileDownload = () => {
      clearFit();
      basedSource = null;
      profileSource = null;
      if (profileDownload.hasAttribute('href')) URL.revokeObjectURL(profileDownload.href);
      profileDownload.removeAttribute('href');
      profileDownload.hidden = true;
    };
    requests.signal.addEventListener('abort', clearProfileDownload, { once: true });
    const printPanel = root.querySelector('[data-fdm]');
    const printForm = printPanel.querySelector('form');
    const printReport = printPanel.querySelector('ul');
    let printParameters;
    // The local generation passes an immutable buffer (original or base).
    // Only the report is cached; printer form edits need not repeat topology.
    const topologyReports = new WeakMap();
    function reportTopology(source, label, line) {
      if (!topologyReports.has(source)) {
        try { topologyReports.set(source, inspectPhotoStlTopology(source)); }
        catch { topologyReports.set(source, null); }
      }
      const report = topologyReports.get(source);
      if (!report) throw new RangeError('STL topology unavailable');
      line(t(label) + t(report.edgeCheckPassed ? 'Controllo dei bordi superato' : 'Problemi nei bordi o nelle facce') +
        ' (' + report.triangles + ' ' + t('triangoli') + '): ' +
        report.openEdges + ' ' + t('bordi aperti') + ', ' +
        report.nonManifoldEdges + ' ' + t('bordi non-manifold') + ', ' +
        report.inconsistentEdges + ' ' + t('orientamento incoerente') + ', ' +
        report.degenerateFaces + ' ' + t('facce degeneri') + '.');
      return report;
    }
    function updatePrintReport() {
      clearFit();
      clearAuditSources();
      printReport.replaceChildren();
      // Every profile edit invalidates the previous reinforced artifact.
      // Keep the exact original photo STL downloadable even if validation
      // or analysis of the current printer settings fails.
      if (printParameters instanceof ArrayBuffer) setProfileDownload(printParameters);
      if (!printParameters || !printForm.checkValidity()) return;
      const nozzleMm = printForm.querySelector('[data-nozzle]').valueAsNumber;
      const layerMm = printForm.querySelector('[data-layer]').valueAsNumber;
      const bedMm = [...printForm.querySelectorAll('[data-bed]')].map(field => field.valueAsNumber);
      const material = printForm.querySelector('[data-material]').value;
      if (printParameters instanceof ArrayBuffer) {
        const line = text => {
          const item = document.createElement('li');
          item.textContent = text;
          printReport.append(item);
        };
        line(t('Il controllo dei bordi non certifica la stampabilità. Spessori minimi, vertici non-manifold e autointersezioni non verificati; controlla il file nello slicer.'));
        let fit, topology;
        // Topology diagnostics must not remove the independently available
        // original size/fit path if a report is unavailable.
        try { topology = reportTopology(printParameters, 'Modello originale: ', line); }
        catch { line(t('Controllo dei bordi non verificato per questo STL; il risultato geometrico non prova la chiusura.')); }
        try { fit = fitPhotoStl(printParameters,bedMm); }
        catch {
          line(t('Analisi geometrica non disponibile per questo STL. Il file originale resta disponibile.'));
          return;
        }
        auditPanel.querySelector('[data-check-nozzle]').value=String(nozzleMm);
        function preparePrint(mesh,label) {
          addAuditSource(String(sources.size+1),label,mesh);
          const fr = language === 'fr';
          let result;
          try { result = reinforcePhotoStl(mesh,nozzleMm); }
          catch {
            line(label + t('Analisi geometrica non disponibile per questo STL. Il file originale resta disponibile.'));
            return mesh;
          }
          const {before,after,copy} = result;
          if (!before.samples) {
            line(label + (fr ? 'Échantillonnage insuffisant.' : 'Campionamento insufficiente.'));
            return mesh;
          }
          line(label + (fr ? 'Minimum horizontal estimé : ' : 'Minimo orizzontale stimato: ') +
            before.minimum.toFixed(3) + ' mm · ' + before.thin +
            (fr ? ' échantillons sous le diamètre de buse.' : ' campioni sotto il diametro ugello.'));
          if (copy) {
            line(label + (fr ? 'Renfort local automatique dans le STL téléchargé. Minimum estimé : ' :
              'Rinforzo locale automatico nello STL scaricato. Minimo stimato: ') +
              after.minimum.toFixed(3) + ' mm.');
          } else if (before.thin) {
            line(label + (fr ? 'Renfort impossible, vérifiez dans le trancheur.' :
              'Rinforzo non riuscito, verifica nello slicer.'));
          }
          return copy || mesh;
        }
        const {size,scale,copy,overhang,contact,volume} = fit;
        const original = preparePrint(printParameters,t('Modello originale: '));
        setProfileDownload(original);
        if (original !== printParameters) {
          thinLink.href = URL.createObjectURL(new Blob([printParameters],{type:'model/stl'}));
          thinLink.hidden = false;
          thinLink.textContent = language === 'fr' ? 'Télécharger l’original sans renfort' : 'Scarica originale senza rinforzo';
        }
        if (topology?.edgeCheckPassed) line('Volume geometrico ' + (volume/1000).toFixed(1) + ' cm³. Verifica il consumo effettivo nello slicer.');
        else if (topology) line(t('Volume non affidabile: il controllo dei bordi o delle facce ha rilevato problemi.'));
        else line(t('Volume non verificato: controllo dei bordi indisponibile.'));
        if (copy) {
          line('Il modello originale supera il piano. Copia al ' + (100*scale).toFixed(1) +
               '% con margine del 2%: ' + size.map(n => (scale*n).toFixed(1)).join(' × ') + ' mm.');
          fitDownload.href = URL.createObjectURL(new Blob([preparePrint(copy,language === 'fr' ? 'Copie réduite : ' : 'Copia in scala: ')],{type:'model/stl'}));
          fitDownload.hidden = false;
        } else line(t('Compatibile con il volume scelto.'));
        if (basedSource) {
          try {
          const base = fitPhotoStl(basedSource,bedMm);
          if (base.contact > contact) {
            try { reportTopology(basedSource, 'Copia con base (prima della scala): ', line); }
            catch { line(t('Controllo dei bordi non verificato per la copia con base.')); }
            const printableBase = preparePrint(base.copy || basedSource,language === 'fr' ? 'Avec socle : ' : 'Con base: ');
            baseDownload.href = URL.createObjectURL(new Blob([printableBase],{type:'model/stl'}));
            baseDownload.hidden = false;
            baseDownload.textContent = 'Scarica STL con base · ' + (base.size[2]*base.scale).toFixed(1) + ' mm totali';
            line('Base integrata compresa nell’altezza. Appoggio stimato ' +
              Math.round(base.contact*base.scale**2) + ' mm². La figura è ridotta per lasciare spazio alla base.');
          }
          } catch { line(t('Analisi della copia con base non disponibile.')); }
        }
        if (overhang) line('Sbalzi oltre 45°. Verifica i supporti nello slicer.');
        if (contact*scale*scale < 0.01*size[0]*size[1]*scale*scale) line('Appoggio ridotto. Valuta una base o un brim.');
        return;
      }
      const result = checkOpenBoxFdm(printParameters, { bedMm, nozzleMm, layerMm, material });
      for (const message of [
        result.fitsVolume ? t("Compatibile con il volume scelto.") : t("La scatola supera il volume scelto."),
        result.wallMeetsMinimum ? t("Pareti compatibili con la soglia di due diametri ugello.") : t("Pareti sotto la soglia di due diametri ugello."),
        result.floorMeetsMinimum ? t("Fondo compatibile con la soglia di tre strati.") : t("Fondo sotto la soglia di tre strati."),
      ]) {
        const item = document.createElement('li');
        item.textContent = message;
        printReport.append(item);
      }
    }
    printForm.addEventListener('input', updatePrintReport);
    printForm.addEventListener('submit', event => event.preventDefault());

    function endpoint(file, revisionId) {
      const query = new URLSearchParams({ projectId, file });
      if (revisionId) query.set('revisionId', revisionId);
      return '/api/cantiere/cad/revision?' + query;
    }

    async function read(file, revisionId) {
      const response = await fetch(endpoint(file, revisionId), {
        redirect: 'error', cache: 'no-store', signal: requests.signal,
      });
      if (!response.ok) throw new Error('CAD resource unavailable');
      return response;
    }

    const show = (source, localVolume = false) => {
      this.disposePreview = mountStudioStlPreview(canvas, source, status, localVolume);
      canvas.hidden = false;
    };
    let generatedHere=false;
    const reset = () => {
      generatedHere=false;
      clearProfileDownload();
      this.disposePreview?.();
      canvas.hidden = true;
      useRevision.hidden = true;
      printPanel.hidden = true;
      printParameters = null;
      clearAuditSources();
      for (const link of links) link.hidden = true;
      return ++loadNumber;
    };

    const selectRevision = async () => {
      const version = reset();
      const revisionId = history.value;
      const revision = revisionsById.get(revisionId);
      const parameters = revision?.parameters;
      shape.value = parameters?.baseWidth ? 'tapered' : 'box';
      updateShape();
      review.hidden = true;
      confirmed.checked = false;
      manuallyEntered.clear();
      estimatedFields.clear();
      for (const axis of revision?.photoEstimates ?? []) {
        if (Number.isFinite(parameters?.[axis])) estimatedFields.set(axis, parameters[axis]);
      }
      showEstimateNote();
      setTextCommand(true);
      for (const field of fields.querySelectorAll('input[name]')) {
        if (Number.isFinite(parameters?.[field.name])) field.value = parameters[field.name];
      }
      status.textContent = t("Caricamento della revisione…");
      try {
        const response = await read('stl', revisionId);
        const source = await response.arrayBuffer();
        if (version !== loadNumber || requests.signal.aborted) return;
        show(source);
        useRevision.hidden = revisionId === activeRevisionId;
        printPanel.hidden = !parameters;
        printParameters = parameters;
        updatePrintReport();
        for (const link of links) {
          link.href = endpoint(link.dataset.file, revisionId);
          link.hidden = false;
        }
      } catch {
        if (version === loadNumber && !requests.signal.aborted) {
          status.textContent = t("Impossibile aprire la revisione CAD.");
        }
      }
    };

    const form = root.querySelector('form');
    const fields = form.querySelector('fieldset');
    const approvedGeometry = this.getAttribute('approved-geometry');
    if (approvedGeometry) fields.hidden = true;
    const shape = form.querySelector('[data-cad-shape]');
    const tapered = form.querySelector('[data-tapered]');
    function updateShape() {
      tapered.hidden = tapered.disabled = shape.value !== 'tapered';
    }
    shape.addEventListener('change', () => {
      updateShape();
      confirmed.checked = false;
    });
    const edit = form.querySelector('[data-edit]');
    const instructionField = edit.querySelector('input');
    const projectDescription = this.getAttribute('project-description') ?? '';
    const entry=root.querySelector('[data-entry]');
    const briefPanel=entry.querySelector('[data-brief-panel]');
    const photoEntry=root.querySelector('[data-photo]');
    const jump=target=>target.scrollIntoView({block:'start'});

    const photoMode=()=>{
      briefPanel.hidden=true;
      photoEntry.hidden=false;
      photoEntry.open=true;
      const auto=photoEntry.querySelector('[data-auto-photo]');
      auto.open=true;
      jump(auto);
      return auto;
    };
    let ready;
    const startBrief=()=>{
      if(!ready) ready=import('./studio_3d_brief.mjs').then(({mountBrief})=>{
        if(requests.signal.aborted) return;
        mountBrief(entry,{language,description:projectDescription,signal:requests.signal,
          onReset:()=>{if(generatedHere){reset();generatedHere=false;}},
          onPhoto:photoMode,
          onCad:value=>{
            instructionField.value=value.slice(0,instructionField.maxLength);
            instructionField.dispatchEvent(new Event('input',{bubbles:true}));
            jump(form);
            instructionField.focus();
          },
          onReady:mesh=>{
            reset();
            generatedHere=true;
            history.selectedIndex=-1;
            show(mesh,true);
            profileDownload.download='aivexus.stl';
            profileDownload.textContent=local('Scarica STL','Télécharger le STL');
            setProfileDownload(mesh);
            profileDownload.hidden=false;
            addAuditSource('brief',local('STL dalla descrizione','STL depuis la description'),mesh);
            jump(profileDownload);
          }});
      }).catch(()=>{
        ready=null;
        entry.querySelector('[data-brief-note]').textContent=local('Ricarica lo Studio per attivare il disegno locale.','Rechargez le studio pour activer le dessin local.');
      });
      return ready;
    };
    entry.querySelector('[data-start-text]').onclick=()=>{
      briefPanel.hidden=false;
      photoEntry.open=false;
      void startBrief();
      briefPanel.querySelector('textarea').focus();
    };
    entry.querySelector('[data-public-library]').addEventListener('toggle',event=>{
      if(event.target.open) void startBrief();
    });
    entry.querySelector('[data-start-photo]').onclick=()=>{
      const auto=photoMode();
      auto.querySelector('input[multiple]').focus();
    };
    entry.querySelector('[data-start-file]').onclick=()=>{
      auditPanel.open=true;
      jump(auditPanel);
      auditStl.click();
    };
    entry.querySelector('[data-start-fdm]').onclick=()=>{auditPanel.open=true;jump(auditPanel);};
    function setTextCommand(hasRevision) {
      edit.hidden = false;
      edit.querySelector('[data-instruction-label]').textContent = hasRevision ? t("Modifica della revisione") : t("Descrizione quotata");
      edit.querySelector('[data-apply]').textContent = hasRevision ? t("Applica modifica") : t("Genera da descrizione");
      instructionField.placeholder = hasRevision
        ? t("Allarga la scatola di 10 mm")
        : t("Scatola aperta 80×60×30 mm, pareti 2 mm, fondo 3 mm");
    }
    const refresh = form.querySelector('[data-refresh]');
    const jobStatus = form.querySelector('[data-job]');
    const jobProgress = form.querySelector('[data-job-progress]');
    let verifiedJob = false;
    const estimateNote = form.querySelector('[data-estimate-note]');
    const estimatedFields = new Map();
    const manuallyEntered = new Set();
    const review = form.querySelector('[data-photo-review]');
    const question = review.querySelector('[data-photo-question]');
    const confirmed = review.querySelector('[data-photo-confirm]');
    const dimensionLabels = { width: t("larghezza"), depth: t("profondità"), height: t("altezza"),
      wall: t("spessore delle pareti"), floor: t("spessore del fondo") };
    function reviewPhotoDimensions() {
      const missing = Object.keys(dimensionLabels).filter(axis =>
        !estimatedFields.has(axis) && !manuallyEntered.has(axis));
      question.textContent = missing.length
        ? t("Puoi indicare queste misure in millimetri? ") + missing.map(axis => dimensionLabels[axis]).join(', ') + '.'
        : t("Puoi confermare le quote qui sopra prima che generi il modello?");
      confirmed.disabled = missing.length > 0;
      return missing.length === 0 && confirmed.checked;
    }
    const axisLabels = { width: t("larghezza"), depth: t("profondità"), height: t("altezza"), wall: t("parete") };
    const storageKey = 'aivexus.cad.pending.' + projectId;
    let pending;
    let busy = false;
    let historyReady = false;
    let resuming = false;
    let autoPolls = 0;
    let pollTimer;
    requests.signal.addEventListener('abort', () => clearTimeout(pollTimer), { once: true });

    function showEstimateNote() {
      estimateNote.hidden = !estimatedFields.size;
      estimateNote.textContent = [...estimatedFields].map(([axis, value]) =>
        axisLabels[axis] + ': ' + value + ' mm (stima da foto)').join(' · ');
    }

    fields.addEventListener('input', event => {
      const field = event.target;
      if (!Object.hasOwn(dimensionLabels, field.name)) return;
      if (estimatedFields.delete(field.name)) showEstimateNote();
      if (field.value && field.validity.valid) manuallyEntered.add(field.name);
      else manuallyEntered.delete(field.name);
      if (!review.hidden) {
        confirmed.checked = false;
        reviewPhotoDimensions();
      }
    });

    function remember(value) {
      pending = value;
      try {
        if (value) sessionStorage.setItem(storageKey, JSON.stringify(value));
        else sessionStorage.removeItem(storageKey);
      } catch { /* workflow remains available in memory */ }
      updateControls();
    }

    function updateControls() {
      fields.disabled = busy || resuming || Boolean(pending) || !historyReady;
      refresh.hidden = !pending && historyReady;
      refresh.disabled = busy || resuming;
      refresh.textContent = pending ? t("Aggiorna generazione") : t("Riprova a caricare le revisioni");
      jobProgress.hidden = !(busy || pending?.submitted || verifiedJob);
      if (verifiedJob) jobProgress.value = 1;
      else jobProgress.removeAttribute('value');
    }

    async function runJob(action) {
      if (busy || !pending) return;
      busy = true;
      verifiedJob = false;
      updateControls();
      try {
        const { revisionId, parameters, photoEstimates, instruction, baseRevisionId, geometry } = pending;
        const request = action === 'start'
          ? { action, projectId, revisionId, baseRevisionId, ...(geometry ? { geometry } : instruction ? { instruction } : { parameters, photoEstimates }) }
          : { action, projectId, revisionId };
        const response = await fetch('/api/cantiere/cad/job', {
          method: 'POST', redirect: 'error', cache: 'no-store', signal: requests.signal,
          headers: { 'content-type': 'application/json' }, body: JSON.stringify(request),
        });
        if (requests.signal.aborted) return;
        if (!response.ok) {
          if ([400, 401, 403, 404, 409, 429].includes(response.status)) remember(null);
          const { error } = await response.json().catch(() => ({}));
          if (error === 'studio_daily_quota_exceeded') {
            jobStatus.textContent = t("Quota CAD giornaliera esaurita. Riprova dopo mezzanotte (ora di Parigi).");
            return;
          }
          if (response.status === 401 || response.status === 403) {
            jobStatus.textContent = t("Generazione CAD non autorizzata per questo account.");
            return;
          }
          if (error === 'unsupported_cad_description') {
            jobStatus.textContent = t("Indica larghezza, profondità, altezza, pareti e fondo in millimetri.");
            return;
          }
          if (error === 'unsupported_cad_instruction') {
            jobStatus.textContent = t("Modifica non riconosciuta. Prova «Allarga la scatola di 10 mm».");
            return;
          }
          throw new Error('CAD job unavailable');
        }
        const { status: state } = await response.json();
        switch (state) {
          case 'verified':
            remember(null);
            verifiedJob = true;
            jobStatus.textContent = t("Revisione CAD verificata.");
            instructionField.value = '';
            try { await persistRevision(revisionId); } catch {
              if (requests.signal.aborted) return;
              jobStatus.textContent = t("Revisione verificata. Impossibile impostarla come attiva.");
            }
            await loadHistory(revisionId);
            break;
          case 'submitted':
          case 'dispatching':
            remember({ ...pending, submitted: true });
            jobStatus.textContent = t("Generazione CAD in corso. Usa Aggiorna generazione per verificarne l’esito.");
            break;
          case 'failed':
          case 'review_required':
            remember(null);
            jobStatus.textContent = state === 'failed'
              ? t("Generazione CAD non riuscita.") : t("Impossibile confermare l’avvio della generazione.");
            break;
          default:
            throw new Error('Invalid CAD job status');
        }
      } catch {
        if (!requests.signal.aborted) jobStatus.textContent = t("Generazione CAD non disponibile. Riprova tra poco.");
      } finally {
        busy = false;
        updateControls();
      }
    }

    async function recoverCadJob() {
      if (pending) return;
      resuming = true;
      updateControls();
      try {
        const response = await fetch('/api/cantiere/cad/job', {
          method: 'POST', redirect: 'error', cache: 'no-store', signal: requests.signal,
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ action: 'resume', projectId }),
        });
        if (!response.ok) return;
        const { activeJob } = await response.json();
        if (!activeJob || requests.signal.aborted || pending) return;
        remember({ revisionId: activeJob.revisionId, submitted: true });
        jobStatus.textContent = t("Generazione CAD recuperata. Usa Aggiorna generazione per verificarne l’esito.");
      } catch { /* a temporary read error must not submit a new job */ }
      finally {
        resuming = false;
        updateControls();
      }
    }

    async function persistRevision(revisionId) {
      const response = await fetch('/api/cantiere/cad/job', {
        method: 'POST', redirect: 'error', cache: 'no-store', signal: requests.signal,
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ action: 'select', projectId, revisionId }),
      });
      if (!response.ok) throw new Error('CAD selection unavailable');
      activeRevisionId = revisionId;
    }

    async function loadHistory(selectedId) {
      const { revisions } = await (await read('history')).json();
      if (requests.signal.aborted) return;
      activeRevisionId = revisions.find(revision => revision.selected)?.revisionId ?? revisions[0]?.revisionId;
      revisionsById = new Map(revisions.map(revision => [revision.revisionId, revision]));
      history.replaceChildren(...revisions.map(({ revisionId, revisionNumber }) =>
        new Option(t("Revisione ") + revisionNumber, revisionId)));
      history.parentElement.hidden = !revisions.length;
      historyReady = true;
      setTextCommand(Boolean(revisions.length));
      if (!revisions.length && !instructionField.value && projectDescription.length <= instructionField.maxLength) {
        instructionField.value = projectDescription;
      }
      updateControls();
      if (revisions.length && (selectedId || !loadNumber)) {
        history.value = selectedId ?? activeRevisionId;
        await selectRevision();
      } else if (loadNumber) {
        history.selectedIndex = -1;
      }
    }

    if (projectId) {
      const photoDraft = /\b(?:da (?:una |più )?foto(?:grafi[ae])?|dalle foto|from (?:a )?photos?|from photographs?|depuis (?:une )?photo|Getty Museum)\b/i.test(projectDescription);
      // A Fold-specific pilot is not the generic 3D entry point.
      if (!approvedGeometry && !photoDraft && /\b(?:z[\s-]*fold|galaxy\s+fold)(?:\d{1,2})?\b/i.test(projectDescription)) {
        void mountPhoneStandPilot(root.querySelector('[data-phone-stand-pilot]'),
          projectDescription, language, requests.signal);
      }
      form.hidden = false;
      const photoPanel = root.querySelector('[data-photo]');
      photoPanel.hidden = false;
      const startPhoto = mountStudioPhotoMeasurement(photoPanel, (axis, estimate) => {
        const field = fields.elements.namedItem(axis);
        if (!field || fields.disabled) return false;
        field.value = estimate;
        estimatedFields.set(axis, estimate);
        confirmed.checked = false;
        reviewPhotoDimensions();
        showEstimateNote();
      }, requests.signal, () => {
        review.hidden = false;
        confirmed.checked = false;
        reviewPhotoDimensions();
      }, (source, filename = 'sagoma.stl', based = null) => {
        reset();
        history.selectedIndex = -1;
        show(source, filename === 'volume-da-foto.stl');
        profileDownload.download = filename;
        profileDownload.textContent = filename === 'sagoma.stl' ? 'Scarica STL della sagoma' : 'Scarica STL del volume';
        setProfileDownload(source);
        profileDownload.hidden = false;
        if (filename === 'volume-da-foto.stl') {
          basedSource = based;
          printParameters = source;
          printPanel.hidden = false;
          printPanel.open = true;
          updatePrintReport();
        }
      }, t, projectDescription, () => loadNumber, () => {
        if (profileDownload.hidden) return;
        reset();
        status.textContent = '';
        root.querySelector('[data-brief-note]').textContent = '';
      });
      // Local photography remains usable even when revision history is not.
      if (photoDraft && !approvedGeometry) {
        photoMode();
        startPhoto?.(projectDescription);
      } else if(!approvedGeometry && /\b(?:z[\s-]*fold|galaxy\s+fold)/i.test(projectDescription)) {
        briefPanel.hidden=true;
      } else if(!approvedGeometry && projectDescription.trim()) {
        briefPanel.hidden=false;
        void startBrief();
      }
      try { pending = JSON.parse(sessionStorage.getItem(storageKey)); } catch { /* browser storage optional */ }
      updateControls();
      history.addEventListener('change', selectRevision);
      useRevision.addEventListener('click', async () => {
        const revisionId = history.value;
        if (!revisionId) return;
        useRevision.disabled = true;
        try {
          await persistRevision(revisionId);
          useRevision.hidden = history.value === revisionId;
          jobStatus.textContent = t("Revisione attiva salvata.");
        } catch {
          if (!requests.signal.aborted) jobStatus.textContent = t("Impossibile salvare la revisione attiva.");
        } finally {
          useRevision.disabled = false;
        }
      });
      form.addEventListener('submit', event => {
        event.preventDefault();
        if (busy || resuming || pending || !historyReady) return;
        const baseRevisionId = history.value || history.options[0]?.value || null;
        if (!baseRevisionId && event.submitter?.hasAttribute('data-apply') &&
            startPhoto?.(instructionField.value.trim())) return;
        if (!review.hidden && !reviewPhotoDimensions()) {
          jobStatus.textContent = t("Completa e conferma le quote della fotografia.");
          return;
        }
        const isEdit = event.submitter?.hasAttribute('data-apply');
        const instruction = instructionField.value.trim();
        if (isEdit && shape.value === 'tapered' && !baseRevisionId) {
          jobStatus.textContent = t("Inserisci le quote del contenitore e scegli Genera revisione CAD.");
          return;
        }
        if (isEdit && !review.hidden) {
          jobStatus.textContent = t("Per usare le quote della fotografia, scegli Genera revisione CAD.");
          return;
        }
        if (isEdit && !instruction) {
          jobStatus.textContent = t("Inserisci una descrizione quotata o una modifica della revisione.");
          return;
        }
        const input = isEdit ? { instruction } : {
          parameters: Object.fromEntries([...new FormData(form)].map(([name, value]) => [name, Number(value)])),
          photoEstimates: [...estimatedFields.keys()],
        };
        remember({ revisionId: crypto.randomUUID(), baseRevisionId, ...input });
        void runJob('start');
      });
      async function refreshHistory() {
        try {
          await loadHistory();
        } catch {
          if (!loadNumber && !requests.signal.aborted) status.textContent = t("Cronologia delle revisioni non disponibile. Verifica accesso e connessione, poi riprova.");
        } finally { updateControls(); }
      }
      refresh.addEventListener('click', () => {
        if (pending) void runJob(pending.submitted ? 'collect' : 'start');
        else void refreshHistory();
      });
      if (approvedGeometry) {
        void (async () => {
          await recoverCadJob();
          await refreshHistory();
          if (!pending && historyReady && !requests.signal.aborted) {
            remember({ revisionId: crypto.randomUUID(), baseRevisionId: activeRevisionId ?? null, geometry: approvedGeometry });
            await runJob('start');
          }
        })();
      } else {
        void Promise.all([recoverCadJob(), refreshHistory()]).then(() => {
          if (!requests.signal.aborted && historyReady && !pending && !busy && !history.options.length) {
            startPhoto?.(projectDescription, true);
          }
        });
      }
    }
    canvas.hidden = true;
    input.addEventListener('change', async () => {
      const file = input.files[0];
      history.selectedIndex = -1;
      const version = reset();
      status.textContent = '';
      if (!file) return;
      try {
        if (file.size > 131072) throw new Error('STL too large');
        const source = await file.arrayBuffer();
        if (version !== loadNumber || requests.signal.aborted) return;
        show(source);
      } catch {
        if (version === loadNumber && !requests.signal.aborted) status.textContent = t("Impossibile leggere il file STL ASCII.");
      }
    });
  }

  disconnectedCallback() {
    this.requests?.abort();
    this.disposePreview?.();
  }
}

customElements.define('aivexus-stl-preview', AivexusStlPreview);
