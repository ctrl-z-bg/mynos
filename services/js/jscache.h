/* jsd's compiled-script cache (jscache.c) */
#ifndef JSCACHE_H
#define JSCACHE_H
#include <stddef.h>
#include "quickjs.h"
JSValue jscache_eval(JSContext * cx, const char * src, size_t len, const char * name);
JSValue jscache_eval_js(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv);
void jscache_stats(unsigned long * hits, unsigned long * misses, size_t * bytes);
#endif
