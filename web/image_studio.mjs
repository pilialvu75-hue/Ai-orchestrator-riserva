const form = document.querySelector('form');
const photo = document.querySelector('#photo');
const prompt = document.querySelector('#prompt');
const status = document.querySelector('#status');
const before = document.querySelector('#before');
const after = document.querySelector('#after');
const download = document.querySelector('#download');
const submit = form.querySelector('button');
let originalUrl;
let editedUrl;

function clearResult() {
  if (editedUrl) URL.revokeObjectURL(editedUrl);
  editedUrl = undefined;
  after.hidden = true;
  download.removeAttribute('href');
  after.querySelector('img').removeAttribute('src');
}

photo.addEventListener('change', () => {
  if (originalUrl) URL.revokeObjectURL(originalUrl);
  originalUrl = undefined;
  before.hidden = true;
  clearResult();
  status.textContent = '';
  const file = photo.files[0];
  if (!file) return;
  if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.type) || file.size > 12 * 1024 * 1024) {
    status.textContent = 'Scegli una foto JPG, PNG o WebP fino a 12 MB.';
    photo.value = '';
    return;
  }
  originalUrl = URL.createObjectURL(file);
  before.querySelector('img').src = originalUrl;
  before.hidden = false;
});

async function resizedPng(file) {
  const bitmap = await createImageBitmap(file);
  try {
    const scale = Math.min(1, 512 / Math.max(bitmap.width, bitmap.height));
    const canvas = document.createElement('canvas');
    canvas.width = Math.max(1, Math.round(bitmap.width * scale));
    canvas.height = Math.max(1, Math.round(bitmap.height * scale));
    canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
    return canvas.toDataURL('image/png').split(',')[1];
  } finally { bitmap.close(); }
}

form.addEventListener('submit', async event => {
  event.preventDefault();
  if (submit.disabled || !photo.files[0] || !prompt.value.trim()) return;
  submit.disabled = photo.disabled = true;
  status.textContent = 'Elaborazione della fotografia…';
  try {
    const instruction = prompt.value.trim();
    const image = await resizedPng(photo.files[0]);
    const response = await fetch('/api/cantiere/image-edit', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ image, prompt: instruction }),
      signal: AbortSignal.timeout(90_000),
    });
    if (!response.ok) {
      status.textContent = response.status === 429 ? 'Quota giornaliera raggiunta.'
        : response.status === 401 || response.status === 403 ? 'Accedi come proprietario di AIVEXUS.'
        : 'Elaborazione non disponibile. La foto originale è intatta.';
      return;
    }
    const result = await response.json();
    if (!result.ok || !['image/png', 'image/jpeg'].includes(result.type)) throw new Error('Invalid result');
    const bytes = Uint8Array.from(atob(result.image), char => char.charCodeAt(0));
    const blob = new Blob([bytes], { type: result.type });
    const decoded = await createImageBitmap(blob);
    decoded.close();
    clearResult();
    editedUrl = URL.createObjectURL(blob);
    after.querySelector('img').src = editedUrl;
    download.href = editedUrl;
    download.download = result.type === 'image/png' ? 'foto-modificata.png' : 'foto-modificata.jpg';
    after.hidden = false;
    status.textContent = 'Confronta il risultato con l’originale prima di scaricarlo.';
  } catch {
    status.textContent = 'Elaborazione non riuscita. Riprova con la foto originale.';
  } finally {
    submit.disabled = photo.disabled = false;
  }
});
