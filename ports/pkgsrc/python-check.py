# Checks of pkgsrc's Python in MyNOX (tryboot-python.sh, mynos-7wqy.40): a line each,
# "try-...", and a traceback after 60 s if it hangs (mynos-7wqy.43)
import sys, os, time, faulthandler
faulthandler.dump_traceback_later(60, exit=True)
t0 = time.time()
print("try-py", sys.version.split()[0], sys.platform, os.uname().sysname)
print("try-platform", sys.platform == "linux")   # (mynos-7wqy.53)
for m in ["hashlib", "ssl", "sqlite3", "dbm.ndbm", "ctypes", "decimal", "lzma", "bz2", "zlib", "json", "threading", "subprocess"]:
    print("try-import", m, flush=True); __import__(m)
import hashlib, ssl, sqlite3, dbm.ndbm, ctypes, decimal, lzma, bz2, zlib, json, threading, subprocess
print("try-hash", hashlib.sha256(b"abc").hexdigest()[:12], ssl.OPENSSL_VERSION.split()[1])
db = sqlite3.connect(":memory:"); db.execute("create table t (x)"); db.executemany("insert into t values (?)", [(i,) for i in range(1000)])
print("try-sqlite", db.execute("select sum(x) from t").fetchone()[0])
print("try-ctypes", ctypes.CDLL(None).strlen(b"hello"))
print("try-decimal", decimal.Decimal(1) / decimal.Decimal(7))
print("try-lzma", len(lzma.compress(b"x" * 10000)) < 200, zlib.decompress(zlib.compress(b"ok")).decode())
r = []
ts = [threading.Thread(target=lambda i=i: r.append(sum(range(i * 100000)))) for i in range(4)]
[t.start() for t in ts]; [t.join() for t in ts]
print("try-threads", len(r))
print("try-sub", subprocess.run([sys.executable, "-c", "print(\"from-a-child\")"], capture_output=True, text=True).stdout.strip())
d = dbm.ndbm.open("/tmp/try-ndbm", "c"); d[b"k"] = b"v"; d.close()
print("try-ndbm", dbm.ndbm.open("/tmp/try-ndbm", "r")[b"k"].decode())
import asyncio, shutil
open("/tmp/try-a", "w").write("copied"); shutil.copy2("/tmp/try-a", "/tmp/try-b"); print("try-copy2", open("/tmp/try-b").read())
async def child():
    p = await asyncio.create_subprocess_exec(sys.executable, "-c", "print(5)", stdout=asyncio.subprocess.PIPE)
    return (await p.communicate())[0].decode().strip()
print("try-asyncio", asyncio.run(asyncio.wait_for(child(), 30)))
# processes that share a semaphore and a pipe's lock (mynos-7wqy.54)
import multiprocessing
def square(x): return x * x
def add(q, lock, total, n):
    for i in range(n):
        with lock: total.value += 1
    q.put(n)
mp = multiprocessing.get_context("fork")
with mp.Pool(4) as pool: print("try-pool", sum(pool.map(square, range(200))))
q, lock, total = mp.Queue(), mp.Lock(), mp.Value("i", 0, lock=False)
ps = [mp.Process(target=add, args=(q, lock, total, 500)) for i in range(4)]
[p.start() for p in ps]; got = sum(q.get(timeout=30) for p in ps); [p.join() for p in ps]
print("try-mp", got, total.value)
print("try-time %.2f" % (time.time() - t0))
