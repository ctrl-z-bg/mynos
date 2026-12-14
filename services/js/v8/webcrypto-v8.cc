/* __crypto(op, ...) for jsd on V8: webcrypto.c, QuickJS's jsd's own, over
   v8/quickjs.h's few functions, made here of V8's. */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vector>
#include <v8.h>
#include "quickjs.h"

extern "C" JSValue webcrypto_call(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv);

using v8::Local;
using v8::Value;

/* a call: its handles, its exception (empty: none) */
struct JSContext {
  v8::Isolate * iso;
  Local<v8::Context> cx;
  std::vector<Local<Value>> v;
  Local<Value> exception;
  JSValue add(Local<Value> x) { v.push_back(x); JSValue r = { JSV_HANDLE, (int)v.size() - 1 }; return r; }
  Local<Value> get(JSValue x) {
    switch (x.kind) {
    case JSV_TRUE:  return v8::True(iso);
    case JSV_FALSE: return v8::False(iso);
    case JSV_HANDLE: return v[x.at];
    default: return v8::Undefined(iso);
    }
  }
};

static Local<v8::String> text(v8::Isolate * iso, const char * s)
{
  Local<v8::String> r;
  return v8::String::NewFromUtf8(iso, s).ToLocal(&r) ? r : v8::String::Empty(iso);
}

JSValue JS_ThrowPlainError(JSContext * cx, const char * fmt, ...)
{
  char b[256];
  va_list a;
  va_start(a, fmt); vsnprintf(b, sizeof b, fmt, a); va_end(a);
  cx->exception = v8::Exception::Error(text(cx->iso, b));
  return JS_EXCEPTION;
}
JSValue JS_ThrowTypeError(JSContext * cx, const char * fmt, ...)
{
  char b[256];
  va_list a;
  va_start(a, fmt); vsnprintf(b, sizeof b, fmt, a); va_end(a);
  cx->exception = v8::Exception::TypeError(text(cx->iso, b));
  return JS_EXCEPTION;
}
JSValue JS_ThrowOutOfMemory(JSContext * cx) { return JS_ThrowPlainError(cx, "OperationError: out of memory"); }
int JS_HasException(JSContext * cx) { return !cx->exception.IsEmpty(); }
JSValue JS_GetException(JSContext * cx)
{
  JSValue r = cx->add(cx->exception.IsEmpty() ? Local<Value>(v8::Undefined(cx->iso)) : cx->exception);
  cx->exception.Clear();
  return r;
}
void JS_FreeValue(JSContext *, JSValue) { }

uint8_t * JS_GetUint8Array(JSContext * cx, size_t * n, JSValueConst x)
{
  Local<Value> v = cx->get(x);
  *n = 0;
  if (!v->IsUint8Array()) { JS_ThrowTypeError(cx, "not a Uint8Array"); return NULL; }
  Local<v8::Uint8Array> a = v.As<v8::Uint8Array>();
  *n = a->ByteLength();
  return (uint8_t *)a->Buffer()->Data() + a->ByteOffset();
}
uint8_t * JS_GetArrayBuffer(JSContext * cx, size_t * n, JSValueConst x)
{
  Local<Value> v = cx->get(x);
  *n = 0;
  if (!v->IsArrayBuffer()) { JS_ThrowTypeError(cx, "not an ArrayBuffer"); return NULL; }
  *n = v.As<v8::ArrayBuffer>()->ByteLength();
  return (uint8_t *)v.As<v8::ArrayBuffer>()->Data();
}
JSValue JS_NewArrayBufferCopy(JSContext * cx, const uint8_t * b, size_t n)
{
  Local<v8::ArrayBuffer> a;
  if (!v8::ArrayBuffer::MaybeNew(cx->iso, n).ToLocal(&a)) return JS_ThrowOutOfMemory(cx);
  if (n) memcpy(a->Data(), b, n);
  return cx->add(a);
}

const char * JS_ToCString(JSContext * cx, JSValueConst x)
{
  v8::TryCatch t(cx->iso);
  v8::String::Utf8Value u(cx->iso, cx->get(x));
  if (!*u) { cx->exception = t.HasCaught() ? t.Exception() : v8::Exception::TypeError(text(cx->iso, "not a string")); return NULL; }
  char * s = (char *)malloc(u.length() + 1);
  if (!s) { JS_ThrowOutOfMemory(cx); return NULL; }
  memcpy(s, *u, u.length()); s[u.length()] = 0;
  return s;
}
void JS_FreeCString(JSContext *, const char * s) { free((void *)s); }
int JS_ToInt64(JSContext * cx, int64_t * r, JSValueConst x)
{
  v8::TryCatch t(cx->iso);
  if (cx->get(x)->IntegerValue(cx->cx).To(r)) return 0;
  cx->exception = t.Exception();
  return -1;
}

JSValue JS_NewArray(JSContext * cx) { return cx->add(v8::Array::New(cx->iso)); }
int JS_SetPropertyUint32(JSContext * cx, JSValueConst a, uint32_t i, JSValue v)
{
  if (v.kind == JSV_EXCEPTION) return -1;
  return cx->get(a).As<v8::Object>()->CreateDataProperty(cx->cx, i, cx->get(v)).FromMaybe(false) ? 1 : -1;
}

void webcrypto_v8(const v8::FunctionCallbackInfo<Value> & a)
{
  JSContext c;
  std::vector<JSValue> args;
  c.iso = a.GetIsolate();
  c.cx = c.iso->GetCurrentContext();
  for (int i = 0; i < a.Length(); i++) args.push_back(c.add(a[i]));
  JSValue r = webcrypto_call(&c, JS_FALSE, a.Length(), args.data());
  if (r.kind == JSV_EXCEPTION || JS_HasException(&c))
    c.iso->ThrowException(c.exception.IsEmpty() ? v8::Exception::Error(text(c.iso, "OperationError: the operation failed")) : c.exception);
  else a.GetReturnValue().Set(c.get(r));
}
