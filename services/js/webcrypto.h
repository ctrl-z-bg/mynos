/* jsd's Web Cryptography primitives (webcrypto.c): __crypto(op, ...) */
#ifndef WEBCRYPTO_H
#define WEBCRYPTO_H
#include "quickjs.h"
JSValue webcrypto_call(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv);
#endif
