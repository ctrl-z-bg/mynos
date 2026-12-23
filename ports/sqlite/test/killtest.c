/* killtest DATABASE MODE ROUNDS [MAPPED]: writers killed (SIGKILL) in the middle of
   their transactions, as others write and read (mynos-sj4f).

   Each transaction moves an amount between two accounts and writes a line
   in a log: whoever looks, at any time, finds the same total, and as many
   lines as the accounts' counters say. MODE is a journal mode: wal, delete,
   truncate, persist. MAPPED: so many bytes of the database read through a
   mapping (PRAGMA mmap_size), while the others write it with write. */
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include "sqlite3.h"

#define ACCOUNTS 200
#define WRITERS 3

static const char * path, * mode, * mapped = "0";

static void die(sqlite3 * db, const char * what)
{
  printf("killtest: FAIL: %s: %s (%d, errno %d)\n", what, sqlite3_errmsg(db), sqlite3_extended_errcode(db), errno);
  fflush(stdout);
  _exit(1);
}

static void run(sqlite3 * db, const char * sql)
{
  if (sqlite3_exec(db, sql, 0, 0, 0) != SQLITE_OK) die(db, sql);
}

static sqlite3 * open_db(void)
{
  sqlite3 * db;
  char sql[100];

  if (sqlite3_open(path, &db) != SQLITE_OK) die(db, "open");
  sqlite3_busy_timeout(db, 60000);
  /* (a small cache: pages reach the file before the commit) */
  run(db, "PRAGMA cache_size=10; PRAGMA synchronous=NORMAL;");
  snprintf(sql, sizeof sql, "PRAGMA mmap_size=%s", mapped);
  run(db, sql);
  return db;
}

static long long number(sqlite3 * db, const char * sql)
{
  sqlite3_stmt * s;
  long long n;

  if (sqlite3_prepare_v2(db, sql, -1, &s, 0) != SQLITE_OK || sqlite3_step(s) != SQLITE_ROW) die(db, sql);
  n = sqlite3_column_int64(s, 0);
  sqlite3_finalize(s);
  return n;
}

static void writer(unsigned seed)
{
  sqlite3 * db = open_db();
  char sql[600];

  for (;;) {
    int from = rand_r(&seed) % ACCOUNTS, to = rand_r(&seed) % ACCOUNTS, much = rand_r(&seed) % 100;

    snprintf(sql, sizeof sql,
             "BEGIN IMMEDIATE;"
             "UPDATE accounts SET amount = amount - %d, moves = moves + 1 WHERE id = %d;"
             "UPDATE accounts SET pad = randomblob(400) WHERE id %% 7 = %d;"
             "INSERT INTO log(a, b, much) VALUES(%d, %d, %d);"
             "UPDATE accounts SET amount = amount + %d WHERE id = %d;"
             "COMMIT;", much, from, from % 7, from, to, much, much, to);
    run(db, sql);
  }
}

static pid_t start(unsigned seed)
{
  pid_t pid = fork();

  if (pid == 0) writer(seed);
  if (pid < 0) { perror("killtest: fork"); exit(1); }
  return pid;
}

int main(int argc, char ** argv)
{
  sqlite3 * db;
  sqlite3_stmt * s;
  pid_t pids[WRITERS];
  char sql[100];
  int round, rounds, i, status, bad = 0;
  long long log = 0;

  if (argc != 4 && argc != 5) { fprintf(stderr, "usage: killtest DATABASE MODE ROUNDS [MAPPED]\n"); return 2; }
  if (argc == 5) mapped = argv[4];
  path = argv[1]; mode = argv[2]; rounds = atoi(argv[3]);
  setvbuf(stdout, 0, _IOLBF, 0);
  for (i = 0; i < 4; i++) {
    static const char * tails[] = { "", "-wal", "-shm", "-journal" };
    char name[300];

    snprintf(name, sizeof name, "%s%s", path, tails[i]);
    unlink(name);
  }
  db = open_db();
  snprintf(sql, sizeof sql, "PRAGMA journal_mode=%s", mode);
  if (sqlite3_prepare_v2(db, sql, -1, &s, 0) != SQLITE_OK || sqlite3_step(s) != SQLITE_ROW) die(db, sql);
  if (strcmp((const char *)sqlite3_column_text(s, 0), mode)) {
    printf("killtest: FAIL: journal mode %s, asked for %s\n", sqlite3_column_text(s, 0), mode);
    return 1;
  }
  sqlite3_finalize(s);
  run(db, "CREATE TABLE accounts(id INTEGER PRIMARY KEY, amount, moves, pad);"
          "CREATE TABLE log(n INTEGER PRIMARY KEY, a, b, much); CREATE INDEX by_much ON log(much);"
          "WITH RECURSIVE c(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM c WHERE i < 199)"
          " INSERT INTO accounts SELECT i, 1000, 0, randomblob(400) FROM c;");
  sqlite3_close(db);                            /* no connection crosses a fork */
  for (i = 0; i < WRITERS; i++) pids[i] = start(i + 1);
  for (round = 0; round < rounds; round++) {
    unsigned seed = round * 7919 + 1;
    long long total, moves, now;

    usleep(20000 + rand_r(&seed) % 60000);
    i = round % WRITERS;
    kill(pids[i], SIGKILL);
    if (waitpid(pids[i], &status, 0) != pids[i] || !WIFSIGNALED(status)) {
      printf("killtest: FAIL: writer %d ended by itself (%x)\n", i, status);
      bad++;
    }
    pids[i] = 0;
    db = open_db();
    run(db, "BEGIN");
    total = number(db, "SELECT sum(amount) FROM accounts");
    moves = number(db, "SELECT sum(moves) FROM accounts");
    now = number(db, "SELECT count(*) FROM log");
    if (sqlite3_prepare_v2(db, "PRAGMA integrity_check", -1, &s, 0) != SQLITE_OK || sqlite3_step(s) != SQLITE_ROW)
      die(db, "integrity_check");
    if (total != ACCOUNTS * 1000 || moves != now || now < log || strcmp((const char *)sqlite3_column_text(s, 0), "ok")) {
      printf("killtest: FAIL: round %d: total %lld, moves %lld, log %lld (it was %lld), %s\n", round, total, moves, now,
             log, sqlite3_column_text(s, 0));
      bad++;
    }
    log = now;
    sqlite3_finalize(s);
    run(db, "COMMIT");
    sqlite3_close(db);
    pids[i] = start(round + 100);
  }
  for (i = 0; i < WRITERS; i++) { kill(pids[i], SIGKILL); waitpid(pids[i], &status, 0); }
  printf("killtest: %s, %d writers killed, %lld transactions: %s\n", mode, rounds, log,
         bad ? "FAIL" : log > 0 ? "ok" : "FAIL: none");
  return bad || log == 0;
}
