#!/usr/bin/env bash
set -euo pipefail
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
export PATH="$tmp/bin:$PATH" MOCK_ROOT="$tmp"
export CLOUDFLARE_ACCOUNT_ID=test-account CLOUDFLARE_API_TOKEN=test-pages-token
export CLOUDFLARE_PAGES_PROJECT=test-project CLOUDFLARE_D1_MIGRATION_TOKEN=test-d1-token
cat > "$tmp/bin/curl" <<'PY'
#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sqlite3
import sys

args = sys.argv[1:]
dest = Path(args[args.index('-o') + 1])
url = args[-1]
mode = os.environ.get('MOCK_MODE', '')
root = Path(os.environ['MOCK_ROOT'])
dbid = '00000000-0000-4000-8000-000000000001'
preview = '00000000-0000-4000-8000-000000000002'
response = {'success': True}
status = 200
if '/pages/projects/' in url:
    assert 'Authorization: Bearer test-pages-token' in args
    page_checks = root / 'page-checks'
    checked = (int(page_checks.read_text()) + 1) if page_checks.exists() else 1
    page_checks.write_text(str(checked))
    prod_id = '00000000-0000-4000-8000-000000000003' if mode == 'binding-changed' and checked > 1 else dbid
    config = {'d1_databases': {'AIVEXUS_WEB_D1': {'id': prod_id}}}
    if mode == 'configured-on':
        config['env_vars'] = {'AIVEXUS_WEB_TESTER_STUDIO_ENABLED': {'type': 'plain_text', 'value': 'true'}}
    canonical = {'id': 'live-2' if mode == 'live-changed' and checked > 1 else 'live-1',
        'environment': 'production', 'latest_stage': {'status': 'success'}, 'env_vars': {}}
    if mode == 'live-on':
        canonical['env_vars']['AIVEXUS_WEB_TESTER_STUDIO_ENABLED'] = {'type': 'plain_text', 'value': 'true'}
    if mode == 'live-opaque':
        canonical['env_vars']['AIVEXUS_WEB_TESTER_STUDIO_ENABLED'] = {'type': 'secret_text', 'value': None}
    if mode == 'live-unknown':
        del canonical['env_vars']
    response['result'] = {'name': 'test-project', 'production_branch': 'main', 'canonical_deployment': canonical,
        'deployment_configs': {'production': config, 'preview': {
            'd1_databases': {'AIVEXUS_WEB_D1': {'id': dbid if mode == 'shared-preview' else preview}}}}}
elif mode == 'denied':
    assert 'Authorization: Bearer test-d1-token' in args
    response = {'success': False, 'errors': [{'code': 10000, 'message': 'DO_NOT_PRINT_PRIVATE_ERROR'}]}
    status = 403
elif url.endswith('/query'):
    assert '/d1/database/' + dbid + '/query' in url
    assert 'Authorization: Bearer test-d1-token' in args
    sql = json.loads(Path(args[args.index('--data-binary') + 1][1:]).read_text())['sql']
    if mode == 'post-failure' and (root / 'wrangler-called').exists():
        response = {'success': False, 'errors': [{'code': 9999, 'message': 'DO_NOT_PRINT_PRIVATE_ERROR'}]}
        status = 500
    else:
        with sqlite3.connect(root / 'test.sqlite') as con:
            con.row_factory = sqlite3.Row
            response['result'] = [{'success': True, 'results': [dict(r) for r in con.execute(sql)]}]
else:
    assert url.endswith('/d1/database/' + dbid)
    assert 'Authorization: Bearer test-d1-token' in args
    response['result'] = {'uuid': dbid, 'name': 'test-private-database'}
dest.write_text(json.dumps(response))
print(status, end='')
PY
cat > "$tmp/bin/npx" <<'PY'
#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sqlite3
import sys

args = sys.argv[1:]
root = Path(os.environ['MOCK_ROOT'])
assert args[:7] == ['--yes', 'wrangler@4', 'd1', 'migrations', 'apply', 'AIVEXUS_WEB_D1', '--remote']
assert os.environ['CLOUDFLARE_API_TOKEN'] == 'test-d1-token'
config_path = Path(args[args.index('--config') + 1])
config = json.loads(config_path.read_text())['d1_databases']
assert config == [{'binding': 'AIVEXUS_WEB_D1', 'database_name': 'test-private-database',
    'database_id': '00000000-0000-4000-8000-000000000001', 'migrations_dir': 'migrations'}]
migrations = list((config_path.parent / 'migrations').iterdir())
assert [p.name for p in migrations] == ['018_web_tester_studio_profiles.sql']
(root / 'wrangler-called').touch()
sql = migrations[0].read_text()
mode = os.environ.get('MOCK_MODE', '')
if mode == 'wrong-grant':
    # Validate that the SQL assertion aborts and rolls back an inconsistent copy.
    sql = sql.replace('UPDATE web_tester_studio_018_receipt',
        "UPDATE web_tester_studio_grants SET invitation_id='wrong-test-id';\nUPDATE web_tester_studio_018_receipt", 1)
with sqlite3.connect(root / 'test.sqlite') as con:
    con.executescript('BEGIN;\n' + sql +
        "\nINSERT INTO d1_migrations(name) VALUES ('018_web_tester_studio_profiles.sql');\nCOMMIT;")
    if mode == 'usage-changed':
        con.execute('DELETE FROM web_tester_image_usage')
PY
chmod +x "$tmp/bin/curl" "$tmp/bin/npx"

