(* ariadne --check-js: jsd (services/js) checked from MyNOS, for
   tools/run-tests.sh: its description against module Js', values, console,
   exceptions, contexts apart, an endless loop stopped. *)

let contains s sub =
  let n = String.length s and m = String.length sub in
  let rec go i = i + m <= n && (String.sub s i m = sub || go (i + 1)) in
  go 0

let run () =
  let ok = ref true in
  let check name cond =
    Printf.printf "ariadne: jsd: %-40s %s\n%!" name (if cond then "ok" else "FAIL");
    if not cond then ok := false in
  let shape (rs : Ipc.request_doc list) =
    List.map (fun (r : Ipc.request_doc) -> (r.case, r.name, r.args, r.reply, r.safe)) rs in
  let d = Ipc.describe "js" in
  check "described as js.ml says"
    (d.Ipc.protocol = Js.Protocol.id && shape d.requests = shape Js.Protocol.requests);
  let js = Js.connect () in
  let a = Js.create ~js () and b = Js.create ~js () in
  let r = Js.eval a "console.log('hi', 1 + 1); 6 * 7" in
  check "a value, and console" (r.ok && r.value = "42" && r.console = "hi 2\n");
  let r = Js.eval a "({a: [1, 'two'], b: null})" in
  check "an object, as JSON" (r.ok && r.value = {|{"a":[1,"two"],"b":null}|});
  let r = Js.eval ~name:"t.js" a "function f() { throw new TypeError('no ' + 'way') }\nf()" in
  check "an exception, its message and stack"
    ((not r.ok) && String.starts_with ~prefix:"TypeError: no way" r.value
     && contains r.value "t.js");
  ignore (Js.eval a "var shared = 'a'");
  let r = Js.eval b "typeof shared" in
  check "two contexts, apart" (r.ok && r.value = "undefined");
  let t0 = Unix.gettimeofday () in
  let r = Js.eval b "for (;;) {}" in
  let took = Unix.gettimeofday () -. t0 in
  (* (stopped when the run's script has had its 20 s: jsd's RUN_MS, since
     a real app's start under QEMU took more than 5) *)
  check "an endless loop, stopped" ((not r.ok) && took < 25.);
  let r = Js.eval b "1 + 1" in
  check "and the context goes on" (r.ok && r.value = "2");
  (* the stack: deep recursion as pages use it; an endless one a
     RangeError, jsd still there *)
  let r = Js.eval b "function deep(n) { return n === 0 ? 0 : 1 + deep(n - 1); } deep(9000)" in
  check "a recursion 9000 deep (as browsers allow)" (r.ok && r.value = "9000");
  let r = Js.eval b "function down() { return down() + 1; } try { down(); 'no' } catch (e) { e instanceof RangeError ? 'RangeError' : String(e) }" in
  check "an endless recursion: a RangeError" (r.ok && r.value = "RangeError");
  let r = Js.eval b "2 + 2" in
  check "and the context goes on after it" (r.ok && r.value = "4");
  let r = Js.eval b {|const rnd = globalThis[__private("__random")];
    const x = new Uint8Array(rnd(32)), y = new Uint8Array(rnd(32));
    x.length === 32 && x.some(v => v !== 0) && x.join() !== y.join()|} in
  check "random bytes, the kernel's" (r.ok && r.value = "true");
  (* jsd's own functions and a context's entries: private names, none
     on the global a script lists but __private's two *)
  let r = Js.eval b {|Object.getOwnPropertyNames(globalThis).filter(k => k.startsWith("__")).sort().join()|} in
  check "no __ globals but __private, __privateKeys" (r.ok && r.value = "__private,__privateKeys");
  ignore (Js.eval b {|globalThis[__private("__probe")] = (a, s) => a + s.length|});
  let r = Js.run b "__probe" {|[40, "ab"]|} in
  check "an entry called (Js.run)" (r.ok && r.value = "42");
  let r = Js.run b "__nothing" "[]" in
  check "an entry not there: an exception" (not r.ok);
  let r = Js.eval b "Promise.reject(new Error('nobody took it')); 1" in
  check "a rejection no one handles: told" (r.ok && String.length r.console > 0
                                             && (let m = "Uncaught (in promise)" in
                                                 let n = String.length m and c = r.console in
                                                 let rec has i = i + n <= String.length c && (String.sub c i n = m || has (i + 1)) in has 0));
  let r = Js.eval b "Promise.reject(1).catch(() => {}); 2" in
  check "and one handled: not told" (r.ok && r.console = "");
  Js.destroy a;
  check "a context destroyed is gone"
    (match Js.eval a "1" with _ -> false | exception Ipc.Remote_error _ -> true);
  Js.destroy b;
  print_endline (if !ok then "ariadne: jsd: all checks passed" else "ariadne: jsd: FAIL");
  if not !ok then exit 1
