// Owner-operated, opt-in synchronization of one existing Cloudflare Access
// production tester policy. No changes to the site, invitation DB or owner policy.
import { pathToFileURL } from 'node:url';

const HOST = 'aivexus.pages.dev';
const API = 'https://api.cloudflare.com/client/v4/accounts/';
const UUID = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
const EMAIL = /^[^\s@<>*]{1,64}@[a-z0-9.-]+\.[a-z]{2,}$/i;
const MAX_HISTORY = 10000;
const MAX_ACTIVE = 100;
const MUTABLE = ['name','decision','include','exclude','require','session_duration',
  'approval_groups','approval_required','connection_rules','isolation_required',
  'mfa_config','policy_resolution_account_id','purpose_justification_prompt',
  'purpose_justification_required'];
const METADATA = ['id','account_id','app_count','reusable','created_at','updated_at'];
class SyncFailure extends Error {}
const fail = code => { throw new SyncFailure(code); };
export const safeSyncFailureCode = error => error instanceof SyncFailure &&
  /^[a-z0-9_:]{1,100}$/.test(error.message) ? error.message : 'unexpected_failure';
function stageFor(path,method) {
  if(path.startsWith('/d1/database/')) return path.endsWith('/query')?'invitation_query':'database_metadata';
  if(path.startsWith('/access/apps/')) return path.includes('/policies?')?'application_policy_list':'application';
  if(path.includes('/usage?')) return 'policy_usage';
  return method==='PUT'?'policy_update':'policy_read';
}
const checked = (condition, code) => { if (!condition) fail(code); };
const plain = x => x && typeof x === 'object' && !Array.isArray(x);
const canonical = x => Array.isArray(x) ? x.map(canonical) : plain(x)
  ? Object.fromEntries(Object.keys(x).sort().map(k => [k, canonical(x[k])])) : x;
