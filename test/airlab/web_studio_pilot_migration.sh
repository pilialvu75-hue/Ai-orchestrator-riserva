#!/usr/bin/env bash
set -euo pipefail
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
export MOCK_STATE="$tmp/state"
export CLOUDFLARE_ACCOUNT_ID=test-account CLOUDFLARE_API_TOKEN=test-token CLOUDFLARE_PAGES_PROJECT=test-project
export PATH="$tmp/bin:$PATH"
cat > "$tmp/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
while (($#)); do
  case "$1" in
    -o) output="$2"; shift 2 ;;
    --data-binary) payload="${2#@}"; shift 2 ;;
    -H|--connect-timeout|--max-time|-w) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
id=00000000-0000-4000-8000-000000000001
if [[ "$url" == */pages/projects/* ]]; then
  echo '{"success":true,"result":{"deployment_configs":{"production":{"d1_databases":{"AIVEXUS_WEB_D1":{"id":"'$id'"}}}}}}' > "$output"
elif [[ "${MOCK_MODE:-}" == denied ]]; then
  echo '{"success":false,"errors":[{"code":10000,"message":"DO_NOT_PRINT_PRIVATE_ERROR"}]}' > "$output"
  printf 403
  exit 0
elif [[ "$url" == */query ]]; then
  sql="$(jq -r .sql "$payload")"
  if [[ "$sql" == SELECT* ]]; then
    rows='[{"name":"web_client_invitations","type":"table"},{"name":"web_cad_jobs","type":"table"}]'
    if [[ -f "$MOCK_STATE" ]]; then
      rows="$(jq -c '. + [{"name":"web_tester_image_usage","type":"table"},{"name":"web_tester_studio_pilot","type":"table"},{"name":"web_tester_image_quota_day","type":"index"},{"name":"web_cad_tester_quota_day","type":"index"}]' <<< "$rows")"
    elif [[ "${MOCK_MODE:-}" == partial ]]; then
      rows="$(jq -c '. + [{"name":"web_tester_image_usage","type":"table"}]' <<< "$rows")"
    fi
  elif [[ "$sql" == *web_client_invitations* ]]; then
    rows='[{"name":"invitation_id"},{"name":"customer_subject"},{"name":"recipient_email"},{"name":"owner_subject"},{"name":"status"},{"name":"expires_at"}]'
  elif [[ "$sql" == *web_cad_jobs* ]]; then
    rows='[{"name":"revision_id"}]'
    [[ ! -f "$MOCK_STATE" ]] || rows='[{"name":"revision_id"},{"name":"tester_quota_day"}]'
  else exit 2
  fi
  jq -n --argjson rows "$rows" '{success:true,result:[{success:true,results:$rows}]}' > "$output"
else
  printf '{"success":true,"result":{"uuid":"%s","name":"real-private-db"}}' "$id" > "$output"
fi
printf 200
MOCK
cat > "$tmp/bin/npx" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == *"d1 migrations apply real-private-db --remote"* ]]
[[ "${MOCK_MODE:-}" != denied && "${MOCK_MODE:-}" != partial ]]
[[ ! -f "$MOCK_STATE" ]]
touch "$MOCK_STATE"
MOCK
chmod +x "$tmp/bin/curl" "$tmp/bin/npx"
script=scripts/web/apply_studio_pilot_migration.sh
bash -n "$script"
MOCK_MODE=denied bash "$script" > "$tmp/denied" 2>&1 && exit 1
grep -Fq 'HTTP 403; Cloudflare error codes: 10000' "$tmp/denied"
! grep -Fq DO_NOT_PRINT_PRIVATE_ERROR "$tmp/denied"
test ! -f "$MOCK_STATE"
MOCK_MODE=partial bash "$script" > "$tmp/partial" 2>&1 && exit 1
grep -Fq 'Unexpected partial studio pilot migration' "$tmp/partial"
test ! -f "$MOCK_STATE"
bash "$script" > "$tmp/first" 2>&1
grep -Fq 'migration 017 verified' "$tmp/first"
bash "$script" > "$tmp/second" 2>&1
grep -Fq 'schema already present' "$tmp/second"
echo 'Migration preflight fixtures PASS (no remote requests).'
