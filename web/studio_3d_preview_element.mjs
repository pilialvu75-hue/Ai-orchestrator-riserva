import { checkOpenBoxFdm } from './studio_3d_fdm.mjs';
import { mountStudioPhotoMeasurement } from './studio_3d_photo.mjs';
import { mountStudioStlPreview } from './studio_3d_preview.mjs';

const french = Object.freeze({
  "Apertura della foto sul telefono…": "Ouverture de la photo sur le téléphone…",
  "Foto pronta. Rileva il contorno o tocca l’immagine per segnarlo.": "Photo prête. Détectez le contour ou touchez l’image pour le tracer.",
  "La foto resta nel browser: per aprirla non serve la rete.": "La photo reste dans le navigateur : pas besoin de connexion pour l’ouvrir.",
  "Formato non supportato. Scegli una foto JPG, PNG o WebP.": "Format non pris en charge. Choisissez une photo JPG, PNG ou WebP.",
  "File troppo grande. Scegli una foto fino a 8 MB.": "Fichier trop volumineux. Choisissez une photo de 8 Mo maximum.",
  "La foto supera 24 megapixel. Scegli una copia a risoluzione più bassa.": "La photo dépasse 24 mégapixels. Choisissez une copie de résolution inférieure.",
  "Impossibile aprire questa foto sul telefono. Prova con un’altra foto.": "Impossible d’ouvrir cette photo sur le téléphone. Essayez une autre photo.",

  "Scatola aperta · misure in mm": "Boîte ouverte · dimensions en mm",
  "La descrizione salvata è già qui. Genera il modello o aggiungi le quote mancanti.": "Votre description est déjà reprise ici. Générez le modèle ou complétez les dimensions manquantes.",
  "Inserisci le misure manualmente": "Saisir les dimensions manuellement",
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
  "Dai spessore a una sagoma piatta": "Donner de l’épaisseur à un contour plat",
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
  "Per esempio, crea una targhetta da una foto frontale. Rileva o segna il contorno, poi indica larghezza e spessore. Non ricostruisce oggetti come sedie.": "Par exemple, créez une plaque à partir d’une photo de face. Détectez ou tracez le contour, puis indiquez la largeur et l’épaisseur. Ce mode ne reconstruit pas les objets comme les chaises.",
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
  "Questo percorso genera una scatola aperta. Indica larghezza, profondità, altezza, pareti e fondo in millimetri.": "Ce mode génère une boîte ouverte. Indiquez la largeur, la profondeur, la hauteur, ainsi que l’épaisseur des parois et du fond. Exemple : Boîte ouverte 80 × 60 × 30 mm, parois 2 mm, fond 3 mm.",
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
  "Accorcia la descrizione a 300 caratteri, mantenendo le misure.": "Ramenez la description à 300 caractères en conservant les dimensions.",
  "Inserisci le quote del contenitore e scegli Genera revisione CAD.": "Saisissez les dimensions du bac, puis sélectionnez Générer avec ces dimensions.",
  "Per usare le quote della fotografia, scegli Genera revisione CAD.": "Pour utiliser les mesures de la photo, sélectionnez Générer avec ces dimensions.",
  "Inserisci una descrizione quotata o una modifica della revisione.": "Saisissez une description avec les dimensions ou une modification de la version.",
  "Cronologia delle revisioni non disponibile. Verifica accesso e connessione, poi riprova.": "Historique indisponible. Vérifiez votre accès et votre connexion, puis réessayez.",
  "Impossibile leggere il file STL ASCII.": "Impossible de lire le fichier STL ASCII."
});

