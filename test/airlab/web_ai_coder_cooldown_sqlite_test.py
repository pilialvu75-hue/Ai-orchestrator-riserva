"""Exact D1 SQL contract using distinct SQLite connections and real concurrent writes."""
import pathlib
import re
import sqlite3
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor

ROOT = pathlib.Path(__file__).resolve().parents[2]
JS = (ROOT / 'scripts/web/d1_provider_cooldown_store.mjs').read_text()
SCHEMA = (ROOT / 'test/airlab/fixtures/ai_coder_provider_cooldown.sql').read_text()
NOW=1798000000

def stmt(name):
    match=re.search(r'const '+name+r' = `([^`]+)`;', JS)
    if not match:
        raise AssertionError(name)
    return match.group(1)

class Contract(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path=pathlib.Path(self.temp.name)/'synthetic.sqlite3'
        with sqlite3.connect(self.path) as db:
            db.executescript(SCHEMA)
            db.execute("INSERT INTO ai_coder_cooldown_clock VALUES (1,?)",(NOW,))

    def apply(self,digest,provider,status,ttl,now=NOW):
        with sqlite3.connect(self.path,timeout=5) as db:
            db.execute("BEGIN IMMEDIATE")
            db.execute(stmt('CLOCK'),(now,))
            db.execute(stmt('PRUNE_RECEIPTS'),(now,))
            db.execute(stmt('PRUNE_COOLDOWNS'),(now,))
            inserted=db.execute(stmt('INSERT_RECEIPT'),(digest,provider,status,ttl,now,NOW+300)).rowcount
            receipt=db.execute(stmt('READ_RECEIPT'),(digest,)).fetchall()
            active=db.execute(stmt('READ_COOLDOWN'),(provider,)).fetchall()
            watermark=db.execute(stmt('READ_CLOCK')).fetchall()
            return inserted,receipt,active,watermark

    def test_concurrent_longest_ttl_independent_provider_and_ready(self):
        inputs=[('1'*64,'gemini','rate_limited',600),('2'*64,'gemini','temporary',60),
                ('3'*64,'gemini','rate_limited',500),('4'*64,'gemini','ready',0),
                ('5'*64,'groq-gpt-oss-120b','temporary',120)]
        barrier=threading.Barrier(len(inputs))
        def worker(arg):
            barrier.wait(timeout=5)
            return self.apply(*arg)
        with ThreadPoolExecutor(max_workers=len(inputs)) as pool:
            result=list(pool.map(worker,inputs))
        self.assertTrue(all(x[0]==1 for x in result))
        with sqlite3.connect(self.path) as db:
            rows=db.execute('SELECT provider,status,expires FROM ai_coder_provider_cooldowns ORDER BY provider').fetchall()
        self.assertEqual(rows,[('gemini','rate_limited',NOW+600),('groq-gpt-oss-120b','temporary',NOW+120)])

    def test_concurrent_replay_does_not_extend(self):
        args=('1'*64,'gemini','rate_limited',300)
        with ThreadPoolExecutor(max_workers=2) as pool:
            results=list(pool.map(lambda _:self.apply(*args),range(2)))
        self.assertEqual(sorted(r[0] for r in results),[0,1])
        self.assertEqual(self.apply(*args,now=NOW+20)[2][0][-1],NOW+300)

    def test_rollback_does_not_prune_or_overwrite(self):
        args=('1'*64,'gemini','rate_limited',300)
        self.apply(*args)
        with self.assertRaises(sqlite3.IntegrityError):
            self.apply('2'*64,'gemini','temporary',60,now=NOW-1)
        with sqlite3.connect(self.path) as db:
            self.assertEqual(db.execute('SELECT count(*) FROM ai_coder_cooldown_receipts').fetchone()[0],1)
            self.assertEqual(db.execute('SELECT expires FROM ai_coder_provider_cooldowns').fetchone()[0],NOW+300)

    def test_missing_clock_and_invalid_status_fail_closed(self):
        with self.assertRaises(sqlite3.IntegrityError):
            self.apply('1'*64,'gemini','refused',60)
        with sqlite3.connect(self.path) as db:
            db.execute('DELETE FROM ai_coder_cooldown_clock')
        inserted,receipt,active,clock=self.apply('2'*64,'gemini','ready',0)
        self.assertEqual((inserted,receipt,active,clock),(0,[],[],[]))

if __name__=='__main__':
    unittest.main()