seed() {
  rm -f "$tmp/test.sqlite" "$tmp/wrangler-called" "$tmp/page-checks"
  MODE="${1:-}" python3 - <<'PY'
from pathlib import Path
import os
import sqlite3
root = Path(os.environ['MOCK_ROOT'])
with sqlite3.connect(root / 'test.sqlite') as con:
    for m in ['008_web_client_invitations', '014_web_cad_jobs', '017_web_tester_studio_quota']:
        con.executescript(Path('scripts/web/sql/' + m + '.sql').read_text())
    mode = os.environ['MODE']
    con.execute('CREATE TABLE d1_migrations(name TEXT)')
    if mode != 'missing-history':
        con.execute("INSERT INTO d1_migrations VALUES('017_web_tester_studio_quota.sql')")
    for n in ('a', 'b'):
        invitation = n * 36
        con.execute("""INSERT INTO web_client_invitations
          (invitation_id,owner_subject,recipient_email,customer_subject,status,created_at,expires_at,accepted_at)
          VALUES (?,'test-owner',?,'test-customer','accepted',1,?,1)""",
          (invitation, n + '@example.test', 2 if mode == 'expired' and n == 'a' else 4102444800))
    con.execute("INSERT INTO web_tester_studio_pilot VALUES (1,?)", ('a' * 36,))
    con.execute("INSERT INTO web_tester_image_usage VALUES('2026-12-08','test-customer','test-request')")
    con.execute("""INSERT INTO web_cad_jobs
      (owner_subject, project_id, revision_id, head_sha, job_sha256, parameters_json, status, tester_quota_day)
      VALUES ('test-customer','test-project','test-revision',?,?,'{}','failed','2026-12-08')""", ('1'*40,'1'*64))
    if mode == 'partial':
        con.execute('CREATE TABLE web_tester_studio_grants(invitation_id TEXT)')
PY
}
check_db() {
  EXPECT="$1" python3 - <<'PY'
from pathlib import Path
import os
import sqlite3
expect = os.environ['EXPECT']
with sqlite3.connect(Path(os.environ['MOCK_ROOT']) / 'test.sqlite') as con:
    active = con.execute("SELECT COUNT(*) FROM d1_migrations WHERE name LIKE '018%'").fetchone()[0]
    assert active == (expect != 'rollback')
    assert con.execute('SELECT subject,request_id FROM web_tester_image_usage').fetchall() == [('test-customer','test-request')]
    assert con.execute('SELECT owner_subject,revision_id FROM web_cad_jobs').fetchall() == [('test-customer','test-revision')]
    if active:
        assert con.execute('SELECT invitation_id FROM web_tester_studio_pilot').fetchall() == []
        assert con.execute('SELECT invitation_id FROM web_tester_studio_grants').fetchall() == ([('a'*36,)] if expect == 'migrated' else [])
        assert con.execute('SELECT verified,transferred,initial_image_usage,initial_cad_usage FROM web_tester_studio_018_receipt').fetchall() == [(1, int(expect == 'migrated'), 1, 1)]
    else:
        assert con.execute('SELECT invitation_id FROM web_tester_studio_pilot').fetchall() == [('a'*36,)]
        assert con.execute("SELECT name FROM sqlite_master WHERE name='web_tester_studio_grants'").fetchall() == []
PY
}
script=scripts/web/apply_studio_profiles_migration.sh
bash -n "$script"
must_fail() {
  if MOCK_MODE="$1" bash "$script" "$2" > "$tmp/out" 2>&1; then
    echo "Expected failure: $1/$2"; exit 1
  fi
  grep -Fq "$3" "$tmp/out" || { echo "Unexpected failure: $1/$2"; cat "$tmp/out"; exit 1; }
  ! grep -Eq 'DO_NOT_PRINT_PRIVATE_ERROR|test-customer|aaaaaaaaaa|test-d1-token|test-request' "$tmp/out"
}
for scenario in 'configured-on|flags on the production configuration'   'live-on|flags on the production configuration' 'live-opaque|flags on the production configuration'   'live-unknown|flags on the production configuration' 'shared-preview|also present in Preview'   'denied|HTTP 403; Cloudflare error codes: 10000' 'binding-changed|changed during preflight'   'live-changed|changed during preflight'; do
  seed
  must_fail "${scenario%%|*}" apply "${scenario#*|}"
  test ! -f "$tmp/wrangler-called"
done
seed missing-history
must_fail '' apply 'migration history is not the expected protected sequence'
test ! -f "$tmp/wrangler-called"
seed partial
must_fail '' apply 'Unexpected partial 018 migration'
test ! -f "$tmp/wrangler-called"
seed
must_fail '' check '018 is required'
test ! -f "$tmp/wrangler-called"
must_fail wrong-grant apply 'Protected D1 migration 018 failed'
check_db rollback
for scenario in 'usage-changed|historical quota ledger counts changed' 'post-failure|Cloudflare error codes: 9999'; do
  seed
  must_fail "${scenario%%|*}" apply "${scenario#*|}"
  test -f "$tmp/wrangler-called"
  if [[ "${scenario%%|*}" == usage-changed ]]; then
    rm -f "$tmp/wrangler-called"
    must_fail '' check 'historical quota ledger counts changed'
    test ! -f "$tmp/wrangler-called"
  fi
done
seed expired
bash "$script" apply > "$tmp/out" 2>&1
check_db expired
seed
bash "$script" apply > "$tmp/out" 2>&1
grep -Fq 'Migration 018 and quota ledgers verified.' "$tmp/out"
check_db migrated
rm -f "$tmp/wrangler-called"
bash "$script" apply > "$tmp/out" 2>&1
MOCK_MODE=live-on bash "$script" check > "$tmp/out" 2>&1
grep -Fq 'migration 018 already present' "$tmp/out"
test ! -f "$tmp/wrangler-called"
echo 'Migration 018 production-gate fixtures PASS (local SQLite, no remote requests).'
