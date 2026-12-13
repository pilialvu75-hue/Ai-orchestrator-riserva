# Owner-only AIVEXUS Web preview

Production keeps its current settings and URL. The preview workflow can only deploy
reviewed main code to the Pages branch `owner-preview`. It never migrates or
deploys production, grants tester access or enables paid AI/runner use.

Required setup before a manual run:

1. Create a Cloudflare Access application for the exact hostname
   `owner-preview.aivexus.pages.dev`, with exactly one Allow policy that includes
   the owner's approved email only. Do not edit the existing production policy
   or broaden any wildcard policy.
2. In Pages > aivexus > Settings > Preview only, set `AIVEXUS_WEB_ORIGIN` to
   `https://owner-preview.aivexus.pages.dev`, set the issuer and new audience
   of that exact Access application, and set `AIVEXUS_WEB_OWNER_EMAIL` to the same
   owner. Do not copy production provider tokens or enable client/tester flags.
3. Bind a separate, empty/test-only D1 database as `AIVEXUS_WEB_D1`; initialize
   its schema separately after verifying its database ID. Bind separate test-only
   storage if required. Do not copy production data or attach production resources.
4. Create a main-only GitHub environment `web-owner-preview`. Set
   `CLOUDFLARE_ACCOUNT_ID`, a scoped Pages token as `CLOUDFLARE_API_TOKEN`,
   an account-scoped Access Applications and Policies Read token as
   `CLOUDFLARE_ACCESS_READ_TOKEN`, and the approved email as
   `AIVEXUS_PREVIEW_OWNER_EMAIL` (secrets). Set
   `AIVEXUS_PREVIEW_ACCESS_APP_ID` as an environment variable.
5. Manually run **Web owner-only preview** with `DEPLOY_OWNER_PREVIEW`. The
   preflight reads only configuration metadata and refuses any unsafe or partial
   configuration. Verify the owner can sign in to Preview, a tester cannot,
   the immutable hash URL serves no preview content, and Production is unchanged.

This is not a tester rollout. Existing production deploys and users are unaffected.
