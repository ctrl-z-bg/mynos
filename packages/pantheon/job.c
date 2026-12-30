/* job: Unix V7's side of Pantheon. The exchange disk (the second drive) has
   the request: block 0 "R cmdlen inlen", the command from block 1, its input
   from the next one. The answer: the output from block 2001, the errors after
   it, and last block 2000, "A status outlen errlen". K&R C, for V7's cc. */
#include <sgtty.h>
#define IN 1L
#define HDR 2000L
#define OUT 2001L
char b[512];
long atol();
int x;
long bk;
at(n) long n; { bk = n; lseek(x, n * 512L, 0); }
take(f, n) char *f; long n; {
	register int o, k;
	o = creat(f, 0666);
	while (n > 0) {
		read(x, b, 512); bk++;
		k = n > 512 ? 512 : (int)n;
		write(o, b, k);
		n -= k;
	}
	close(o);
}
long give(f) char *f; {
	register int i, k;
	long n;
	n = 0;
	if ((i = open(f, 0)) < 0) return (0L);
	while ((k = read(i, b, 512)) > 0) { write(x, b, 512); bk++; n += k; }
	close(i);
	return (n);
}
main() {
	struct sgttyb t;
	char *p;
	long c, n, o, e;
	int st, pid;
	x = open("/dev/rrl1", 2);
	if (x < 0) { write(2, "no exchange disk\n", 17); exit(1); }
	write(1, "P11-READY\n", 10);
	gtty(1, &t); stty(1, &t);	/* (waits until it is all printed) */
	do { at(0L); read(x, b, 512); } while (b[0] != 'R');
	for (p = b + 2; *p != ' '; p++);
	c = atol(b + 2); n = atol(p + 1);
	at(IN); take("/tmp/c", c); at(bk); take("/tmp/i", n);
	if ((pid = fork()) == 0) {
		close(x); chdir("/tmp");
		close(0); open("/tmp/i", 0);
		close(1); creat("/tmp/o", 0666);
		close(2); creat("/tmp/e", 0666);
		execl("/bin/sh", "sh", "/tmp/c", 0);
		exit(127);
	}
	while (wait(&st) != pid);
	at(OUT); o = give("/tmp/o"); e = give("/tmp/e");
	for (c = 0; c < 512; c++) b[c] = 0;
	sprintf(b, "A %u %ld %ld\n", st, o, e);
	at(HDR); write(x, b, 512);
	write(1, "P11-DONE\n", 9);
	for (;;) pause();
}
