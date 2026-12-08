# Private Studio pilot (#1427)

No UI or other customer authorization changes. The generic broker and comic story remain owner-only. Image Studio uses a separate endpoint; the existing comic image endpoint is unchanged. CAD stays project-subject scoped.

Before enabling: apply migration 015 to the existing Web D1 through the protected deployment process. Verify the approved tester's signed Access subject and active accepted invitation; set Pages server-only AIVEXUS_WEB_TESTER_STUDIO_SUBJECT to that exact subject and AIVEXUS_WEB_TESTER_STUDIO_ENABLED=true only after CI and verified zero-cost capacity. Existing client access must be enabled. Do not put personal identifiers into Git. Missing flags or grants deny the new access. Revoke the invitation or disable the pilot flag to stop access.

10 image provider attempts and 10 new CAD runner claims per Paris calendar day, separately. Invalid input does not reserve a slot; a dispatched attempt may consume quota even if the upstream fails. CAD retries with the same ticket do not dispatch twice. Owner quotas remain unchanged. The pilot caps are not a guarantee of upstream capacity or zero billing: verify Workers AI free-only billing controls and GitHub runner capacity before enabling. No paid fallback is introduced. Generic self-test remains owner-only.
