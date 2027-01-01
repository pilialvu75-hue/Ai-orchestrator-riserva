#!/usr/bin/env bash
# Local-only fixture: every curl/npx operation is intercepted.
set -euo pipefail
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
export PATH="$tmp/bin:$PATH"
export FIXTURE_DB="$tmp/db.sqlite" FIXTURE_CALLS="$tmp/pages-calls" FIXTURE_APPLY="$tmp/apply-count"
export CLOUDFLARE_ACCOUNT_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export CLOUDFLARE_PAGES_PROJECT=aivexus CLOUDFLARE_API_TOKEN=fixture-pages-token
export CLOUDFLARE_D1_MIGRATION_TOKEN=fixture-d1-token
export MIGRATION_CONFIRMATION=APPLY_TESTER_MENU_PERMISSIONS_020
export FAKE_SCENARIO=''
cat > "$tmp/bin/curl" <<'PY'
#!/usr/bin/env python3
import sys,json,sqlite3,os,re
from pathlib import Path
from urllib.parse import urlparse
args=sys.argv[1:]
out=args[args.index('-o')+1]
url=args[-1]
account='a'*32
dbid='00000000-0000-4000-8000-000000000001'
base=f'https://api.cloudflare.com/client/v4/accounts/{account}'
scenario=os.environ.get('FAKE_SCENARIO','')
headers=[args[i+1] for i,x in enumerate(args) if x=='-H']
def respond(result):
    Path(out).write_text(json.dumps({'success':True,'result':result}))
    print('200',end='')
if url==base+'/pages/projects/aivexus':
    assert 'Authorization: Bearer fixture-pages-token' in headers
    f=Path(os.environ['FIXTURE_CALLS'])
    count=(int(f.read_text()) if f.exists() else 0)+1; f.write_text(str(count))
    production={'d1_databases':{'AIVEXUS_WEB_D1':{'id':dbid}},'env_vars':{}}
    live={'environment':'production','latest_stage':{'status':'success'},'env_vars':{},'id':'fixture-live'}
    if scenario=='flags-on':
        production['env_vars']['AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED']={'type':'plain_text','value':'true'}
    if scenario=='live-flag-on':
        live['env_vars']['AIVEXUS_WEB_TESTER_COMIC_ZERO_COST_VERIFIED']={'type':'plain_text','value':'true'}
    if scenario=='live-changed' and count>1: live['id']='other-live'
    preview={'d1_databases':{'AIVEXUS_WEB_D1':{'id':dbid}}} if scenario=='same-preview' else {'d1_databases':{}}
    respond({'name':'aivexus','subdomain':'other.pages.dev' if scenario=='wrong-project' else 'aivexus.pages.dev',
      'production_branch':'main','deployment_configs':{'production':production,'preview':preview},'canonical_deployment':live})
elif url==base+f'/d1/database/{dbid}':
    assert 'Authorization: Bearer fixture-d1-token' in headers
    respond({'uuid':dbid,'name':'wrong-db' if scenario=='wrong-db' else 'aivexus-web'})
elif url.startswith(base+f'/d1/database/{dbid}/time_travel/bookmark?timestamp='):
    assert 'Authorization: Bearer fixture-d1-token' in headers
    assert re.fullmatch(r'\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z',url.split('timestamp=')[1])
    respond({} if scenario=='no-bookmark' else {'bookmark':'00000001-00000002-00004e2f-aabbccddeeff00112233445566778899'})
elif url==base+f'/d1/database/{dbid}/query':
    assert 'Authorization: Bearer fixture-d1-token' in headers
    data=json.loads(Path(args[args.index('--data-binary')+1][1:]).read_text())
    assert data['params']==[]
    sql=data['sql'].strip()
    assert sql.startswith(('SELECT','PRAGMA')),sql
    c=sqlite3.connect(os.environ['FIXTURE_DB']); c.row_factory=sqlite3.Row
    rr=[dict(r) for r in c.execute(sql)]
    respond([{'success':True,'results':rr,'meta':{'changes':0}}])
else:
    raise AssertionError('unexpected URL '+url)
