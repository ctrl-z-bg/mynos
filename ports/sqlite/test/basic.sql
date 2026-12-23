-- the shell: tables, an index, a transaction undone, JSON, full text, R-tree,
-- a file mapped (mmap_size), VACUUM, a check at the end
CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT, n REAL);
WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<20000)
 INSERT INTO t SELECT i, 'name '||i, i*0.5 FROM c;
CREATE INDEX by_name ON t(name);
SELECT 'basic: sum', sum(n) FROM t;
BEGIN; DELETE FROM t WHERE id > 100; ROLLBACK;
SELECT 'basic: after a rollback', count(*) FROM t;
SELECT 'basic: json', json_extract('{"a":[1,2,{"b":42}]}', '$.a[2].b');
CREATE VIRTUAL TABLE f USING fts5(body);
INSERT INTO f VALUES('messages between services'), ('a small kernel'), ('services over messages');
SELECT 'basic: full text', count(*) FROM f WHERE f MATCH 'services AND messages';
CREATE VIRTUAL TABLE r USING rtree(id, x0, x1, y0, y1);
INSERT INTO r VALUES(1,0,10,0,10),(2,5,15,5,15),(3,20,30,20,30);
SELECT 'basic: r-tree', count(*) FROM r WHERE x0<=7 AND x1>=7 AND y0<=7 AND y1>=7;
SELECT 'basic: pi', round(pi(), 6), strftime('%Y', '2026-12-23');
PRAGMA mmap_size=67108864;
SELECT 'basic: mapped', count(*), sum(length(name)) FROM t;
INSERT INTO t SELECT id+100000, name, n FROM t;
SELECT 'basic: mapped, longer', count(*) FROM t;
DELETE FROM t WHERE id % 3 = 0;
VACUUM;
SELECT 'basic: check', integrity_check FROM pragma_integrity_check;