const signature = x => JSON.stringify(canonical(x));
const same = (a,b) => signature(a) === signature(b);
function email(value) {
  checked(typeof value === 'string' && value.length <= 254 &&
    EMAIL.test(value) && !value.includes('..') &&
    value === value.trim().toLowerCase(), 'invalid_email');
  return value;
}
function emails(rules) {
  checked(Array.isArray(rules) && rules.length > 0 && rules.length <= MAX_ACTIVE + 1,
    'unexpected_include_rules');
  const values = rules.map(rule => {
    checked(plain(rule) && Object.keys(rule).length === 1 && plain(rule.email) &&
      Object.keys(rule.email).length === 1, 'non_email_selector');
    return email(rule.email.email.toLowerCase?.() ?? rule.email.email);
  });
  checked(new Set(values).size === values.length, 'duplicate_include');
  return values.sort();
}
const ruleEmails = values => values.map(value => ({email:{email:value}}));
function config(env) {
  const c = {
    account: env.INVITE_SYNC_ACCOUNT_ID, db: env.INVITE_SYNC_DB_ID,
    app: env.INVITE_SYNC_APP_ID, policy: env.INVITE_SYNC_POLICY_ID,
    ownerPolicy: env.INVITE_SYNC_OWNER_POLICY_ID, owner: env.INVITE_SYNC_OWNER_SUBJECT,
    ownerEmail: env.INVITE_SYNC_OWNER_EMAIL?.trim().toLowerCase(),
    policyName: env.INVITE_SYNC_POLICY_NAME,
    readToken: env.INVITE_SYNC_D1_READ_TOKEN, accessToken: env.INVITE_SYNC_ACCESS_TOKEN,
    enabled: env.INVITE_SYNC_ENABLED === 'true',
  };
  checked(/^[a-f0-9]{32}$/i.test(c.account ?? '') &&
    [c.db,c.app,c.policy,c.ownerPolicy].every(x=>UUID.test(x ?? '')) &&
    new Set([c.db,c.app,c.policy,c.ownerPolicy]).size === 4 &&
    typeof c.owner === 'string' && c.owner.length > 0 && c.owner.length <= 256 &&
    typeof c.policyName === 'string' && c.policyName.length > 0 &&
    c.policyName.length <= 128 &&
    typeof c.readToken === 'string' && c.readToken.length > 0 &&
    typeof c.accessToken === 'string' && c.accessToken.length > 0 &&
    c.readToken !== c.accessToken, 'configuration_missing_or_invalid');
  email(c.ownerEmail);
  return c;
}
async function request(fetcher, c, path, token, body, method = body === undefined ? 'GET' : 'POST') {
  // Requests can only target the documented account-relative Cloudflare paths.
  let response;
  const stage=stageFor(path,method);
  try {
    response = await fetcher(API + c.account + path, {
      method, redirect: 'error', signal: AbortSignal.timeout(15000),
      headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
      ...(body === undefined ? {} : {body:JSON.stringify(body)}),
    });
  } catch { fail('cloudflare_transport_failed:'+stage); }
  checked(response.ok, 'cloudflare_http_failed:'+stage+':'+(Number.isInteger(response.status)&&response.status>=100&&response.status<=599?response.status:0));
  let envelope;
  try { envelope=await response.json(); } catch { fail('cloudflare_invalid_json:'+stage); }
  checked(envelope?.success === true && envelope.result != null, 'cloudflare_api_failed:'+stage);
  return envelope;
}
async function readInvites(fetcher,c) {
  const metadata=(await request(fetcher,c,'/d1/database/'+c.db,c.readToken)).result;
  checked(metadata?.uuid === c.db && metadata.name === 'aivexus-web','wrong_database');
  // No invitation IDs, customer subjects, content, or other owner records leave D1.
  // Discover the additive profile table before building the snapshot. No
  // fallback on a malformed/error response: that could remove live testers.
  const schema=(await request(fetcher,c,'/d1/database/'+c.db+'/query',c.readToken,{
    sql:"SELECT COUNT(*) AS profile_schema FROM sqlite_master WHERE type='table' AND name='web_tester_profile_invitations'",
    params:[],
  })).result;
  checked(Array.isArray(schema)&&schema.length===1&&schema[0].success===true&&
    schema[0].results?.length===1&&[0,1].includes(schema[0].results[0]?.profile_schema)&&
    Number(schema[0].meta?.changes??-1)===0,'invitation_snapshot_invalid');
  const modern=schema[0].results[0].profile_schema===1;
  const legacyQuery="SELECT recipient_email AS email, MAX(CASE WHEN status IN ('pending','accepted') AND expires_at > unixepoch() THEN 1 ELSE 0 END) AS active FROM web_client_invitations WHERE owner_subject = ? GROUP BY recipient_email ORDER BY recipient_email LIMIT 10001";
  const unionQuery="SELECT recipient_email AS email, MAX(active) AS active FROM (SELECT recipient_email, CASE WHEN status IN ('pending','accepted') AND expires_at>unixepoch() THEN 1 ELSE 0 END AS active FROM web_client_invitations WHERE owner_subject=?1 UNION ALL SELECT recipient_email, CASE WHEN status='accepted' OR (status='pending' AND expires_at>unixepoch()) THEN 1 ELSE 0 END AS active FROM web_tester_profile_invitations WHERE owner_subject=?1) GROUP BY recipient_email ORDER BY recipient_email LIMIT 10001";
  const body={sql:modern?unionQuery:legacyQuery,params:[c.owner]};
  const result=(await request(fetcher,c,'/d1/database/'+c.db+'/query',c.readToken,body)).result;
  checked(Array.isArray(result) && result.length===1 && result[0].success===true &&
    Array.isArray(result[0].results) && result[0].results.length<=MAX_HISTORY &&
    Number(result[0].meta?.changes ?? -1)===0,'invitation_snapshot_invalid');
  const known=[], active=[];
  for(const row of result[0].results){
    checked(plain(row) && Object.keys(row).sort().join(',')==='active,email' &&
      (row.active===0 || row.active===1),'invitation_row_invalid');
    const address=email(row.email);
    known.push(address);
    if(row.active===1 && address!==c.ownerEmail) active.push(address);
  }
  checked(new Set(known).size===known.length && active.length<=MAX_ACTIVE,'invitation_limit');
  return {known:known.sort(),active:active.sort()};
}
function policyBody(policy) {
  checked(plain(policy),'unknown_policy_field:invalid_shape');
  const extra=Object.keys(policy).filter(k=>!MUTABLE.includes(k)&&!METADATA.includes(k));
  if(extra.length){
    // Diagnostic ONLY: "precedence" is documented on the application-policy
    // GET (order within an app), not on reusable-account GET/PUT. It is not
    // an admitted metadata field. All unclassified names/values stay private.
    const appPrecedence=extra.includes('precedence')?1:0;
    fail('unknown_policy_field:app_precedence_'+appPrecedence+
      ':unclassified_count_'+(extra.length-appPrecedence));
  }
  // Preserve all documented modifiable settings, including MFA, requirements,
  // exclusions, clipboard rules and session duration. Only include can change.
  return Object.fromEntries(MUTABLE.filter(k=>Object.hasOwn(policy,k)).map(k=>[k,policy[k]]));
}
async function readPolicies(fetcher,c) {
  const ac=async(path)=> (await request(fetcher,c,path,c.accessToken)).result;
  const app=await ac('/access/apps/'+c.app);
  checked(app.id===c.app && app.type==='self_hosted' && app.domain===HOST &&
    (!app.self_hosted_domains || same(app.self_hosted_domains,[HOST])) &&
    (!app.destinations || (Array.isArray(app.destinations) && app.destinations.length===1 &&
      app.destinations[0].type==='public' && app.destinations[0].uri===HOST &&
      !app.destinations[0].overrides?.length)),'wrong_application');
  const listed=await request(fetcher,c,'/access/apps/'+c.app+'/policies?per_page=50',c.accessToken);
  checked(Array.isArray(listed.result) && listed.result.length===2 &&
    (!listed.result_info || listed.result_info.total_count===2) &&
    same(listed.result.map(p=>p.id).sort(),[c.ownerPolicy,c.policy].sort()),
    'unexpected_application_policies');
  const prefix='/access/policies/';
  const [owner,target,usage]=await Promise.all([
    ac(prefix+c.ownerPolicy),ac(prefix+c.policy),
    request(fetcher,c,prefix+c.policy+'/usage?per_page=50',c.accessToken)
  ]);
  checked(owner.id===c.ownerPolicy && owner.decision==='allow' &&
    same(emails(owner.include),[c.ownerEmail]),'owner_rule_not_verified');
  checked(plain(target) && target.id===c.policy,'wrong_tester_policy_id');
  checked(target.name===c.policyName,'wrong_tester_policy_name');
  checked(target.decision==='allow','wrong_tester_policy_decision');
  // Cloudflare documents reusable/account_id/app_count as optional response
  // metadata on the account-scoped reusable-policy GET. Missing fields are
  // not authorization: require the independent exact app/policy list above
  // and mandatory sole-app usage proof below. Contradictory fields fail closed.
  checked(!Object.hasOwn(target,'reusable') || target.reusable===true,'wrong_tester_policy_reusable');
  checked(!Object.hasOwn(target,'account_id') || target.account_id===c.account,'wrong_tester_policy_account');
  checked(!Object.hasOwn(target,'app_count') || target.app_count===1,'wrong_tester_policy_app_count');
  checked(Array.isArray(usage.result?.apps) && usage.result.apps.length===1 &&
    usage.result.apps[0].id===c.app && Array.isArray(usage.result.cross_account) &&
    usage.result.cross_account.length===0 &&
    usage.result_info?.total_count===1,'tester_policy_used_elsewhere');
  const current=emails(target.include);
  const oldBody=policyBody(target);
  return {current,oldBody,fingerprint:signature({app,listed:listed.result,owner,target,usage:usage.result})};
}
export function planInvitationSync(snapshot, policy, ownerEmail) {
  // A pre-existing address not attributable to a recorded owner invitation may
  // be a deliberately managed legacy tester. Never remove it silently.
  const known=new Set([...snapshot.known,ownerEmail]);
  checked(policy.current.every(x=>known.has(x)),'untracked_existing_address');
  const target=snapshot.active.length?snapshot.active:[ownerEmail];
  const add=target.filter(x=>!policy.current.includes(x)).length;
  const remove=policy.current.filter(x=>!target.includes(x)).length;
  return {target,add,remove,active:snapshot.active.length};
}
export async function syncInvitations({env=process.env,mode='audit',fetcher=fetch}={}) {
  checked(mode==='audit'||mode==='apply','invalid_mode');
  const c=config(env);
  checked(mode==='audit'||c.enabled,'apply_not_enabled');
  const snapshot=await readInvites(fetcher,c);
  const state=await readPolicies(fetcher,c);
  const plan=planInvitationSync(snapshot,state,c.ownerEmail);
  const counts={active:plan.active,add:plan.add,remove:plan.remove};
  if(mode==='audit'||(!plan.add&&!plan.remove)) return {
    ...counts,status:mode==='audit'?'audit':'unchanged',
  };
  // No Cloudflare conditional update is documented; take a fresh snapshot and
  // refuse concurrency/drift before the one mutation. The application still
  // enforces revoked/expired D1 grants even between reconciliation runs.
  const before=await readPolicies(fetcher,c);
  const fresh=await readInvites(fetcher,c);
  checked(before.fingerprint===state.fingerprint&&same(fresh,snapshot),'concurrent_change');
  const body={...state.oldBody,include:ruleEmails(plan.target)};
  await request(fetcher,c,'/access/policies/'+c.policy,c.accessToken,body,'PUT');
  // Do not retry an uncertain PUT. A subsequent scheduled iteration rechecks.
  const after=await readPolicies(fetcher,c);
  checked(same(after.current,plan.target) &&
    same({...after.oldBody,include:body.include},body),'access_readback_mismatch');
  const latest=await readInvites(fetcher,c);
  checked(same(latest,snapshot),'invitation_changed_during_write');
  return {...counts,status:'applied_verified'};
}
if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href){
  try {
    const receipt=await syncInvitations({mode:process.argv[2]??'audit'});
    console.log(JSON.stringify(receipt)); // counts only, never email or API body.
  } catch (error) {
    // Only internally generated codes/stage and HTTP status; never upstream text,
    // request URL, tokens, identities, error objects or exception stacks.
    console.error('Invite synchronization failed: '+safeSyncFailureCode(error)+'; no success or delivery claimed.');
    process.exitCode=1;
  }
}
