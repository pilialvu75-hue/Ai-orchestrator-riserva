// Copied into the root Pages Functions directory only in the preview job.
// Immutable hash aliases are deliberately not entry points into this app.
export async function onRequest({ request, next }) {
  if (new URL(request.url).origin !== 'https://owner-preview.aivexus.pages.dev') {
    return new Response('Use the approved owner preview address.', {
      status: 404, headers: { 'cache-control': 'no-store' },
    });
  }
  return next();
}
