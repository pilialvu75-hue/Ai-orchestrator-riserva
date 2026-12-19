#!/usr/bin/env bash
# Protected maintenance: "apply" is explicit, "check" is always read-only.
set -euo pipefail
umask 077
mode="${1:-}"
fail() { printf '%s\n' "$1" >&2; exit 1; }
[[ "$mode" == apply || "$mode" == check || "$mode" == apply-image-failures || "$mode" == apply-cad-natural-budget ]] || fail 'Use an explicit apply or check mode.'
[[ -n "${CLOUDFLARE_ACCOUNT_ID:-}" && -n "${CLOUDFLARE_API_TOKEN:-}" && -n "${CLOUDFLARE_PAGES_PROJECT:-}" ]] ||
  fail 'Protected Pages configuration is incomplete.'
[[ -n "${CLOUDFLARE_D1_MIGRATION_TOKEN:-}" ]] || fail 'The protected D1 token is required.'
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
file=018_web_tester_studio_profiles.sql
test -f "scripts/web/sql/$file"
base="https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID"
pages_url="$base/pages/projects/$CLOUDFLARE_PAGES_PROJECT"
page_token="$CLOUDFLARE_API_TOKEN"
d1_token="$CLOUDFLARE_D1_MIGRATION_TOKEN"

