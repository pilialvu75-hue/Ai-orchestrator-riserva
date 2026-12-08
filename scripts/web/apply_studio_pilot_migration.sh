#!/usr/bin/env bash
# Run only within the protected Web private deploy with an explicit request.
set -euo pipefail
umask 077
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
file="017_web_tester_studio_quota.sql"
test -f "scripts/web/sql/$file"
test -n "$CLOUDFLARE_ACCOUNT_ID" && test -n "$CLOUDFLARE_API_TOKEN" && test -n "$CLOUDFLARE_PAGES_PROJECT"
url="https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID/pages/projects/$CLOUDFLARE_PAGES_PROJECT"
code="$(curl -sS --connect-timeout 10 --max-time 30 -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" -o "$tmp/project" -w '%{http_code}' "$url")"
[[ "$code" == 200 ]] || { echo "Pages binding lookup failed (HTTP $code)."; exit 1; }
db="$(jq -er 'select(.success == true) | .result.deployment_configs.production.d1_databases.AIVEXUS_WEB_D1.id' "$tmp/project")"
[[ "$db" =~ ^[0-9a-fA-F-]{36}$ ]] || { echo 'Missing production D1 binding.'; exit 1; }
echo "::add-mask::$db"
# Optional least-privilege D1 token, never replace the Pages deployment token.
d1_token="${CLOUDFLARE_D1_MIGRATION_TOKEN:-$CLOUDFLARE_API_TOKEN}"
d1_url="https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID/d1/database/$db"
report_failure() {
  local stage="$1" status="$2" response="$3" codes
  codes="$(jq -r '[.errors[]?.code | select(type=="number")] | join(",")' "$response" 2>/dev/null || true)"
  printf '%s failed (HTTP %s; Cloudflare error codes: %s). No deployment.\n' "$stage" "$status" "${codes:-none}"
  if [[ "$status" == 401 || "$status" == 403 || ",$codes," == *,10000,* ]]; then
    echo 'D1 API authorization rejected. Verify account scope and D1 Write permission for the protected token.'
  fi
  exit 1
}
# Resolve the REAL database name, not a guessed name or a database list.
code="$(curl -sS --connect-timeout 10 --max-time 30 -H "Authorization: Bearer $d1_token" -o "$tmp/metadata" -w '%{http_code}' "$d1_url")"
if [[ "$code" != 200 ]] || ! jq -e --arg db "$db" '.success == true and .result.uuid == $db and (.result.name | type == "string" and length > 0)' "$tmp/metadata" >/dev/null; then
  report_failure 'D1 metadata preflight' "$code" "$tmp/metadata"
fi
db_name="$(jq -er '.result.name' "$tmp/metadata")"
echo "::add-mask::$db_name"
query() {
  local sql="$1" output="$2" code
  jq -n --arg sql "$sql" '{sql:$sql,params:[]}' > "$tmp/query"
  code="$(curl -sS --connect-timeout 10 --max-time 30 -H "Authorization: Bearer $d1_token" -H 'Content-Type: application/json' --data-binary @"$tmp/query" -o "$output" -w '%{http_code}' "$d1_url/query")"
  if [[ "$code" != 200 ]] || ! jq -e '.success == true and (.result | length == 1) and .result[0].success == true and (.result[0].results | type == "array")' "$output" >/dev/null; then
    report_failure 'D1 schema query' "$code" "$output"
  fi
}
check_schema() {
  # Use documented standalone PRAGMA rather than table-valued pragma functions
  # which can be rejected by the remote D1 authorizer. No user rows are read.
  query "SELECT name, type FROM sqlite_master WHERE name IN ('web_cad_jobs','web_client_invitations','web_tester_image_usage','web_tester_studio_pilot','web_tester_image_quota_day','web_cad_tester_quota_day')" "$tmp/objects"
  query "PRAGMA table_info('web_client_invitations')" "$tmp/invites"
  query "PRAGMA table_info('web_cad_jobs')" "$tmp/cad"
  jq -e '[.result[0].results[] | select(.type == "table") | .name] | index("web_cad_jobs") != null and index("web_client_invitations") != null' "$tmp/objects" >/dev/null ||
    { echo 'Existing D1 tables not recognized. No migration.'; exit 1; }
  jq -e '[.result[0].results[].name] as $n | ["invitation_id","customer_subject","recipient_email","owner_subject","status","expires_at"] | all(. as $key | $n | index($key) != null)' "$tmp/invites" >/dev/null ||
    { echo 'Existing invitation schema not recognized. No migration.'; exit 1; }
  cad_col="$(jq '[.result[0].results[] | select(.name == "tester_quota_day")] | length' "$tmp/cad")"
  pilot_tables="$(jq '[.result[0].results[] | select(.type == "table" and (.name == "web_tester_image_usage" or .name == "web_tester_studio_pilot"))] | length' "$tmp/objects")"
  pilot_indexes="$(jq '[.result[0].results[] | select(.type == "index" and (.name == "web_tester_image_quota_day" or .name == "web_cad_tester_quota_day"))] | length' "$tmp/objects")"
}
complete() {
  [[ "$cad_col" == 1 && "$pilot_tables" == 2 && "$pilot_indexes" == 2 ]]
}
check_schema
if complete; then
  echo 'Studio pilot schema already present.'
  exit 0
fi
[[ "$cad_col" == 0 && "$pilot_tables" == 0 && "$pilot_indexes" == 0 ]] ||
  { echo 'Unexpected partial studio pilot migration. No database changes.'; exit 1; }
# Temporary migration directory contains ONLY the approved additive migration;
# never replay earlier migrations against production. Wrangler rolls back on error.
mkdir "$tmp/migrations"
cp "scripts/web/sql/$file" "$tmp/migrations/$file"
jq -n --arg id "$db" --arg name "$db_name" '{name:"aivexus-web-studio-migration",compatibility_date:"2026-11-19",d1_databases:[{binding:"AIVEXUS_WEB_D1",database_name:$name,database_id:$id,migrations_dir:"migrations"}]}' > "$tmp/wrangler.json"
if ! CLOUDFLARE_API_TOKEN="$d1_token" WRANGLER_SEND_METRICS=false npx --yes wrangler@4 d1 migrations apply "$db_name" --remote --config "$tmp/wrangler.json" > "$tmp/apply" 2>&1; then
  if grep -Eiq '10000|authentication error|permission denied|not authorized|unauthorized' "$tmp/apply"; then
    echo 'Protected D1 migration rejected by authorization. Verify D1 Write permission.'
  else
    echo 'Protected D1 migration failed. Raw logs withheld to protect private settings.'
  fi
  exit 1
fi
check_schema
complete || { echo 'Studio pilot migration not verified. No deployment.'; exit 1; }
echo 'Studio pilot migration 017 verified; no billing or Access changes.'
