import { DatabaseSync } from 'node:sqlite';
import { createHmac, randomBytes } from 'node:crypto';
import { closeSync, lstatSync, openSync, realpathSync } from 'node:fs';
import { isAbsolute, join, parse, resolve } from 'node:path';
import { verifyWindowsOwnerRoot } from './windows-adapter.mjs';

const FILE='copilot-request-journal-v1.sqlite';
const MAX_ROWS=4096, MAX_BYTES=16*1024*1024;
const hex=value=>typeof value==='string' && /^[a-f0-9]{64}$/.test(value);
const validId=value=>typeof value==='string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);
const samePath=(a,b)=>process.platform==='win32'?a.toLowerCase()===b.toLowerCase():a===b;
const schema=`
CREATE TABLE meta (id INTEGER PRIMARY KEY CHECK(id=1), version INTEGER NOT NULL CHECK(version=1),
  journal TEXT NOT NULL, owner TEXT NOT NULL, salt TEXT NOT NULL) STRICT;
CREATE TABLE receipts (request_key TEXT PRIMARY KEY NOT NULL, digest TEXT NOT NULL,
  lease TEXT NOT NULL, state TEXT NOT NULL CHECK(state IN ('reserved','settled','uncertain'))) STRICT;
`;
const MAC=(salt,kind,value)=>createHmac('sha256',Buffer.from(salt,'hex')).update(JSON.stringify([kind,value])).digest('hex');

function checkedPath(root,name,optional=false){
  const file=join(root,name);
  // lstat, not existsSync: a dangling link must never look absent.
  let info;
  try { info=lstatSync(file); }
  catch(e){if(optional&&e?.code==='ENOENT') return null;throw e;}
  if(!info.isFile()||info.isSymbolicLink()||info.nlink!==1||info.size>MAX_BYTES||
      !samePath(realpathSync(file),file))throw new Error('Journal storage unverified');
  if(process.platform!=='win32'&&(info.uid!==process.getuid()||(info.mode&0o077)!==0))
    throw new Error('Journal file not private');
  return info;
}

async function verifiedRoot(root){
  if(typeof root!=='string'||!isAbsolute(root)||!samePath(resolve(root),root)||
    samePath(parse(root).root,root)||!samePath(realpathSync(root),root))
    throw new Error('Dedicated journal root required');
  if(process.platform==='win32') {
    await verifyWindowsOwnerRoot(root,{journal:true});
  } else {
    if(!['linux','darwin'].includes(process.platform)||typeof process.getuid!=='function')
      throw new Error('Unsupported journal platform');
    const info=lstatSync(root);
    if(!info.isDirectory()||info.uid!==process.getuid()||(info.mode&0o777)!==0o700)
      throw new Error('Journal root not owner-only');
  }
  return root;
}

/** Explicit one-time setup for a NEW owner-only root; never open/replace an
 * existing database. No production launcher invokes this. If initialization
 * fails, leave the file for inspection instead of silently resetting state.
 */
export async function initializeOwnerRequestJournal({enabled=false,root,ownerId,journalId}={}){
  if(enabled!==true||!validId(ownerId)||!hex(journalId))throw new Error('Journal disabled');
  await verifiedRoot(root);
  for(const name of [FILE,FILE+'-journal',FILE+'-wal',FILE+'-shm']){
    if(checkedPath(root,name,true))throw new Error('Journal storage already exists');
  }
  const file=join(root,FILE);
  // Windows elevated processes can assign a default Administrators owner
  // despite inherited user-only permissions. CreateNew with an explicit SID
  // and protected ACL at creation, never modify an existing DB's ACL.
  if(process.platform==='win32')await verifyWindowsOwnerRoot(root,{createJournal:true});
  else closeSync(openSync(file,'wx',0o600));
  const db=new DatabaseSync(file,{allowExtension:false,timeout:250});
  try {
    db.exec('PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF; BEGIN IMMEDIATE;');
    db.exec(schema);
    const salt=randomBytes(32).toString('hex');
    db.prepare('INSERT INTO meta VALUES (1,1,?,?,?)').run(journalId,MAC(salt,'owner',ownerId),salt);
    db.exec('COMMIT;');
  } finally {db.close();}
}

/** One owner, one persistent identity, finite append-only namespace.
 * No prompts, text answers, access tokens, session/bearer proofs, raw IDs,
 * raw prompt digests, cost counters or owner-provided secrets persist.
 * SQLite rollback journal and FULL synchronous commits on local verified
 * storage. No automatic creation, pruning, recovery authorization, or reset.
 * Caller must retain the previously commissioned root and journalId.
 */
