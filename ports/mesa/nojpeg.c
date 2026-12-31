/* VirtualGL's JPEG is for its own network client: not here */
#include <turbojpeg.h>
tjhandle tjInitCompress(void) { return 0; }
tjhandle tjInitDecompress(void) { return 0; }
char * tjGetErrorStr(void) { return (char *)"no JPEG in this build"; }
int tjDestroy(tjhandle h) { return 0; }
unsigned long tjBufSize(int w, int h, int s) { return 0; }
unsigned long tjBufSizeYUV(int w, int h, int s) { return 0; }
int tjEncodeYUV2(tjhandle h, unsigned char * a, int w, int p, int hh, int ps, unsigned char * d, int s, int f) { return -1; }
int tjCompress2(tjhandle h, const unsigned char * a, int w, int p, int hh, int pf, unsigned char ** j, unsigned long * js, int ss, int q, int f) { return -1; }
int tjDecompress2(tjhandle h, const unsigned char * j, unsigned long js, unsigned char * d, int w, int p, int hh, int pf, int f) { return -1; }
