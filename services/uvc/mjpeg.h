/* mjpeg.h: a USB camera's MJPEG picture as I420 (mjpeg.c) */
#ifndef UVC_MJPEG_H
#define UVC_MJPEG_H
#include <stddef.h>
/* jpg (len bytes, its Huffman tables put back if left out) decoded into
   out (w x h I420): 0, or -1 (not a JPEG of w x h) */
int mjpeg_to_i420(const unsigned char * jpg, size_t len, unsigned char * out, int w, int h);
#endif
