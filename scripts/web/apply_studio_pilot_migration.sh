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
[[ "$code" == 200 ]] || { echo 'Cannot inspect production Pages D1 binding.'; exit 1; }
db="$(jq -er 'select(.success == true) | .result.deployment_configs.production.d1_databases.AIVEXUS_WEB_D1.id' "$tmp/project")"
[[ "$db" =~ ^[0-9a-fA-F-]{36}$ ]] || { echo 'Missing production D1 binding.'; exit 1; }
echo "::add-mask::$db"
# Never echo the Cloudflare response or private settings.
mkdir "$tmp/migrations"
cp "scripts/web/sql/$file" "$tmp/migrations/$file"
jq -n --arg id "$db" '{name:"aivexus-web-studio-migration",compatibility_date:"2026-11-19",d1_databases:[{binding:"AIVEXUS_WEB_D1",database_name:"aivexus-web-private",database_id:$id,migrations_dir:"migrations"}]}' > "$tmp/wrangler.json"
wrangler=(npx --yes wrangler@4)
args=(--remote --config "$tmp/wrangler.json")
schema_sql="SELECT
 (SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('web_cad_jobs','web_client_invitations')) AS base,
 (SELECT count(*) FROM pragma_table_info('web_client_invitations') WHERE name IN ('invitation_id','customer_subject','recipient_email','owner_subject','status','expires_at')) AS invite_cols,
 (SELECT count(*) FROM pragma_table_info('web_cad_jobs') WHERE name='tester_quota_day') AS cad_col,
 (SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('web_tester_image_usage','web_tester_studio_pilot')) AS pilot_tables,
 (SELECT count(*) FROM sqlite_master WHERE type='index' AND name IN ('web_tester_image_quota_day','web_cad_tester_quota_day')) AS pilot_indexes"
check_schema() {
  "${wrangler[@]}" d1 execute AIVEXUS_WEB_D1 "${args[@]}" --json --command "$schema_sql" > "$tmp/schema" 2> "$tmp/error" ||
    { echo 'D1 schema preflight unavailable. Check protected token D1 permissions.'; exit 1; }
  jq -e 'length == 1 and .[0].success == true and .[0].results[0].base == 2 and .[0].results[0].invite_cols == 6' "$tmp/schema" >/dev/null ||
    { echo 'Existing D1 schema not recognized. No migration.'; exit 1; }
}
complete() {
  jq -e '.[0].results[0] | .cad_col == 1 and .pilot_tables == 2 and .pilot_indexes == 2' "$tmp/schema" >/dev/null
}
check_schema
if complete; then
  echo 'Studio pilot schema already present.'
  exit 0
fi
jq -e '.[0].results[0] | .cad_col == 0 and .pilot_tables == 0 and .pilot_indexes == 0' "$tmp/schema" >/dev/null ||
  { echo 'Unexpected partial studio pilot migration. No database changes.'; exit 1; }
# Temporary migration directory contains ONLY the approved additive migration;
# never replay earlier migrations against production. Wrangler rolls back on error.
"${wrangler[@]}" d1 migrations apply AIVEXUS_WEB_D1 "${args[@]}" > "$tmp/apply" 2>&1 ||
  { echo 'Protected D1 migration failed. No deployment.'; exit 1; }
check_schema
complete || { echo 'Studio pilot migration not verified. No deployment.'; exit 1; }
echo 'Studio pilot migration 017 verified; no billing or Access changes.'