PY
cat > "$tmp/bin/npx" <<'PY'
#!/usr/bin/env python3
import json,sys,sqlite3,os
from pathlib import Path
a=sys.argv[1:]
assert a[:7]==['--yes','wrangler@4','d1','migrations','apply','AIVEXUS_WEB_D1','--remote']
assert a[7]=='--config' and len(a)==9
assert os.environ['CLOUDFLARE_API_TOKEN']=='fixture-d1-token'
config=Path(a[8]); j=json.loads(config.read_text())
assert j['d1_databases']==[{'binding':'AIVEXUS_WEB_D1','database_name':'aivexus-web',
 'database_id':'00000000-0000-4000-8000-000000000001','migrations_dir':'migrations'}]
files=list((config.parent/'migrations').iterdir())
assert [p.name for p in files]==['020_web_tester_menu_permissions.sql']
countfile=Path(os.environ['FIXTURE_APPLY'])
countfile.write_text(str((int(countfile.read_text()) if countfile.exists() else 0)+1))
if os.environ.get('FAKE_SCENARIO')=='runner-failed': sys.exit(1)
c=sqlite3.connect(os.environ['FIXTURE_DB'])
c.executescript('BEGIN;\n'+files[0].read_text()+"\nINSERT INTO d1_migrations(name) VALUES ('020_web_tester_menu_permissions.sql');\nCOMMIT;")
if os.environ.get('FAKE_SCENARIO')=='bad-receipt':
    c.execute('UPDATE web_tester_menu_020_receipt SET verified=0'); c.commit()
PY
chmod +x "$tmp/bin/curl" "$tmp/bin/npx"
reset_fixture() {
  rm -f "$FIXTURE_DB" "$FIXTURE_CALLS" "$FIXTURE_APPLY"
  python3 - <<'PY'
import os,sqlite3
from pathlib import Path
c=sqlite3.connect(os.environ['FIXTURE_DB'])
def migrate(name): c.executescript(Path('scripts/web/sql',name+'.sql').read_text())
for name in ['008_web_client_invitations','016_web_client_presence','014_web_cad_jobs','017_web_tester_studio_quota']:
    migrate(name)
i='00000000-0000-4000-8000-000000000042'
c.execute("INSERT INTO web_client_invitations(invitation_id,owner_subject,recipient_email,customer_subject,status,expires_at,accepted_at) VALUES (?,?,?,?, 'accepted',unixepoch()+86400,unixepoch())",(i,'owner','fixture@example.test','tester'))
c.execute("INSERT INTO web_tester_studio_pilot VALUES (1,?)",(i,))
c.execute("INSERT INTO web_tester_image_usage VALUES ('fixture-day','tester','fixture-request')")
c.execute("INSERT INTO web_cad_jobs(owner_subject,project_id,revision_id,head_sha,job_sha256,parameters_json,status,tester_quota_day) VALUES ('tester','project','revision','sha','hash','{}','verified','fixture-day')")
c.commit()
migrate('018_web_tester_studio_profiles'); migrate('019_web_tester_image_failures')
c.execute("INSERT INTO web_tester_image_failures VALUES ('tester','fixture-request')")
# Production 019 was applied as guarded SQL rather than Wrangler history.
# Preserve a pre-existing, higher-numbered migration exactly.
migrate('021_web_ai_coder_pilot_jobs')
c.execute("CREATE TABLE d1_migrations(name TEXT)")
c.executemany("INSERT INTO d1_migrations VALUES (?)",[(s,) for s in ['017_web_tester_studio_quota.sql','018_web_tester_studio_profiles.sql','021_web_ai_coder_pilot_jobs.sql']])
c.commit()
PY
}
script=scripts/web/apply_tester_menu_permissions_migration.sh
must_fail() {
  local scenario="$1" mode="$2" message="$3"
  reset_fixture
  if FAKE_SCENARIO="$scenario" bash "$script" "$mode" > "$tmp/log" 2>&1; then
    echo "Expected failure: $scenario / $mode" >&2; exit 1
  fi
  grep -Fq "$message" "$tmp/log" || { cat "$tmp/log" >&2; exit 1; }
  [[ ! -e "$FIXTURE_APPLY" ]] || { echo "unexpected migration invocation" >&2; exit 1; }
}
must_fail wrong-project apply 'Expected exact main production Pages binding'
must_fail same-preview apply 'production D1 binding is also present in Preview'
must_fail wrong-db apply 'Unexpected production D1 identity'
must_fail flags-on apply 'New tester/Comics flags must be demonstrably off'
must_fail live-flag-on apply 'New tester/Comics flags must be demonstrably off'
must_fail no-bookmark apply 'D1 Time Travel recovery point unavailable'
must_fail live-changed apply 'Production binding or deployment changed'
must_fail flags-on check 'Protected migration 020 is required'
reset_fixture
if MIGRATION_CONFIRMATION=wrong bash "$script" apply > "$tmp/log" 2>&1; then exit 1; fi
grep -Fq 'not explicitly confirmed' "$tmp/log"
[[ ! -e "$FIXTURE_APPLY" ]]
reset_fixture
python3 - <<'PY'
import sqlite3,os
c=sqlite3.connect(os.environ['FIXTURE_DB'])
c.execute('CREATE TABLE web_tester_profile_invitations(broken INTEGER)')
c.commit()
PY
if bash "$script" apply > "$tmp/log" 2>&1; then exit 1; fi
grep -Fq 'Unexpected partial 020 schema' "$tmp/log"
[[ ! -e "$FIXTURE_APPLY" ]]

