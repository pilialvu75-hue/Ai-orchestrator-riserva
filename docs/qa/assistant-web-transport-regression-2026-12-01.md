# Assistant public Web — historical transport regression

Baseline: main e959b6e8da0e1128e0c280a056b7f943121aa7aa. This PR changes shared reader transport only, not the current beta checkpoint or parallel PR #1359.

## Evidence
- 2026-09-15 b27d653e (#413): Cantiere introduced a custom HttpClient.connectionFactory returning Socket.startConnect for both HTTP and HTTPS.
- 2026-11-05 H27 e15bb2a6 / H28 1767abd2: protected Cloud pre-enrichment blocked; protected HYBRID explicit Web routed offline/local. Separate policy issue.
- 2026-11-10 c6887dba (#1105): Assistant explicit public HTTPS page reader reuses the Cantiere pinned transport.
- 2026-11-28 71781b6d (#1331): ranked search page retrieval uses same transport, increasing exposure to the defect.
- 2026-11-29/30 #1332/#1333: authorized search then local synthesis, separate persistent opt-in and optional revision.
- Observed Windows diagnostics on Dec 1: 0/20 successful page fetches; HTTP 400, ClientException, redirects. Android shows similar failures. This is consistent with plaintext HTTP sent to HTTPS port, not proof all observed errors share one cause.

Dart SDK's _ConnectionTarget.connect chooses SecureSocket.startConnect only in the default path without custom factory (https://github.com/dart-lang/sdk/blob/main/sdk/lib/_http/http_impl.dart). SecureSocket.secure on an existing socket uses the specified original hostname for TLS and does not resolve it again (https://api.dart.dev/dart-io/SecureSocket/secure.html). Restore this step without weakening DNS pinning, certificate validation, public-IP validation, redirects or offline boundaries. HTTP behavior remains unchanged.

## Regression gate
Actual loopback TCP fixture via test-only IOOverrides captures TLS ClientHello from production factory; public numeric destination must have been validated first. Fixture does not establish a trusted TLS connection; CI does not establish live Internet reachability. Existing private/mixed DNS, redirect, body limit and offline tests remain. No certificate bypass.

## Device acceptance after coordinated beta
1. Explicit HTTPS GitHub public release URL, then Wikipedia and official sports site; require real retrieved text and source URL (not just titles).
2. Repeat LOCAL/HYBRID/CLOUD public questions; require actual relevant evidence; no unnecessary local model load for direct extracts.
3. Log DNS, TLS/HTTP failure categories without URL query or content disclosure. Compare time, memory, and resource use with old known-good device build.
4. Preserve explicit offline and private network blocks.

Remaining: original historical complex model-free path not established; policy, classification, source selection/iteration, first-address-only behavior, redirect and page-size limits are separate follow-ups. No claim that all live page reads or device tests pass before physical verification.