export async function openOwnerRequestJournal({enabled=false,root,ownerId,journalId}={}){
  if(enabled!==true||!validId(ownerId)||!hex(journalId))throw new Error('Journal disabled');
  await verifiedRoot(root);
  const rootInfo=lstatSync(root), original=checkedPath(root,FILE);
  function checkStorage(){
    const current=lstatSync(root),info=checkedPath(root,FILE);
    if(!current.isDirectory()||current.isSymbolicLink()||
       current.dev!==rootInfo.dev||current.ino!==rootInfo.ino||
       !samePath(realpathSync(root),root)||info.dev!==original.dev||info.ino!==original.ino||
       (process.platform!=='win32'&&(current.uid!==process.getuid()||(current.mode&0o777)!==0o700)))
      throw new Error('Journal identity changed');
    // SQLite may legitimately recover a hot rollback journal; never accept
    // unexpected WAL/SHM or redirected sidecar paths.
    checkedPath(root,FILE+'-journal',true);
    if(checkedPath(root,FILE+'-wal',true)||checkedPath(root,FILE+'-shm',true))
      throw new Error('Unexpected journal mode');
  }
  checkStorage();
  const db=new DatabaseSync(join(root,FILE),{allowExtension:false,timeout:250});
  let closed=false;
  try {
    if(db.prepare('PRAGMA journal_mode').get().journal_mode!=='delete')throw new Error('Unexpected journal mode');
    db.exec('PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF;');
    if(db.prepare('PRAGMA synchronous').get().synchronous!==2||
       db.prepare('PRAGMA quick_check(1)').get().quick_check!=='ok')
      throw new Error('Journal integrity unverified');
    const objects=db.prepare("SELECT name,type,sql FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY name").all();
    const normalize=sql=>typeof sql==='string'?sql.replace(/\s+/g,' ').trim():'';
    const expected=schema.trim().split(';').filter(x=>x.trim()).map(normalize);
    if(objects.length!==2||objects[0].name!=='meta'||objects[1].name!=='receipts'||
       objects.some((x,i)=>x.type!=='table'||normalize(x.sql)!==expected[i]))throw new Error('Unknown journal schema');
    const rows=db.prepare('SELECT * FROM meta').all(),meta=rows[0];
    if(rows.length!==1||meta.id!==1||meta.version!==1||!hex(meta.salt)||meta.journal!==journalId||
      meta.owner!==MAC(meta.salt,'owner',ownerId))throw new Error('Journal identity mismatch');
    const count=db.prepare('SELECT count(*) AS n FROM receipts');
    if(count.get().n>MAX_ROWS)throw new Error('Journal capacity exceeded');
    const select=db.prepare('SELECT digest,lease,state FROM receipts WHERE request_key=?');
    const pending=db.prepare("SELECT 1 AS pending FROM receipts WHERE state IN ('reserved','uncertain') LIMIT 1");
    const insert=db.prepare("INSERT INTO receipts VALUES (?,?,?,'reserved')");
    const settle=db.prepare("UPDATE receipts SET state=? WHERE request_key=? AND lease=? AND state='reserved'");
    function transaction(fn){
      if(closed)throw new Error('Journal closed');
      checkStorage();
      db.exec('BEGIN IMMEDIATE');
      try{
        const result=fn();
        db.exec('COMMIT');
        return result;
      }catch(e){try{db.exec('ROLLBACK');}catch{}throw new Error('Journal transaction unverified');}
    }
    function key(input){
      if(input?.ownerId!==ownerId||!validId(input.requestId))throw new Error('Journal owner/request mismatch');
      return MAC(meta.salt,'request',input.requestId);
    }
    return Object.freeze({
      reserve(input){
        if(!hex(input?.requestDigest))throw new Error('Invalid request digest');
        const requestKey=key(input),digest=MAC(meta.salt,'digest',input.requestDigest);
        return transaction(()=>{
          const previous=select.get(requestKey);
          if(previous){
            if(previous.digest!==digest)return {status:'request_conflict'};
            if(previous.state==='settled')return {status:'request_replay_unavailable'};
            if(previous.state==='reserved')return {status:'in_progress'};
            return {status:'owner_cleanup_unverified'};
          }
          if(pending.get())return {status:'owner_cleanup_unverified'};
          if(count.get().n>=MAX_ROWS)return {status:'capacity_reached'};
          const lease=randomBytes(32).toString('hex');
          if(insert.run(requestKey,digest,lease).changes!==1)throw new Error('Reservation unverified');
          return {status:'reserved',lease};
        });
      },
      finish(input){
        const requestKey=key(input);
        if(!hex(input?.lease)||!['settled','uncertain'].includes(input.state))throw new Error('Invalid settlement');
        return transaction(()=>{
          if(settle.run(input.state,requestKey,input.lease).changes!==1)throw new Error('Settlement unverified');
          return true;
        });
      },
      close(){if(!closed){db.close();closed=true;}},
    });
  }catch(e){db.close();throw new Error('Journal unavailable or invalid');}
}