class AivexusStlPreview extends HTMLElement {
  connectedCallback() {
    const root = this.shadowRoot ?? this.attachShadow({ mode: 'open' });
    const language = this.getAttribute('project-lang') ?? 'it';
    const t = text => language === 'fr' ? (french[text] ?? text) : text;
    root.innerHTML = `
      <style>
        :host { display: block; overflow: auto; color: #e5edf5; background: #111822; font: 16px system-ui; }
        section { box-sizing: border-box; max-width: 900px; margin: auto; padding: 16px; }
        output { display: block; min-height: 1.5em; margin: 12px 0; }
        fieldset { min-width: 0; display: flex; flex-wrap: wrap; gap: 12px; margin-bottom: 12px; }
        [data-edit], [data-manual], [data-description-guide] { width: 100%; }
        textarea { box-sizing: border-box; display: block; width: 100%; font: inherit; margin: 6px 0; }
        [data-manual] label { display: inline-block; margin: 6px; }
        input[type=number] { width: 5em; }
        fieldset[hidden] { display: none; }
        canvas[hidden] { display: none; }
        [data-photo] input[type=file] { display: block; max-width: 100%; }
        [data-photo] button { margin: 4px 0; min-height: 36px; }
        [data-photo] canvas { width: auto; max-width: 100%; max-height: 45vh; max-height: 45dvh; touch-action: auto; }
        canvas { width: 100%; height: auto; display: block; touch-action: none; }
      </style>
      <section>
        <h2 data-project-title hidden></h2>
        <form hidden>
          <fieldset>
            <legend>${t("Scatola aperta · misure in mm")}</legend>
            <p data-description-guide hidden>${t("La descrizione salvata è già qui. Genera il modello o aggiungi le quote mancanti.")}</p>
            <div data-edit hidden>
              <label><span data-instruction-label>${t("Descrizione quotata")}</span>
                <textarea data-instruction rows="3" maxlength="300"></textarea>
              </label>
              <button type="submit" data-apply formnovalidate>${t("Genera da descrizione")}</button>
            </div>
            <details data-manual>
              <summary>${t("Inserisci le misure manualmente")}</summary>
              <label>${t("Forma")} <select data-cad-shape><option value="box">${t("Scatola dritta")}</option><option value="tapered">${t("Contenitore rastremato")}</option></select></label>
              <fieldset data-tapered hidden disabled>
                <legend>${t("Base esterna e angoli")}</legend>
                <label>${t("Larghezza base")} <input name="baseWidth" type="number" min="0.1" step="any" required></label>
                <label>${t("Profondità base")} <input name="baseDepth" type="number" min="0.1" step="any" required></label>
                <label>${t("Raggio angoli")} <input name="cornerRadius" type="number" min="0.1" step="any" required></label>
              </fieldset>
              <label>${t("Larghezza")} <input name="width" type="number" min="0.1" max="500" step="any" value="80" required></label>
              <label>${t("Profondità")} <input name="depth" type="number" min="0.1" max="500" step="any" value="60" required></label>
              <label>${t("Altezza")} <input name="height" type="number" min="0.1" max="500" step="any" value="30" required></label>
              <label>${t("Parete")} <input name="wall" type="number" min="0.1" max="500" step="any" value="2" required></label>
              <label>${t("Fondo")} <input name="floor" type="number" min="0.1" max="500" step="any" value="3" required></label>
              <button type="submit">${t("Genera revisione CAD")}</button>
            </details>
          </fieldset>
          <p data-estimate-note hidden></p>
          <div data-photo-review hidden>
            <p data-photo-question aria-live="polite"></p>
            <label><input type="checkbox" data-photo-confirm> ${t("Confermo le quote della scatola")}</label>
          </div>
          <button type="button" data-refresh hidden>${t("Aggiorna generazione")}</button>
          <progress data-job-progress aria-label="${t("Avanzamento generazione CAD")}" max="1" hidden></progress>
          <output data-job role="status"></output>
        </form>
        <label hidden>${t("Revisione salvata")} <select data-cad-history></select></label>
        <button type="button" data-select hidden>${t("Imposta come revisione attiva")}</button>
        <a data-file="stl" hidden>${t("Scarica STL")}</a> <a data-file="scad" hidden>${t("Scarica SCAD")}</a>
        <a data-profile-download download="sagoma.stl" hidden>${t("Scarica STL della sagoma")}</a>
        <label>${t("File STL")} <input type="file" accept=".stl,model/stl"></label>
        <output role="status"></output>
        <canvas width="800" height="560" tabindex="0" aria-label="${t("Anteprima 3D")}"
          aria-describedby="controls"></canvas>
        <details data-photo hidden>
          <summary>${t("Stima da fotografia")}</summary>
          <p data-photo-measure data-photo-guide role="status"></p>
          <label><input type="checkbox" data-photo-profile-mode> ${t("Dai spessore a una sagoma piatta")}</label>
          <label data-photo-measure>${t("Angolazione")} <select data-photo-view>
            <option value="front">${t("Frontale")}</option><option value="side">${t("Laterale")}</option><option value="top">${t("Superiore")}</option>
          </select></label>
          <p data-photo-measure>${t("Usa una foto frontale e un riferimento sullo stesso piano. La foto resta nel browser.")}</p>
          <label>${t("Foto")} <input data-photo-file type="file" accept="image/jpeg,image/png,image/webp"></label>
          <small>${t("La foto resta nel browser: per aprirla non serve la rete.")}</small>
          <output data-photo-status role="status"></output>
          <label data-photo-measure>${t("Riferimento (mm)")} <input data-photo-reference type="number" min="0.1" step="any"></label>
          <label data-photo-measure>${t("Dimensione")} <select data-photo-axis>
            <option value="width">${t("Larghezza")}</option><option value="depth" disabled>${t("Profondità")}</option>
            <option value="height">${t("Altezza")}</option><option value="wall" disabled>${t("Parete")}</option>
          </select></label>
          <button type="button" data-photo-measure data-photo-detect>${t("Rileva contorno")}</button>
          <button type="button" data-photo-reset>${t("Azzera punti")}</button>
          <button type="button" data-photo-measure data-photo-apply disabled>${t("Usa stima nel progetto")}</button>
          <div data-photo-profile hidden>
            <p>${t("Per esempio, crea una targhetta da una foto frontale. Rileva o segna il contorno, poi indica larghezza e spessore. Non ricostruisce oggetti come sedie.")}</p>
            <button type="button" data-profile-detect>${t("Rileva sagoma")}</button>
            <label>${t("Larghezza reale (mm)")} <input data-profile-width type="number" min="0.1" max="500" step="any"></label>
            <label>${t("Spessore (mm)")} <input data-profile-thickness type="number" min="0.1" max="500" step="any"></label>
            <button type="button" data-profile-generate>${t("Genera STL da sagoma")}</button>
          </div>
          <canvas hidden aria-label="${t("Foto da misurare")}"></canvas>
        </details>
        <details data-fdm hidden>
          <summary>${t("Controlli di stampa FDM")}</summary>
          <form data-fdm-profile>
            <label>${t("Volume X")} <input data-bed type="number" min="1" max="2000" step="any" value="220" required></label>
            <label>Y <input data-bed type="number" min="1" max="2000" step="any" value="220" required></label>
            <label>Z <input data-bed type="number" min="1" max="2000" step="any" value="250" required></label>
            <label>${t("Ugello")} <input data-nozzle type="number" min="0.1" max="3" step="any" value="0.4" required></label>
            <label>${t("Altezza strato")} <input data-layer type="number" min="0.05" max="3" step="any" value="0.2" required></label>
            <label>${t("Materiale")} <select data-material><option>PLA</option><option>PETG</option><option>ABS</option></select></label>
          </form>
          <ul data-fdm-report aria-live="polite"></ul>
        </details>
        <p id="controls">${t("Trascina per ruotare, usa Maiusc per spostare la vista. Usa la rotella o i tasti + e − per lo zoom.")}</p>
      </section>
    `;
    root.querySelector('section').lang = language === 'fr' ? 'fr' : 'it';
    const input = root.querySelector('input[accept=".stl,model/stl"]');
    const status = root.querySelector('output:not([data-job]):not([data-photo-status])');
    const canvas = root.querySelector('canvas');
    const history = root.querySelector('[data-cad-history]');
    const useRevision = root.querySelector('[data-select]');
    let activeRevisionId;
    let revisionsById = new Map();
    const projectId = this.getAttribute('project-id');
    const requests = new AbortController();
    this.requests = requests;
    let loadNumber = 0;
    const links = root.querySelectorAll('a[data-file]');
    const profileDownload = root.querySelector('[data-profile-download]');
    const clearProfileDownload = () => {
      if (profileDownload.hasAttribute('href')) URL.revokeObjectURL(profileDownload.href);
      profileDownload.removeAttribute('href');
      profileDownload.hidden = true;
    };
    requests.signal.addEventListener('abort', clearProfileDownload, { once: true });
    const printPanel = root.querySelector('[data-fdm]');
    const printForm = printPanel.querySelector('form');
    const printReport = printPanel.querySelector('ul');
    let printParameters;
    function updatePrintReport() {
      printReport.replaceChildren();
      if (!printParameters || !printForm.checkValidity()) return;
      const nozzleMm = printForm.querySelector('[data-nozzle]').valueAsNumber;
      const layerMm = printForm.querySelector('[data-layer]').valueAsNumber;
      const bedMm = [...printForm.querySelectorAll('[data-bed]')].map(field => field.valueAsNumber);
      const material = printForm.querySelector('[data-material]').value;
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

    const show = source => {
      this.disposePreview = mountStudioStlPreview(canvas, source, status);
      canvas.hidden = false;
    };
    const reset = () => {
      clearProfileDownload();
      this.disposePreview?.();
      canvas.hidden = true;
      useRevision.hidden = true;
      printPanel.hidden = true;
      printParameters = null;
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
        const source = await response.text();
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
    const instructionField = edit.querySelector('[data-instruction]');
    const manual = form.querySelector('[data-manual]');
    const descriptionGuide = form.querySelector('[data-description-guide]');
    const projectDescription = this.getAttribute('project-description') ?? '';
    const projectTitle = this.getAttribute('project-title') ?? '';
    const projectHeading = root.querySelector('[data-project-title]');
    projectHeading.textContent = projectTitle;
    projectHeading.hidden = !projectTitle;
    let usedSavedDescription = false;
    function setTextCommand(hasRevision) {
      edit.hidden = false;
      descriptionGuide.hidden = hasRevision || !projectDescription;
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
        const { revisionId, parameters, photoEstimates, instruction, baseRevisionId } = pending;
        const request = action === 'start'
          ? { action, projectId, revisionId, baseRevisionId, ...(instruction ? { instruction } : { parameters, photoEstimates }) }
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
            jobStatus.textContent = t("Questo percorso genera una scatola aperta. Indica larghezza, profondità, altezza, pareti e fondo in millimetri.");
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
      if (!revisions.length && !usedSavedDescription) {
        usedSavedDescription = true;
        if (!instructionField.value) instructionField.value = projectDescription;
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
      form.hidden = false;
      const photoPanel = root.querySelector('[data-photo]');
      photoPanel.hidden = false;
      mountStudioPhotoMeasurement(photoPanel, (axis, estimate) => {
        const field = fields.elements.namedItem(axis);
        if (!field || fields.disabled) return false;
        field.value = estimate;
        estimatedFields.set(axis, estimate);
        confirmed.checked = false;
        reviewPhotoDimensions();
        showEstimateNote();
      }, requests.signal, () => {
        manual.open = true;
        review.hidden = false;
        confirmed.checked = false;
        reviewPhotoDimensions();
      }, source => {
        reset();
        history.selectedIndex = -1;
        show(source);
        profileDownload.href = URL.createObjectURL(new Blob([source], { type: 'model/stl' }));
        profileDownload.hidden = false;
        profileDownload.scrollIntoView({ block: 'nearest' });
      }, t);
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
        if (!review.hidden && !reviewPhotoDimensions()) {
          jobStatus.textContent = t("Completa e conferma le quote della fotografia.");
          return;
        }
        const isEdit = event.submitter?.hasAttribute('data-apply');
        if (isEdit && instructionField.value.trim().length > instructionField.maxLength) {
          jobStatus.textContent = t("Accorcia la descrizione a 300 caratteri, mantenendo le misure.");
          return;
        }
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
      void recoverCadJob();
      void refreshHistory();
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
        const source = await file.text();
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