reset_fixture
bash "$script" check > "$tmp/log" 2>&1
grep -Fq '020 absent' "$tmp/log"
[[ ! -e "$FIXTURE_APPLY" ]]
bash "$script" apply > "$tmp/log" 2>&1
grep -Fq 'counts-only transaction receipt verified' "$tmp/log"
grep -Eq 'bookmark SHA-256: [0-9a-f]{64}' "$tmp/log"
if grep -Fq '00000001-00000002-00004e2f-aabbccddeeff00112233445566778899' "$tmp/log"; then
  echo 'Raw bookmark leaked' >&2; exit 1
fi
[[ "$(cat "$FIXTURE_APPLY")" == 1 ]]
python3 - <<'PY'
import sqlite3,os
c=sqlite3.connect(os.environ['FIXTURE_DB'])
assert c.execute("SELECT legacy_invites,legacy_grants,legacy_image_usage,legacy_image_failures,legacy_cad_usage,verified FROM web_tester_menu_020_receipt").fetchall()==[(1,1,1,1,1,1)]
assert c.execute("SELECT recipient_email,status FROM web_client_invitations").fetchall()==[('fixture@example.test','accepted')]
assert c.execute("SELECT COUNT(*) FROM web_tester_profile_invitations").fetchone()==(0,)
assert c.execute("SELECT COUNT(*) FROM d1_migrations WHERE name='021_web_ai_coder_pilot_jobs.sql'").fetchone()==(1,)
assert c.execute("SELECT COUNT(*) FROM d1_migrations WHERE name='020_web_tester_menu_permissions.sql'").fetchone()==(1,)
try:
    c.execute("INSERT INTO web_client_invitations(invitation_id,owner_subject,recipient_email,status,expires_at) VALUES ('00000000-0000-4000-8000-000000000043','owner','other@example.test','pending',unixepoch()+86400)")
except sqlite3.IntegrityError as e:
    assert 'tester_profiles_required' in str(e)
else: raise AssertionError('legacy insert unexpectedly allowed')
PY
bash "$script" apply > "$tmp/log" 2>&1
grep -Fq 'already present' "$tmp/log"
[[ "$(cat "$FIXTURE_APPLY")" == 1 ]]
FAKE_SCENARIO=flags-on bash "$script" check > "$tmp/log" 2>&1
grep -Fq 'already present' "$tmp/log"
[[ "$(cat "$FIXTURE_APPLY")" == 1 ]]

reset_fixture
if FAKE_SCENARIO=runner-failed bash "$script" apply > "$tmp/log" 2>&1; then exit 1; fi
grep -Fq 'Protected D1 migration 020 failed' "$tmp/log"
[[ "$(cat "$FIXTURE_APPLY")" == 1 ]]
reset_fixture
if FAKE_SCENARIO=bad-receipt bash "$script" apply > "$tmp/log" 2>&1; then exit 1; fi
grep -Fq '020 migration receipt invalid' "$tmp/log"
[[ "$(cat "$FIXTURE_APPLY")" == 1 ]]
echo 'Migration 020 protected local fixtures PASS (SQLite; no remote requests).'
