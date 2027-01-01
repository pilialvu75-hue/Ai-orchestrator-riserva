#!/usr/bin/env bash
# Protected 020 maintenance. No Pages/policy/flag changes, no provider calls.
set -euo pipefail
umask 077
mode="${1:-}"
fail() { printf '%s\n' "$1" >&2; exit 1; }
[[ "$mode" == apply || "$mode" == check ]] || fail 'Use an explicit 020 apply or check mode.'
if [[ "$mode" == apply ]]; then
  [[ "${MIGRATION_CONFIRMATION:-}" == APPLY_TESTER_MENU_PERMISSIONS_020 ]] ||
    fail 'Production migration 020 was not explicitly confirmed.'
fi
[[ "${CLOUDFLARE_ACCOUNT_ID:-}" =~ ^[0-9a-fA-F]{32}$ && "${CLOUDFLARE_PAGES_PROJECT:-}" == aivexus &&
  -n "${CLOUDFLARE_API_TOKEN:-}" && -n "${CLOUDFLARE_D1_MIGRATION_TOKEN:-}" ]] ||
  fail 'Protected Pages or D1 configuration is incomplete.'
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
file=020_web_tester_menu_permissions.sql
test -f "scripts/web/sql/$file"
base="https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID"
pages_url="$base/pages/projects/$CLOUDFLARE_PAGES_PROJECT"
page_token="$CLOUDFLARE_API_TOKEN"
d1_token="$CLOUDFLARE_D1_MIGRATION_TOKEN"
get_json() {
  local url="$1" token="$2" output="$3" stage="$4" status
  status="$(curl -s --connect-timeout 10 --max-time 30 -H "Authorization: Bearer $token" \
    -o "$output" -w '%{http_code}' "$url")" || fail "$stage transport failed."
  [[ "$status" == 200 ]] && jq -e '.success==true' "$output" >/dev/null 2>&1 ||
    fail "$stage failed. No upload or raw response."
}
check_pages() {
  get_json "$pages_url" "$page_token" "$tmp/project" 'Pages metadata preflight'
  bound_db="$(jq -er '
    select(.result.name=="aivexus" and .result.subdomain=="aivexus.pages.dev" and .result.production_branch=="main") |
    .result.deployment_configs.production.d1_databases.AIVEXUS_WEB_D1.id' "$tmp/project" 2>/dev/null)" ||
    fail 'Expected exact main production Pages binding not found.'
  [[ "$bound_db" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] ||
    fail 'Unexpected production D1 UUID.'
  jq -e --arg db "$bound_db" '
    [(.result.deployment_configs.preview.d1_databases // {})[].id | ascii_downcase] |
    index($db | ascii_downcase)==null' "$tmp/project" >/dev/null 2>&1 ||
    fail 'The production D1 binding is also present in Preview. No migration.'
  live_id="$(jq -er '.result.canonical_deployment | select(.environment=="production" and
    .latest_stage.status=="success" and has("env_vars")) | .id | select(type=="string" and length>0)' \
    "$tmp/project" 2>/dev/null)" || fail 'Cannot verify the active production deployment.'
  flags_off=false
  if jq -e '
    def off: .==null or (.type=="plain_text" and .value=="false");
    def profile_off: (.AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED | off) and
      (.AIVEXUS_WEB_TESTER_COMIC_ZERO_COST_VERIFIED | off);
    .result as $r |
    ($r.deployment_configs.production.env_vars // {} | profile_off) and
    ($r.canonical_deployment.env_vars // {} | profile_off)' "$tmp/project" >/dev/null 2>&1; then
    flags_off=true
  fi
  if [[ "$mode" == apply && "$flags_off" != true ]]; then
    fail 'New tester/Comics flags must be demonstrably off in production and live deployment before 020.'
  fi
}
check_pages
db="$bound_db"
original_live_id="$live_id"
d1_url="$base/d1/database/$db"
get_json "$d1_url" "$d1_token" "$tmp/d1" 'D1 metadata preflight'
jq -e --arg db "$db" '.result.uuid==$db and .result.name=="aivexus-web"' "$tmp/d1" >/dev/null 2>&1 ||
  fail 'Unexpected production D1 identity.'
db_name="$(jq -r '.result.name' "$tmp/d1")"

query() {
  local sql="$1" output="$2" code
  jq -n --arg sql "$sql" '{sql:$sql,params:[]}' > "$tmp/query"
  code="$(curl -s --connect-timeout 10 --max-time 30 -H "Authorization: Bearer $d1_token" \
    -H 'Content-Type: application/json' --data-binary @"$tmp/query" -o "$output" -w '%{http_code}' "$d1_url/query")" ||
    fail 'D1 schema check transport failed.'
  [[ "$code" == 200 ]] && jq -e '
    .success==true and (.result|length==1) and .result[0].success==true and
    (.result[0].results|type=="array") and (.result[0].meta.changes==0)
  ' "$output" >/dev/null 2>&1 || fail 'D1 schema read failed. No upload or raw response.'
}
check_predecessors() {
  query "SELECT COUNT(CASE WHEN name='017_web_tester_studio_quota.sql' THEN 1 END) AS v17,
    COUNT(CASE WHEN name='018_web_tester_studio_profiles.sql' THEN 1 END) AS v18,
    COUNT(CASE WHEN name='019_web_tester_image_failures.sql' THEN 1 END) AS v19,
    COUNT(CASE WHEN name='020_web_tester_menu_permissions.sql' THEN 1 END) AS v20,
    COUNT(CASE WHEN name='021_web_ai_coder_pilot_jobs.sql' THEN 1 END) AS v21
    FROM d1_migrations" "$tmp/history"
  jq -e '.result[0].results|length==1 and .[0].v17==1 and .[0].v18==1 and
    (.[0].v19==0 or .[0].v19==1) and (.[0].v20==0 or .[0].v20==1) and (.[0].v21==0 or .[0].v21==1)' \
    "$tmp/history" >/dev/null 2>&1 || fail 'Unexpected predecessor D1 migration history.'
  state="$(jq -r '.result[0].results[0].v20' "$tmp/history")"
  # 019 can exist without a Wrangler history row on protected older deployments.
  query "PRAGMA table_info('web_tester_image_failures')" "$tmp/image_failure_cols"
  jq -e '.result[0].results|length==2 and .[0].name=="subject" and .[0].pk==1 and
    .[0].notnull==1 and .[1].name=="request_id" and .[1].pk==2 and .[1].notnull==1' \
    "$tmp/image_failure_cols" >/dev/null 2>&1 || fail 'Protected 019 image failure schema missing.'
  query "SELECT COUNT(*) AS valid FROM web_tester_studio_018_receipt
    WHERE singleton=1 AND cutoff>0 AND verified=1" "$tmp/prev_receipt"
  jq -e '.result[0].results==[{"valid":1}]' "$tmp/prev_receipt" >/dev/null 2>&1 ||
    fail 'Protected 018 receipt missing or invalid.'
}
check_schema() {
  query "SELECT name,type,tbl_name FROM sqlite_master WHERE name IN
    ('web_tester_menu_020_receipt','web_tester_profile_invitations','web_tester_legacy_comic_grants',
     'web_tester_comic_usage','web_tester_profiles_owner','web_tester_profiles_active','web_tester_comic_quota',
     'web_tester_profile_no_legacy_insert','web_tester_profile_no_legacy_claim') ORDER BY name" "$tmp/objects"
  if [[ "$state" == 0 ]]; then
    jq -e '.result[0].results==[]' "$tmp/objects" >/dev/null 2>&1 ||
      fail 'Unexpected partial 020 schema. No migration.'
    return
  fi
  jq -e '[.result[0].results[] | [.name,.type,.tbl_name]] | sort ==
    [["web_tester_comic_quota","index","web_tester_comic_usage"],
     ["web_tester_comic_usage","table","web_tester_comic_usage"],
     ["web_tester_legacy_comic_grants","table","web_tester_legacy_comic_grants"],
     ["web_tester_menu_020_receipt","table","web_tester_menu_020_receipt"],
     ["web_tester_profile_invitations","table","web_tester_profile_invitations"],
     ["web_tester_profile_no_legacy_claim","trigger","web_client_invitations"],
     ["web_tester_profile_no_legacy_insert","trigger","web_client_invitations"],
     ["web_tester_profiles_active","index","web_tester_profile_invitations"],
     ["web_tester_profiles_owner","index","web_tester_profile_invitations"]]' "$tmp/objects" >/dev/null 2>&1 ||
      fail 'Migration 020 history exists but the target objects are incomplete.'
  query "PRAGMA table_info('web_tester_profile_invitations')" "$tmp/profile_cols"
  jq -e '[.result[0].results[].name] ==
    ["invitation_id","owner_subject","recipient_email","customer_subject","status","created_at","expires_at","accepted_at","last_seen_at","tester_menu_mask"]
    and .result[0].results[0].pk==1 and .result[0].results[9].notnull==1' "$tmp/profile_cols" >/dev/null 2>&1 ||
    fail 'Unexpected 020 profile column contract.'
  query "PRAGMA table_info('web_tester_legacy_comic_grants')" "$tmp/comic_grant_cols"
  jq -e '.result[0].results|length==1 and .[0].name=="invitation_id" and .[0].pk==1 and .[0].notnull==1' \
    "$tmp/comic_grant_cols" >/dev/null 2>&1 || fail 'Unexpected legacy Comics grant schema.'
  query "PRAGMA table_info('web_tester_comic_usage')" "$tmp/comic_usage_cols"
  jq -e '[.result[0].results[].name]==["subject","request_id","quota_day","kind","panel_count","story_ready"]
    and .result[0].results[0].pk==1 and .result[0].results[1].pk==2' \
    "$tmp/comic_usage_cols" >/dev/null 2>&1 || fail 'Unexpected Comics usage key/schema.'
  query "SELECT sql FROM sqlite_master WHERE name='web_tester_profile_no_legacy_insert'" "$tmp/insert_trigger"
  jq -e '.result[0].results|length==1 and (.[0].sql|ascii_downcase|contains("before insert on web_client_invitations") and contains("tester_profiles_required"))' \
    "$tmp/insert_trigger" >/dev/null 2>&1 || fail 'Legacy insert-denial trigger not verified.'
  query "SELECT sql FROM sqlite_master WHERE name='web_tester_profile_no_legacy_claim'" "$tmp/claim_trigger"
  jq -e '.result[0].results|length==1 and (.[0].sql|ascii_downcase|contains("before update of status on web_client_invitations") and contains("tester_profile_conflict"))' \
    "$tmp/claim_trigger" >/dev/null 2>&1 || fail 'Legacy claim-denial trigger not verified.'
  query "SELECT COUNT(*) AS valid, MAX(cutoff) AS cutoff FROM web_tester_menu_020_receipt WHERE
    singleton=1 AND verified=1 AND cutoff>0 AND legacy_invites>=0 AND legacy_grants>=0
    AND legacy_image_usage>=0 AND legacy_image_failures>=0 AND legacy_cad_usage>=0" "$tmp/receipt"
  jq -e '.result[0].results|length==1 and .[0].valid==1 and (.[0].cutoff|type=="number")' \
    "$tmp/receipt" >/dev/null 2>&1 || fail '020 migration receipt invalid.'
}
check_predecessors
check_schema
if [[ "$state" == 1 ]]; then
  echo 'Verified migration 020 already present; no mutation.'
  exit 0
fi
if [[ "$mode" == check ]]; then
  [[ "$flags_off" == true ]] || fail 'Protected migration 020 is required before activating this build.'
  echo '020 absent and new tester/Comics flags off; no mutation.'
  exit 0
fi

# Obtain a documented point-in-time recovery bookmark before the one-file
# migration. Keep the opaque bookmark private; output timestamp + SHA-256
# only so the owner can re-fetch the protected bookmark if ever needed.
# https://developers.cloudflare.com/api/d1/time-travel/methods/get-bookmark/
bookmark_time="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
bookmark_epoch="$(date -u -d "$bookmark_time" +%s)"
get_json "$d1_url/time_travel/bookmark?timestamp=$bookmark_time" "$d1_token" "$tmp/bookmark" 'D1 Time Travel preflight'
bookmark="$(jq -er '.result.bookmark|select(type=="string" and test("^[0-9a-fA-F-]{20,128}$"))' "$tmp/bookmark" 2>/dev/null)" ||
  fail 'D1 Time Travel recovery point unavailable. No migration.'
bookmark_hash="$(printf '%s' "$bookmark" | sha256sum | cut -d' ' -f1)"
unset bookmark
[[ "$bookmark_hash" =~ ^[0-9a-f]{64}$ ]] || fail 'Recovery receipt could not be calculated.'
printf 'Verified protected Time Travel recovery timestamp: %s; bookmark SHA-256: %s\n' "$bookmark_time" "$bookmark_hash"
check_pages
[[ "$bound_db" == "$db" && "$live_id" == "$original_live_id" ]] ||
  fail 'Production binding or deployment changed during preflight.'

mkdir "$tmp/migrations"
cp "scripts/web/sql/$file" "$tmp/migrations/$file"
jq -n --arg id "$db" --arg name "$db_name" '{name:"aivexus-web-tester-menus",compatibility_date:"2026-11-19",
  d1_databases:[{binding:"AIVEXUS_WEB_D1",database_name:$name,database_id:$id,migrations_dir:"migrations"}]}' > "$tmp/wrangler.json"
if ! CLOUDFLARE_API_TOKEN="$d1_token" WRANGLER_SEND_METRICS=false npx --yes wrangler@4 d1 migrations apply \
    AIVEXUS_WEB_D1 --remote --config "$tmp/wrangler.json" > "$tmp/apply" 2>&1; then
  fail 'Protected D1 migration 020 failed. Raw logs withheld. No upload.'
fi
check_pages
[[ "$bound_db" == "$db" && "$live_id" == "$original_live_id" ]] ||
  fail 'Production binding or deployment changed after 020. Reconcile before upload.'
check_predecessors
[[ "$state" == 1 ]] || fail 'D1 did not record migration 020. No upload.'
check_schema
cutoff="$(jq -r '.result[0].results[0].cutoff' "$tmp/receipt")"
after_epoch="$(date -u +%s)"
[[ "$cutoff" =~ ^[0-9]+$ && "$cutoff" -ge "$((bookmark_epoch-60))" && "$cutoff" -le "$((after_epoch+60))" ]] ||
  fail 'Migration receipt is not contemporaneous with the verified recovery point.'
echo 'Migration 020 and counts-only transaction receipt verified. No upload, restore, billing, flag or access-policy changes.'