report_failure() {
  local stage="$1" status="$2" response="$3" codes
  codes="$(jq -r '[.errors[]?.code | select(type=="number")] | join(",")' "$response" 2>/dev/null || true)"
  fail "$stage failed (HTTP $status; Cloudflare error codes: ${codes:-none}). No upload."
}
check_pages() {
  local code
  code="$(curl -s --connect-timeout 10 --max-time 30 -H "Authorization: Bearer $page_token"     -o "$tmp/project" -w '%{http_code}' "$pages_url")" || fail 'Pages metadata transport failed.'
  [[ "$code" == 200 ]] || report_failure 'Pages preflight' "$code" "$tmp/project"
  bound_db="$(jq -er --arg name "$CLOUDFLARE_PAGES_PROJECT"     'select(.success == true and .result.name == $name and .result.production_branch == "main")
    | .result.deployment_configs.production.d1_databases.AIVEXUS_WEB_D1.id' "$tmp/project")" ||
    fail 'Expected main production Pages D1 binding not found.'
  [[ "$bound_db" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] ||
    fail 'Unexpected production D1 UUID.'
  jq -e --arg db "$bound_db" '
    [(.result.deployment_configs.preview.d1_databases // {})[].id | ascii_downcase] |
    index($db | ascii_downcase) == null' "$tmp/project" >/dev/null ||
    fail 'The production D1 binding is also present in Preview. No migration.'
  if [[ "$mode" == apply ]]; then
    # Missing is off. A secret/opaque value, malformed binding, or "true" is not
    # demonstrably off. Do not edit any Pages settings here.
    jq -e '
      def off: . == null or (.type == "plain_text" and .value == "false");
      def flags_off:
        (.AIVEXUS_WEB_TESTER_STUDIO_ENABLED | off) and
        (.AIVEXUS_WEB_TESTER_ZERO_COST_VERIFIED | off);
      .result as $r |
      ($r.deployment_configs.production.env_vars // {} | flags_off) and
      ($r.canonical_deployment | .environment == "production" and
        .latest_stage.status == "success" and has("env_vars") and
        (.env_vars // {} | flags_off))' "$tmp/project" >/dev/null ||
      fail 'Turn off the tester and zero-cost attestation flags on the production configuration and live deployment before applying 018.'
  fi
  if [[ "$mode" == apply || "$mode" == apply-cad-natural-budget ]]; then
    live_id="$(jq -er '.result.canonical_deployment | select(.environment == "production" and .latest_stage.status == "success") | .id | select(type == "string" and length > 0)' "$tmp/project")" ||
      fail 'Cannot verify the active production deployment.'
  fi
}
check_pages
db="$bound_db"
initial_live_id="${live_id:-}"
d1_url="$base/d1/database/$db"
code="$(curl -s --connect-timeout 10 --max-time 30 -H "Authorization: Bearer $d1_token"   -o "$tmp/metadata" -w '%{http_code}' "$d1_url")" || fail 'D1 metadata transport failed.'
if [[ "$code" != 200 ]] || ! jq -e --arg db "$db"   '.success == true and .result.uuid == $db and (.result.name | type == "string" and length > 0)' "$tmp/metadata" >/dev/null; then
  report_failure 'D1 metadata preflight' "$code" "$tmp/metadata"
fi
db_name="$(jq -er '.result.name' "$tmp/metadata")"

query() {
  local sql="$1" output="$2" code
  jq -n --arg sql "$sql" '{sql:$sql,params:[]}' > "$tmp/query"
  code="$(curl -s --connect-timeout 10 --max-time 30 -H "Authorization: Bearer $d1_token"     -H 'Content-Type: application/json' --data-binary @"$tmp/query"     -o "$output" -w '%{http_code}' "$d1_url/query")" || fail 'D1 schema check transport failed.'
  if [[ "$code" != 200 ]] || ! jq -e     '.success == true and (.result | length == 1) and .result[0].success == true and (.result[0].results | type == "array")'     "$output" >/dev/null; then
    report_failure 'D1 schema query' "$code" "$output"
  fi
}
schema() {
  query "SELECT name,type,tbl_name FROM sqlite_master WHERE name IN (
    'web_client_invitations','web_cad_jobs','web_tester_image_usage','web_tester_studio_pilot',
    'web_tester_image_quota_day','web_cad_tester_quota_day','d1_migrations',
    'web_tester_studio_grants','web_tester_image_subject_quota_day',
    'web_cad_tester_subject_quota_day','web_tester_studio_018_receipt')" "$tmp/objects"
  jq -e '
    [.result[0].results[] | select(.type == "table") | .name] as $t |
    ["web_client_invitations","web_cad_jobs","web_tester_image_usage","web_tester_studio_pilot","d1_migrations"] |
    all(. as $key | $t | index($key) != null)' "$tmp/objects" >/dev/null ||
    fail 'Migration 017 predecessor tables are incomplete.'
  jq -e '
    [.result[0].results[] | select(.type == "index") | [.name,.tbl_name]] |
    any(. == ["web_tester_image_quota_day","web_tester_image_usage"]) and
    any(. == ["web_cad_tester_quota_day","web_cad_jobs"])' "$tmp/objects" >/dev/null ||
    fail 'Migration 017 predecessor indexes are incomplete.'
  query "PRAGMA table_info('web_client_invitations')" "$tmp/invites"
  query "PRAGMA table_info('web_cad_jobs')" "$tmp/cad"
  query "PRAGMA table_info('web_tester_studio_pilot')" "$tmp/pilot"
  query "PRAGMA table_info('web_tester_image_usage')" "$tmp/image"
  has_cols() {
    jq -e --arg cols "$2" '[.result[0].results[].name] as $names |
      $cols | split(" ") | all(. as $col | $names | index($col) != null)' "$tmp/$1" >/dev/null
  }
  has_cols invites 'invitation_id customer_subject recipient_email owner_subject status expires_at' &&
    has_cols cad 'owner_subject tester_quota_day' &&
    has_cols pilot 'singleton invitation_id' &&
    has_cols image 'quota_day subject request_id' ||
    fail 'Migration 017 predecessor columns are incomplete.'
  query "SELECT COUNT(CASE WHEN name='017_web_tester_studio_quota.sql' THEN 1 END) AS v17,
    COUNT(CASE WHEN name='018_web_tester_studio_profiles.sql' THEN 1 END) AS v18
    FROM d1_migrations" "$tmp/history"
  jq -e '.result[0].results == [{"v17":1,"v18":0}] or .result[0].results == [{"v17":1,"v18":1}]'     "$tmp/history" >/dev/null || fail 'D1 migration history is not the expected protected sequence.'
  state="$(jq -r '.result[0].results[0].v18' "$tmp/history")"
  if [[ "$state" == 0 ]]; then
    jq -e '
      [.result[0].results[].name] |
      all(. != "web_tester_studio_grants" and . != "web_tester_image_subject_quota_day" and
          . != "web_cad_tester_subject_quota_day" and . != "web_tester_studio_018_receipt")'       "$tmp/objects" >/dev/null || fail 'Unexpected partial 018 migration. No migration.'
    return
  fi
  jq -e '
    [.result[0].results[] | [.name,.type,.tbl_name]] |
    any(. == ["web_tester_studio_grants","table","web_tester_studio_grants"]) and
    any(. == ["web_tester_image_subject_quota_day","index","web_tester_image_usage"]) and
    any(. == ["web_cad_tester_subject_quota_day","index","web_cad_jobs"]) and
    any(. == ["web_tester_studio_018_receipt","table","web_tester_studio_018_receipt"])' "$tmp/objects" >/dev/null ||
    fail 'Migration 018 history exists but the target schema is incomplete.'
  query "PRAGMA table_info('web_tester_studio_grants')" "$tmp/grants"
  jq -e '.result[0].results | length == 1 and
    .[0].name == "invitation_id" and .[0].pk == 1 and .[0].notnull == 1' "$tmp/grants" >/dev/null ||
    fail 'Migration 018 grant key is not recognized.'
  query "PRAGMA index_info('web_tester_image_subject_quota_day')" "$tmp/imageidx"
  query "PRAGMA index_info('web_cad_tester_subject_quota_day')" "$tmp/cadidx"
  jq -e '[.result[0].results[].name] == ["subject","quota_day"]' "$tmp/imageidx" >/dev/null &&
    jq -e '[.result[0].results[].name] == ["owner_subject","tester_quota_day"]' "$tmp/cadidx" >/dev/null ||
    fail 'Migration 018 quota indexes are not recognized.'
  query 'SELECT COUNT(*) AS legacy FROM web_tester_studio_pilot' "$tmp/legacy"
  jq -e '.result[0].results == [{"legacy":0}]' "$tmp/legacy" >/dev/null ||
    fail 'Legacy pilot selection is not empty. Refusing unsafe rollout.'
  query 'SELECT COUNT(*) AS receipt_rows, COALESCE(SUM(CASE WHEN singleton=1 AND cutoff>0 AND verified=1
    AND transferred BETWEEN 0 AND 1
    AND initial_image_usage <= (SELECT COUNT(*) FROM web_tester_image_usage)
    AND initial_cad_usage <= (SELECT COUNT(*) FROM web_cad_jobs WHERE tester_quota_day IS NOT NULL)
    THEN 1 ELSE 0 END),0) AS valid FROM web_tester_studio_018_receipt' "$tmp/receipt"
  jq -e '.result[0].results == [{"receipt_rows":1,"valid":1}]' "$tmp/receipt" >/dev/null ||
    fail 'Migration 018 receipt is invalid or historical quota ledger counts changed. Reconcile before any upload.'
}
counts() {
  # Only aggregate counts can leave D1. The source and target invitation IDs
  # are compared exactly in the migration transaction itself.
  query 'SELECT (SELECT COUNT(*) FROM web_tester_image_usage) AS image,
    (SELECT COUNT(*) FROM web_cad_jobs WHERE tester_quota_day IS NOT NULL) AS cad' "$tmp/$1"
  jq -e '.result[0].results | length == 1 and
    (.[0].image | type == "number") and (.[0].cad | type == "number")' "$tmp/$1" >/dev/null ||
    fail 'Could not verify existing quota ledger counts.'
}

verify_image_failure_schema() {
  query "PRAGMA table_info('web_tester_image_failures')" "$tmp/image_failures"
  jq -e '.result[0].results | length == 2 and
    .[0].name == "subject" and .[0].pk == 1 and .[0].notnull == 1 and
    .[1].name == "request_id" and .[1].pk == 2 and .[1].notnull == 1' "$tmp/image_failures" >/dev/null ||
    fail 'Protected migration 019 is required before uploading this Web build.'
}

schema
if [[ "$mode" == apply-cad-natural-budget ]]; then
  [[ "$state" == 1 ]] || fail 'Migration 018 must be verified before CAD budget.'
  check_pages
  [[ "$bound_db" == "$db" && "$live_id" == "$initial_live_id" ]] || fail 'Production binding or deployment changed.'
  query "$(cat scripts/web/studio_3d_natural_owner_budget.sql)" "$tmp/cad_budget"
  query "PRAGMA table_info('web_cad_natural_owner_attempts')" "$tmp/cad_budget_schema"
  jq -e '.result[0].results | length == 2 and .[0].name == "utc_day" and .[0].pk == 1 and .[1].name == "attempts" and .[1].notnull == 1' "$tmp/cad_budget_schema" >/dev/null || fail 'CAD budget schema verification failed.'
  echo 'Verified additive CAD owner budget. No Pages upload.'
  exit 0
fi
if [[ "$mode" == apply-image-failures ]]; then
  [[ "$state" == 1 ]] || fail 'Migration 018 must be verified before 019.'
  check_pages
  [[ "$bound_db" == "$db" ]] || fail 'Production D1 binding changed. No migration.'
  query "$(cat scripts/web/sql/019_web_tester_image_failures.sql)" "$tmp/create_image_failures"
  verify_image_failure_schema
  echo 'Verified additive image failure schema 019. No Pages upload.'
  exit 0
fi
if [[ "$state" == 1 ]]; then
  echo 'Verified migration 018 already present.'
  if [[ "${REQUIRE_IMAGE_FAILURE_SCHEMA:-false}" == true ]]; then
    verify_image_failure_schema
  fi
  exit 0
fi
[[ "$mode" == apply ]] || fail 'Migration 018 is required before uploading this Web build.'
counts before
check_pages
[[ "$bound_db" == "$db" && "$live_id" == "$initial_live_id" ]] ||
  fail 'Production binding or deployment changed during preflight.'

# Use only the 018 file and only the UUID from the current production binding.
mkdir "$tmp/migrations"
cp "scripts/web/sql/$file" "$tmp/migrations/$file"
jq -n --arg id "$db" --arg name "$db_name" '{name:"aivexus-web-tester-profiles",compatibility_date:"2026-11-19",
  d1_databases:[{binding:"AIVEXUS_WEB_D1",database_name:$name,database_id:$id,migrations_dir:"migrations"}]}' > "$tmp/wrangler.json"
if ! CLOUDFLARE_API_TOKEN="$d1_token" WRANGLER_SEND_METRICS=false npx --yes wrangler@4 d1 migrations apply   AIVEXUS_WEB_D1 --remote --config "$tmp/wrangler.json" > "$tmp/apply" 2>&1; then
  fail 'Protected D1 migration 018 failed. Raw logs withheld. No upload.'
fi
check_pages
[[ "$bound_db" == "$db" && "$live_id" == "$initial_live_id" ]] ||
  fail 'Production binding or deployment changed after applying 018. Reconcile before any upload.'
schema
[[ "$state" == 1 ]] || fail 'D1 did not record migration 018. No upload.'
query 'SELECT (SELECT COUNT(*) FROM web_tester_studio_grants) AS grants_match
  WHERE EXISTS (SELECT 1 FROM web_tester_studio_018_receipt
    WHERE transferred = (SELECT COUNT(*) FROM web_tester_studio_grants))' "$tmp/transfer"
jq -e '.result[0].results | length == 1' "$tmp/transfer" >/dev/null ||
  fail 'The initial migrated grant count changed. Reconcile before any upload.'
counts after
[[ "$(jq -c '.result[0].results[0]' "$tmp/before")" == "$(jq -c '.result[0].results[0]' "$tmp/after")" ]] ||
  fail 'Quota ledger counts changed during migration. Reconcile before any upload.'
echo 'Migration 018 and quota ledgers verified. No upload, billing or access-policy changes.'
