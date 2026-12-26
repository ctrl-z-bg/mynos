/* What webcrypto.c uses of QuickJS's API, for jsd on V8 (webcrypto-v8.cc):
   the same file serves both engines, compiled with this header in place of
   QuickJS's (ports/v8/jsd-inside.sh). A value here is a place in the
   call's own list of V8 handles: nothing to free. */
#ifndef JSD_V8_QUICKJS_H
#define JSD_V8_QUICKJS_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct JSContext JSContext;
enum { JSV_HANDLE, JSV_EXCEPTION, JSV_TRUE, JSV_FALSE };
typedef struct { int kind, at; } JSValue;
typedef JSValue JSValueConst;

static inline JSValue jsv(int kind) { JSValue v = { kind, 0 }; return v; }
#define JS_EXCEPTION jsv(JSV_EXCEPTION)
#define JS_TRUE      jsv(JSV_TRUE)
#define JS_FALSE     jsv(JSV_FALSE)

/* (each sets the exception, and returns JS_EXCEPTION) */
JSValue JS_ThrowPlainError(JSContext * cx, const char * fmt, ...) __attribute__((format(printf, 2, 3)));
JSValue JS_ThrowTypeError(JSContext * cx, const char * fmt, ...) __attribute__((format(printf, 2, 3)));
JSValue JS_ThrowOutOfMemory(JSContext * cx);
int JS_HasException(JSContext * cx);
JSValue JS_GetException(JSContext * cx);      /* taken: none is set after */
void JS_FreeValue(JSContext * cx, JSValue v);

/* the bytes of a Uint8Array, of an ArrayBuffer; NULL with an exception if
   the value is not one (an empty one's may be NULL too) */
uint8_t * JS_GetUint8Array(JSContext * cx, size_t * n, JSValueConst v);
uint8_t * JS_GetArrayBuffer(JSContext * cx, size_t * n, JSValueConst v);
JSValue JS_NewArrayBufferCopy(JSContext * cx, const uint8_t * b, size_t n);

const char * JS_ToCString(JSContext * cx, JSValueConst v);
void JS_FreeCString(JSContext * cx, const char * s);
int JS_ToInt64(JSContext * cx, int64_t * r, JSValueConst v);

JSValue JS_NewArray(JSContext * cx);
int JS_SetPropertyUint32(JSContext * cx, JSValueConst a, uint32_t i, JSValue v);

#ifdef __cplusplus
}
#endif
#endif
