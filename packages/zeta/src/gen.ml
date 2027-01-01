(* Zeta's code generator (doc/SPEC.md): the typed IR of Check to Z80
   assembly for zasm, the runtime routines the code uses, the RAM's layout,
   the cartridge's header and boot, and the ROM.

   Values: an 8-bit one in A, a 16-bit one in HL. Globals, parameters and
   locals live at fixed addresses (SPEC §A5); a call stores its arguments
   in the callee's parameters, through the stack when an argument calls a
   procedure itself. Conditions become jumps. This first generator is
   plain: the register allocation of loop counters, the overlay of frames
   and the peephole come later (bd mynos-3rsx.3, M4). *)

open Check

exception Error of string

let fail fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt

(* ---------------------------------------------------------------- the runtime library *)

type routine = {
  rname : string;
  text : string;
  deps : string list;
  ram : (string * int * int option) list;     (* name, size, first value *)
  provides : string list;
}

let runtime_dir = ref ""

(* the 128K's second screen for a world's room change: off when the code
   would pass 0xC000, where bank 7 is (zt builds again without it) *)
let shadow_ok = ref true
(* the Spectrum's sprites pre-shifted in 4 positions, not 8 (SPEC §B2):
   an odd x is drawn at the even one before it; zt's choice when 8 do
   not fit in the memory *)
let half_shifts = ref false
let shadow_full = "zx128: the code must end below 0xC000"

(* the machine built: msx1, zx48, zx128 *)
let target = ref "msx1"
let zx () = String.length !target >= 2 && String.sub !target 0 2 = "zx"

let find_runtime () =
  if !runtime_dir <> "" then !runtime_dir
  else
    let exe = Filename.dirname Sys.executable_name in
    let candidates = [ Filename.concat exe "runtime"; Filename.concat exe "../runtime";
                       Filename.concat exe "../../runtime"; "/usr/local/pkg/zeta/runtime";
                       "packages/zeta/runtime" ] in
    match List.find_opt (fun d -> Sys.file_exists (Filename.concat d "bios.inc")) candidates with
    | Some d -> d
    | None -> fail "the runtime is not found (ZETA_RUNTIME, or beside zt)"

let read f = In_channel.with_open_bin f In_channel.input_all

(* the songs' tones' library (Mml.read_library): beside the runtime's files *)
let () = Mml.library_file := (fun () -> Filename.concat (find_runtime ()) "tones.vt2")

(* the text of a machine: ;@if blocks of other machines and features left out *)
let select machine features text =
  let keep = ref [ true ] in
  let out = Buffer.create (String.length text) in
  List.iter (fun ln ->
      let s = String.trim ln in
      if String.length s > 5 && String.sub s 0 5 = ";@if " then begin
        let cond = List.hd (String.split_on_char ' ' (String.trim (String.sub s 5 (String.length s - 5)))) in
        let ok = cond = machine || List.mem cond features in
        keep := (List.hd !keep && ok) :: !keep
      end else if s = ";@else" then
        (match !keep with
         | k :: (outer :: _ as rest) -> keep := (outer && not k) :: rest
         | _ -> fail "runtime: ;@else without ;@if")
      else if s = ";@endif" then keep := List.tl !keep
      else if List.hd !keep then (Buffer.add_string out ln; Buffer.add_char out '\n'))
    (String.split_on_char '\n' text);
  Buffer.contents out

let scr_sites = ref 0

(* the songs' tones, echo and packing (music.asm's rt_mus_tones,
   rt_mus_echo, rt_music_play): with them, the player's (MUSX: its
   commands past 0x99) *)
let tone_flags (g : Check.game) =
  let t = List.mem_assoc "ZT_TONES" g.equates and e = List.mem_assoc "ZT_ECHO" g.equates in
  (if t then [ "TONES" ] else []) @ (if e then [ "ECHO" ] else []) @ (if t || e then [ "MUSX" ] else [])
  @ (if List.mem_assoc "ZT_SONGZ" g.equates then [ "SONGZ" ] else [])
  @ (if List.mem_assoc "ZT_MUSRES" g.equates then [ "RESUME" ] else [])

(* an isometric world's options (iso.asm, SPEC C14), on the MSX (the
   Spectrum's its own list): the pictures in a MegaROM's banks, figures in
   two parts, painted blocks, dark rooms (mynos-4zav.77.1) *)
let iso_flags (g : Check.game) =
  List.filter_map (fun (e, f) -> if List.mem_assoc e g.equates then Some f else None)
    [ "ZI_RBUF", "ZIRBUF"; "ZI_SH4", "ZISH4"; "ZI_BANKED", "ZIBANKS"; "ZI_COMP", "ZICOMP"; "ZI_FACE", "ZIFACE"; "ZI_DARK", "ZIDARK"; "ZI_BLKB", "ZIBLK" ]

(* an instruction's words: ";@scr K" after it, K a number *)
let rec scr_offset = function
  | ";@scr" :: k :: _ when k <> "" && String.for_all (fun c -> c >= '0' && c <= '9') k && k <> "" -> Some k
  | w :: rest when w <> "" && w.[0] <> ';' -> scr_offset rest
  | _ :: rest -> (match rest with [] -> None | _ -> scr_offset rest)
  | [] -> None

(* the marked instructions' bytes (;@scr) in the routines linked: their
   full names (the label before them in the routine's scope) *)
let scr_table routines =
  List.concat_map (fun r ->
      let scope = ref "" in
      List.filter_map (fun ln ->
          let t = String.trim ln in
          let n = String.length t in
          if n > 1 && t.[n - 1] = ':' && t.[0] <> '.' && t.[0] <> ';' then (scope := String.sub t 0 (n - 1); None)
          else if n > 4 && String.sub t 0 3 = ".zs" && t.[n - 1] = ':' then begin
            let name = String.sub t 0 (n - 1) in
            let k = List.nth (String.split_on_char '_' name) 1 in
            Some (Printf.sprintf "%s%s + %s" !scope name k)
          end else None) (String.split_on_char '\n' r.text)) routines

let library machine features =
  let dir = find_runtime () in
  (* the MSX: msxdsl's files and Zeta's; the Spectrum: the arithmetic,
     Zeta's, and its own (zx.asm), whose routines replace Zeta's; the 128K
     also the MSX's music and effects, on its AY *)
  let files = List.sort compare (List.filter (fun f -> Filename.check_suffix f ".asm") (Array.to_list (Sys.readdir dir))) in
  let ay = [ "music.asm"; "sfx.asm"; "ayfx.asm"; "pt3.asm" ] in
  let files = if zx () then List.filter (fun f -> List.mem f ([ "math.asm"; "zeta.asm"; "zx.asm"; "hscroll.asm"; "iso.asm" ] @ "zxbeam.asm" :: (if !target = "zx128" then "zxpix.asm" :: "zxfig.asm" :: ay else []))) files
    else List.filter (fun f -> not (List.mem f [ "zx.asm"; "zxfig.asm" ])) files in
  (* the AY's ports on the Spectrum: 16-bit, through zx.asm's zx_ay_* *)
  let ay_line ln =
    let code = match String.index_opt ln ';' with Some k -> String.sub ln 0 k | None -> ln in
    match String.trim code with
    | "out (PSG_ADDR),a" -> Some "    call zx_ay_sel"
    | "out (PSG_WR),a" -> Some "    call zx_ay_wr"
    | "in a,(PSG_RD)" -> Some "    call zx_ay_rd"
    | t when zx () && (let n = String.length t in
                       let rec has i = i + 4 <= n && (String.sub t i 4 = "PSG_" || has (i + 1)) in has 0) ->
      fail "runtime: %s: an AY access the Spectrum does not have" t
    | _ -> None in
  let lib = Hashtbl.create 256 in
  List.iter (fun f ->
      let src = select machine features (read (Filename.concat dir f)) in
      let chunks = String.split_on_char '\n' src in
      let cur = ref None in
      let flush () =
        match !cur with
        | Some (name, lines, deps, ram, prov) ->
          Hashtbl.replace lib name { rname = name; text = String.concat "\n" (List.rev lines) ^ "\n";
                                     deps = List.rev deps; ram = List.rev ram; provides = List.rev prov }
        | None -> () in
      List.iter (fun ln ->
          let words = List.filter (( <> ) "") (String.split_on_char ' ' (String.trim ln)) in
          match words, !cur with
          | ";@@" :: name :: _, _ -> flush (); cur := Some (name, [], [], [], [])
          | ";@deps" :: ds, Some (n, l, d, r, p) -> cur := Some (n, l, List.rev_append ds d, r, p)
          | ";@provides" :: ds, Some (n, l, d, r, p) -> cur := Some (n, l, d, r, List.rev_append ds p)
          | ";@ram" :: name :: sz :: rest, Some (n, l, d, r, p) ->
            let init = match rest with v :: _ -> Some (int_of_string v) | [] -> None in
            cur := Some (n, l, d, (name, int_of_string sz, init) :: r, p)
          | _, Some (n, l, d, r, p) when zx () && List.mem f ay ->
            (match ay_line ln with
             | Some x -> cur := Some (n, x :: l, (if List.mem "zx_ay" d then d else "zx_ay" :: d), r, p)
             | None -> cur := Some (n, ln :: l, d, r, p))
          | _, Some (n, l, d, r, p) when scr_offset words <> None ->
            (* an instruction with the screen's high byte (zx_flip): a
               label on it, .zsN_K, K its byte's offset *)
            let k = Option.get (scr_offset words) in
            incr scr_sites;
            cur := Some (n, ln :: Printf.sprintf ".zs%d_%s:" !scr_sites k :: l, d, r, p)
          | _, Some (n, l, d, r, p) -> cur := Some (n, ln :: l, d, r, p)
          | _, None -> ()) chunks;
      flush ()) files;
  lib

let resolve lib names =
  let seen = Hashtbl.create 64 in
  let rec go n =
    if not (Hashtbl.mem seen n) then begin
      let r = match Hashtbl.find_opt lib n with Some r -> r | None -> fail "the runtime has no routine %s" n in
      Hashtbl.add seen n r;
      List.iter go r.deps
    end in
  List.iter go names;
  let all = Hashtbl.fold (fun _ r acc -> r :: acc) seen [] in
  let provided = List.concat_map (fun r -> r.provides) all in
  List.sort (fun a b -> compare a.rname b.rname) (List.filter (fun r -> not (List.mem r.rname provided)) all)

(* ---------------------------------------------------------------- emitting *)

let buf = Buffer.create 65536
let emit fmt = Printf.ksprintf (fun s -> Buffer.add_string buf "    "; Buffer.add_string buf s; Buffer.add_char buf '\n') fmt
let label l = Buffer.add_string buf l; Buffer.add_string buf ":\n"
let counter = ref 0
let fresh () = incr counter; Printf.sprintf ".z%d" !counter

(* the jumps: written as jp, made jr where the target turns out near
   (relax in build); each one marked by a local label .zjN before it *)
let jumps : (int, string * string * bool ref * string) Hashtbl.t = Hashtbl.create 256
let jcount = ref 0
let cur_proc = ref ""
let jp_ cc target =
  incr jcount;
  Hashtbl.replace jumps !jcount (cc, target, ref false, !cur_proc);
  label (Printf.sprintf ".zj%d" !jcount);
  Buffer.add_string buf (Printf.sprintf "    @@J%d\n" !jcount)

let used : (string, unit) Hashtbl.t = Hashtbl.create 32
let use r = Hashtbl.replace used r ()

(* the actors' fields in columns (msxdsl's layout): element i of a column
   at address c is at c + i, c's low byte + i never carrying; a 16-bit
   field's high bytes 256 further, so that inc h reaches them *)
let columns : (string, int) Hashtbl.t = Hashtbl.create 32
let column s = Hashtbl.find_opt columns s.label

(* an actor method's slot kept in C for the whole method, when its code
   never writes C (tried, checked, tried again without: proc_text) *)
let self_in_c : string option ref = ref None   (* the self parameter's label *)

(* loop counters kept in a register for their loop: label -> register *)
let in_reg : (string * string) list ref = ref []

(* the register pairs a loop keeps across the calls in its body *)
let protect : string list ref = ref []

(* a method: its first parameter is self, passed in A *)
let is_method (p : proc) = match p.params with s :: _ -> s.sname = "self" | [] -> false

(* a value whose code uses only A, H and L: B, C, D and E survive it *)
let rec simple e =
  match e.k with
  | K _ | KStr _ | V _ | Ticks -> true
  | Ix (s, i) -> (match i.k with K _ -> true | _ -> column s <> None && not (wide i.t) && simple i)
  | Cast x -> simple x
  | _ -> false

(* a value whose code uses only A, H and L, constants' arithmetic too *)
let rec light e =
  simple e ||
  match e.k with
  | B (("+" | "-" | "&" | "|" | "^" | "<<" | ">>"), a, { k = K _; _ }) -> light a
  | B ("*", a, { k = K n; _ }) when n > 0 && n land (n - 1) = 0 -> light a
  | _ -> false

(* what the game has: sprites to load at screen, input to read at wait frame *)
let has_sprites = ref false
(* screen 5 in the program: the text commands through rt_t5_* *)
let s5 = ref false
(* game … cells, the MSX's screen 2 as the Spectrum's cells (msxcell.asm,
   mynos-4zav.77): text, number, cls, color and border drawn there *)
let cells = ref false
let t5r r = if !s5 then (match r with
    | "rt_txt_at" -> "rt_t5_at" | "rt_txt_puts" -> "rt_t5_puts" | "rt_txt_putc" -> "rt_t5_putc"
    | "rt_txt_clear" -> "rt_t5_clear" | r -> r) else if !cells then (match r with
    | "rt_txt_at" -> "zc_at" | "rt_txt_puts" -> "zc_puts" | "rt_txt_putc" -> "zc_putc"
    | "rt_txt_clear" -> "zc_clear" | "rt_txt_num" -> "zc_num" | "rt_txt_home" -> "zc_home"
    | "rt_txt_write" -> "zc_write" | r -> r) else r
let global_sprites = ref false
let has_input = ref false
let custom_input = ref false       (* a controls: block: zt_input_poll is the game's *)

(* in the interrupt's world no di/ei is put around the VRAM *)
let in_irq = ref false
(* a line interrupt (Scroller hardware's split): wait frame waits for the
   frame counter, not for any interrupt *)
let line_wait = ref false
(* a PixelScroll (zxpix.asm): flush sprites draws the view too *)
let pixel_scroll = ref false
(* sprites masked (zxbeam.asm): the flush by character rows, the beam's *)
let masked = ref false
(* bank 7 kept at 0xC000 with the songs in a bank (keep7): the audio's
   trampolines map from rv_7ffd, the interrupt leaves the banks alone *)
let keep7 = ref false
(* the audio bank (bank auto on the songs and effects): the players in
   page 1, called through za_ wrappers that map the bank around them *)
let audio_bank = ref 0
let audio_family r =
  List.exists (fun p -> String.starts_with ~prefix:p r) [ "rt_music"; "rt_mus_"; "rt_afx"; "rt_sfx"; "rt_snd"; "rt_pt3"; "rt_scc" ]
let audio_calls : (string, unit) Hashtbl.t = Hashtbl.create 8
let di () = if not !in_irq then emit "di"
let ei () = if not !in_irq then emit "ei"
(* the loop's wait for the frame interrupt: on the 48K with songs, the
   beeper's song played meanwhile (zx.asm's zbs_halt) *)
let halt () = if !Check.beeper_songs <> [] then (use "zbs_halt"; emit "call zbs_halt") else emit "halt"

(* the loops' labels: continue, break *)
let loops : (string * string) list ref = ref []

let rec has_call e =
  match e.k with
  | Callp _ -> true
  | K _ | KStr _ | V _ | Ticks -> false
  | Rand _ -> false                   (* a runtime routine: no procedure's frame *)
  | Rt (_, args) -> List.exists (fun (_, a) -> has_call a) args
  | Ix (_, i) -> has_call i
  | B (_, a, b) | Cmp (_, a, b) | Log (_, a, b) -> has_call a || has_call b
  | U (_, a) | Not a | Cast a -> has_call a
  | Ifx (c, a, b) -> has_call c || has_call a || has_call b

(* a value whose code may write memory: a procedure's call, a runtime
   routine's (rand only changes its seed) *)
let rec calls_out e =
  match e.k with
  | Callp _ | Rt _ -> true
  | K _ | KStr _ | V _ | Ticks | Rand None -> false
  | Rand (Some a) | Ix (_, a) | U (_, a) | Not a | Cast a -> calls_out a
  | B (_, a, b) | Cmp (_, a, b) | Log (_, a, b) -> calls_out a || calls_out b
  | Ifx (c, a, b) -> calls_out c || calls_out a || calls_out b

let is_pow2 n = n > 0 && n land (n - 1) = 0
let log2 n = let rec go k m = if m = 1 then k else go (k + 1) (m lsr 1) in go 0 n

(* the identities of the arithmetic and two constants' operation, done
   before the code is made (x + 0, x * 1, 2 * 3: what a table's index or a
   frame's number often is) *)
let rec simp (e : ex) : ex =
  match e.k with
  | B (op, a, b) when is_int e.t ->
    let a = simp a and b = simp b in
    let mask n = n land (if wide e.t then 0xFFFF else 0xFF) in
    (match op, a.k, b.k with
     | ("+" | "-" | "|" | "^" | "<<" | ">>"), _, K 0 when a.t = e.t -> a
     | ("+" | "|" | "^"), K 0, _ when b.t = e.t -> b
     | "*", _, K 1 when a.t = e.t -> a
     | "*", K 1, _ when b.t = e.t -> b
     | ("+" | "-" | "*" | "&" | "|" | "^"), K x, K y when not (signed e.t) ->
       let v = match op with
         | "+" -> x + y | "-" -> x - y | "*" -> x * y | "&" -> x land y | "|" -> x lor y | _ -> x lxor y in
       { e with k = K (mask v) }
     | _ -> { e with k = B (op, a, b) })
  | _ -> e

let rec gen e = if wide e.t then gen16 e else gen8 e

and gen8 e =
  let e = simp e in
  match e.k with
  | K n -> if n land 0xFF = 0 then emit "xor a" else emit "ld a,%d" (n land 0xFF)
  | V s when !self_in_c = Some s.label -> emit "ld a,c"
  | V s when List.mem_assoc s.label !in_reg -> emit "ld a,%s" (List.assoc s.label !in_reg)
  | V s -> emit "ld a,(%s)" s.label
  | Ix (s, { k = K i; _ }) when column s <> None -> emit "ld a,(0x%04X)" (Option.get (column s) + i)
  | Ix (s, { k = K i; _ }) -> emit "ld a,(%s+%d)" s.label (i * elem_size (elem s))
  | Ix (s, i) when column s <> None && not (wide i.t) -> col_addr s i; emit "ld a,(hl)"
  | Ix (s, i) -> addr_of s i; emit "ld a,(hl)"
  | Cast x -> cast e.t x
  | B (op, a, b) -> bin8 op e.t a b
  | U ("-", a) -> gen8 a; emit "neg"
  | U (_, a) -> gen8 a; emit "cpl"
  | Cmp _ | Log _ | Not _ ->
    let f = fresh () and d = fresh () in
    jf e f;
    emit "ld a,1"; jp_ "" d;
    label f; emit "xor a";
    label d
  | Callp (p, args) -> call p args
  | Rt (r, args) -> rt_call r args
  | Ifx (c, a, b) ->
    let f = fresh () and d = fresh () in
    jf c f; gen8 a; jp_ "" d; label f; gen8 b; label d
  | Rand None -> use "rt_rand"; emit "call rt_rand"
  | Rand (Some { k = K n; _ }) when n > 0 && n land (n - 1) = 0 && n <= 256 ->
    (* rand(2^k): the low k bits, as msxdsl's sys.rand (the same waits
       and places from the same seed) *)
    use "rt_rand"; emit "call rt_rand";
    if n < 256 then emit "and %d" (n - 1)
  | Rand (Some n) ->
    use "rt_rand"; use "rt_mul8";
    gen8 n; emit "ld e,a"; emit "call rt_rand"; emit "call rt_mul8"; emit "ld a,h"
  | KStr _ | Ticks -> fail "an 8-bit value expected"

and gen16 e =
  let e = simp e in
  match e.k with
  | K n -> emit "ld hl,%d" (n land 0xFFFF)
  | KStr l -> emit "ld hl,%s" l
  | V s -> emit "ld hl,(%s)" s.label
  | Ix (s, { k = K i; _ }) when column s <> None ->
    let c = Option.get (column s) + i in
    emit "ld a,(0x%04X)" (c + 256); emit "ld h,a"; emit "ld a,(0x%04X)" c; emit "ld l,a"
  | Ix (s, { k = K i; _ }) -> emit "ld hl,(%s+%d)" s.label (i * elem_size (elem s))
  | Ix (s, i) when column s <> None && not (wide i.t) ->
    col_addr s i; emit "ld a,(hl)"; emit "inc h"; emit "ld h,(hl)"; emit "ld l,a"
  | Ix (s, i) -> addr_of s i; emit "ld a,(hl)"; emit "inc hl"; emit "ld h,(hl)"; emit "ld l,a"
  | Ticks -> emit "ld hl,(sys_frame)"
  | Cast x -> cast e.t x
  | B (op, a, b) -> bin16 op e.t a b
  | U ("-", a) -> gen16 a; neg16 ()
  | U (_, a) -> gen16 a; emit "ld a,l"; emit "cpl"; emit "ld l,a"; emit "ld a,h"; emit "cpl"; emit "ld h,a"
  | Callp (p, args) -> call p args
  | Rt (r, args) -> rt_call r args
  | Ifx (c, a, b) ->
    let f = fresh () and d = fresh () in
    jf c f; gen16 a; jp_ "" d; label f; gen16 b; label d
  | Cmp _ | Log _ | Not _ | Rand _ -> fail "a 16-bit value expected"

(* a runtime routine, its arguments in registers: the hard ones on the
   stack first, then the constants and variables (they touch A, or HL) *)
and rt_call r args =
  (* NAME@N: the routine called with data bank N mapped (a trampoline) *)
  use (match String.index_opt r '@' with Some i -> String.sub r 0 i | None -> r);
  (* self kept in C (or loop counters in B, D, E): saved around the
     routine, so the method keeps its registers *)
  let keep = List.sort_uniq Stdlib.compare ((if !self_in_c <> None then [ "bc" ] else []) @ !protect) in
  List.iter (fun x -> emit "push %s" x) keep;
  (* a variable into DE or BC goes through HL: done first, with the hard ones *)
  let trivial (r, a) = match a.k with K _ -> true | V _ -> r <> "de" && r <> "bc" | _ -> false in
  let hard, easy = List.partition (fun x -> not (trivial x)) args in
  (* a 16-bit input in HL, DE or BC; the others 8-bit *)
  let wide r = r = "hl" || r = "de" || r = "bc" in
  let from_hl r = if r <> "hl" then (emit "ld %c,h" r.[0]; emit "ld %c,l" r.[1]) in
  let to_reg (reg, a) =
    if wide reg then (gen16 a; from_hl reg)
    else (gen8 a; if reg <> "a" then emit "ld %s,a" reg) in
  (match hard with
   | [ x ] -> to_reg x
   | _ ->
     (* "a" pushed first, popped last *)
     let hard = List.sort (fun (r1, _) (r2, _) -> Stdlib.compare (r1 <> "a") (r2 <> "a")) hard in
     List.iter (fun (reg, a) -> if wide reg then (gen16 a; emit "push hl") else (gen8 a; emit "push af")) hard;
     List.iter (fun (reg, _) ->
         if wide reg then emit "pop %s" reg else (emit "pop af"; if reg <> "a" then emit "ld %s,a" reg)) (List.rev hard));
  (* easy: DE's and BC's first (through HL), then the others, A's last;
     they must not clobber the hard ones *)
  let hard_a = List.mem_assoc "a" hard in
  let rank r = if r = "de" || r = "bc" then 0 else if r = "a" then 2 else 1 in
  let easy = List.sort (fun (r1, _) (r2, _) -> Stdlib.compare (rank r1) (rank r2)) easy in
  List.iter (fun (reg, a) ->
      match reg, a.k with
      | ("de" | "bc"), K n -> emit "ld %s,%d" reg (n land 0xFFFF)
      | ("de" | "bc"), _ -> gen16 a; from_hl reg
      | "hl", _ -> gen16 a
      | "a", _ -> gen8 a
      | _, K n -> emit "ld %s,%d" reg (n land 0xFF)
      | _ ->
        if hard_a then emit "push af";
        gen8 a; emit "ld %s,a" reg;
        if hard_a then emit "pop af") easy;
  let r = if !audio_bank > 0 && audio_family r then (Hashtbl.replace audio_calls r (); "za_" ^ r) else r in
  if keep = [] then emit "call %s" r
  else begin
    emit "call %s ;@safe" r;
    List.iter (fun x -> emit "pop %s ;@safe" x) (List.rev keep)
  end

and neg16 () = emit "xor a"; emit "sub l"; emit "ld l,a"; emit "sbc a,a"; emit "sub h"; emit "ld h,a"

and elem s = match s.sty with Arr (t, _) | Rom (t, _) -> t | t -> t

(* HL = a column's element: the index in A, then its page *)
and col_addr ?(hi = false) s i =
  (* hi: the high bytes' plane, a page further (ld h,P+1, not inc h) *)
  let c = Option.get (column s) + if hi then 256 else 0 in
  let i = simp i in
  (match i.k with
   | K n -> emit "ld hl,%d" (c + (n land 0xFF))
   | _ ->
  (match i.k with
   | V v when !self_in_c = Some v.label && c land 0xFF = 0 -> emit "ld l,c"
   | V v when List.mem_assoc v.label !in_reg && c land 0xFF = 0 -> emit "ld l,%s" (List.assoc v.label !in_reg)
   | _ ->
     gen8 i;
     if c land 0xFF <> 0 then emit "add a,%d" (c land 0xFF);
     emit "ld l,a");
  emit "ld h,%d" (c lsr 8))

(* A = a wide value's high byte (a fix's whole part), L = its low byte:
   a column's field read on one plane only *)
and hi8 e =
  match (simp e).k with
  | Ix (s, { k = K i; _ }) when column s <> None -> emit "ld a,(0x%04X)" (Option.get (column s) + i + 256)
  | Ix (s, i) when column s <> None && not (wide i.t) && simple i -> col_addr ~hi:true s i; emit "ld a,(hl)"
  | _ -> gen16 e; emit "ld a,h"

and lo8 e =
  match (simp e).k with
  | Ix (s, { k = K i; _ }) when column s <> None -> emit "ld a,(0x%04X)" (Option.get (column s) + i)
  | Ix (s, i) when column s <> None && not (wide i.t) && simple i -> col_addr s i; emit "ld a,(hl)"
  | _ -> gen16 e; emit "ld a,l"

(* DE = a wide value (HL lost): a column's field read into it, a
   constant loaded, else through HL *)
and de16 e =
  match (simp e).k with
  | K n -> emit "ld de,%d" (n land 0xFFFF)
  | Ix (s, i) when column s <> None && not (wide i.t) && simple i && (match i.k with K _ -> false | _ -> true) ->
    col_addr s i; emit "ld e,(hl)"; emit "inc h"; emit "ld d,(hl)"
  | _ -> gen16 e; emit "ex de,hl"

(* HL = the element's address *)
and addr_of s i =
  match i.k with
  | K k -> emit "ld hl,%s+%d" s.label (k * elem_size (elem s))
  | _ ->
  if wide i.t then (gen16 i; emit "ex de,hl") else (gen8 i; emit "ld e,a"; emit "ld d,0");
  if elem_size (elem s) = 2 then (emit "sla e"; emit "rl d");
  emit "ld hl,%s" s.label;
  emit "add hl,de"

and cast t x =
  let from = x.t in
  match size from, size t with
  | 1, 1 -> gen8 x
  | 2, 2 ->
    gen16 x;
    if is_fix t && not (is_fix from) then (emit "ld h,l"; emit "ld l,0")
    else if is_fix from && not (is_fix t) then begin
      (* a fix's whole part, rounded down: its high byte, widened *)
      emit "ld l,h";
      if signed from then (emit "ld a,h"; emit "rla"; emit "sbc a,a"; emit "ld h,a")
      else emit "ld h,0"
    end
  | 1, 2 ->
    gen8 x;
    if is_fix t then (emit "ld h,a"; emit "ld l,0")
    else if signed from then (emit "ld l,a"; emit "rla"; emit "sbc a,a"; emit "ld h,a")
    else (emit "ld l,a"; emit "ld h,0")
  | 2, 1 ->
    (match x.k with
     (* one plane of a column: the high bytes (a fix's whole part) or the low *)
     | _ -> if is_fix from then hi8 x else lo8 x)
  | _ -> fail "cannot convert a %s to a %s" (show_ty from) (show_ty t)

(* A = a OP b; [b] put in B (or used at once when it is a constant) *)
and bin8 op t a b =
  (* u8(x >> n) & m with m below 2^(8 - n): the bits wanted are x's low
     byte's (an animation's u8(ticks >> 3) & 1): an 8-bit shift of it *)
  let a = match op, a.k, b.k with
    | "&", Cast ({ k = B (">>", x, { k = K n; _ }); t = st }), K m
      when wide st && not (is_fix st) && n >= 1 && n <= 7 && m >= 0 && m < 1 lsl (8 - n) ->
      { k = B (">>", { k = Cast x; t = U8 }, { k = K n; t = U8 }); t = U8 }
    | _ -> a in
  (* a in A, b in E (rt_mul8's, rt_div8's): b a constant straight into E,
     a light a (A, H and L alone) after b, else through the stack
     (mynos-luds) *)
  let a_e a b =
    match b.k with
    | K n -> gen8 a; emit "ld e,%d" (n land 0xFF)
    | _ when light a -> gen8 b; emit "ld e,a"; gen8 a
    | _ -> gen8 a; emit "push af"; gen8 b; emit "ld e,a"; emit "pop af" in
  let both () =
    if simple a then (gen8 b; emit "ld b,a"; gen8 a)
    else if simple b then (gen8 a; emit "ld d,a"; gen8 b; emit "ld b,a"; emit "ld a,d")
    else (gen8 a; emit "push af"; gen8 b; emit "ld b,a"; emit "pop af") in
  let alu name =
    match b.k with
    | K n -> gen8 a; emit "%s %d" name (n land 0xFF)
    | V s when List.mem_assoc s.label !in_reg -> gen8 a; emit "%s %s" name (List.assoc s.label !in_reg)
    | V s when !self_in_c = Some s.label -> gen8 a; emit "%s c" name   (* the self parameter kept in C *)
    | V s -> gen8 a; emit "ld hl,%s" s.label; emit "%s (hl)" name
    | _ -> both (); emit "%s b" name in
  match op with
  | "+" -> (match b.k with K 1 -> gen8 a; emit "inc a" | _ -> alu "add a,")
  | "-" -> (match b.k with K 1 -> gen8 a; emit "dec a" | _ -> alu "sub")
  | "&" -> alu "and" | "|" -> alu "or" | "^" -> alu "xor"
  | "*" ->
    (match b.k with
     | K n when is_pow2 n -> gen8 a; for _ = 1 to log2 n do emit "add a,a" done
     | K 0 -> emit "xor a"
     | _ -> use "rt_mul8"; a_e a b; emit "call rt_mul8"; emit "ld a,l")
  | "//" | "%" ->
    (match b.k with
     | K n when is_pow2 n && not (signed t) ->
       gen8 a;
       if op = "//" then for _ = 1 to log2 n do emit "srl a" done else emit "and %d" (n - 1)
     | _ ->
       let r = if signed t then "zt_fdiv8" else "rt_div8" in
       use r;
       a_e a b; emit "call %s" r;
       if op = "%" then emit "ld a,h")
  | "<<" | ">>" ->
    let step () = if op = "<<" then emit "add a,a" else if signed t then emit "sra a" else emit "srl a" in
    (match b.k with
     | K n when n >= 8 -> if op = ">>" && signed t then (gen8 a; emit "rla"; emit "sbc a,a") else emit "xor a"
     | K n -> gen8 a; for _ = 1 to n do step () done
     | _ ->
       let l = fresh () and s = fresh () in
       both (); emit "inc b"; emit "jr %s" s; label l; step (); label s; emit "djnz %s" l)
  | o -> fail "%s on 8 bits" o

and bin16 op t a b =
  (* HL = a, DE = b *)
  let both () =
    match b.k with
    | V s -> gen16 a; emit "ld de,(%s)" s.label
    | _ when simple a -> de16 b; gen16 a
    | _ when simple b -> gen16 a; emit "ex de,hl"; gen16 b; emit "ex de,hl"
    | _ -> gen16 a; emit "push hl"; de16 b; emit "pop hl" in
  let bytes name =
    (match b.k with K n -> gen16 a; emit "ld de,%d" (n land 0xFFFF) | _ -> both ());
    emit "ld a,l"; emit "%s e" name; emit "ld l,a"; emit "ld a,h"; emit "%s d" name; emit "ld h,a" in
  match op with
  | "+" ->
    (match b.k with
     | K n when n land 0xFFFF <= 3 -> gen16 a; for _ = 1 to n land 0xFFFF do emit "inc hl" done
     | K n -> gen16 a; emit "ld de,%d" (n land 0xFFFF); emit "add hl,de"
     | _ -> both (); emit "add hl,de")
  | "-" ->
    (match b.k with
     | K n when n land 0xFFFF <= 3 -> gen16 a; for _ = 1 to n land 0xFFFF do emit "dec hl" done
     | K n -> gen16 a; emit "ld de,%d" ((- n) land 0xFFFF); emit "add hl,de"
     | _ -> both (); emit "or a"; emit "sbc hl,de")
  | "&" -> bytes "and" | "|" -> bytes "or" | "^" -> bytes "xor"
  | "*" ->
    (match b.k with
     | K n when is_pow2 n && not (is_fix b.t) && not (t = Fix && b.t = Fix) ->
       gen16 a; for _ = 1 to log2 n do emit "add hl,hl" done
     (* a fix times a power of 2 not below 1.0 (raw 256 << k): k shifts,
        the product's middle 16 bits as the multiply's *)
     | K n when is_fix b.t && (t = Fix || t = UFix) && is_pow2 n && n >= 256 ->
       gen16 a; for _ = 1 to log2 n - 8 do emit "add hl,hl" done
     (* an integer times a constant of two bits (6, 10, 12, 24, …): the
        shifts and an add *)
     | K n when not (is_fix b.t) && not (is_fix t) && n land 0xFFFF = n && n > 0
                && is_pow2 (n land (n - 1)) && n land (n - 1) <> n ->
       let hi = n land (n - 1) in
       let lo = n - hi in
       gen16 a;
       for _ = 1 to log2 lo do emit "add hl,hl" done;
       emit "ld d,h"; emit "ld e,l";
       for _ = 1 to log2 hi - log2 lo do emit "add hl,hl" done;
       emit "add hl,de"
     | _ ->
       let r = if t = Fix && b.t = Fix then "rt_mulfix" else if t = UFix && is_fix b.t then "rt_mulufix" else "rt_mul16" in
       use r;
       (match b.k with K n -> gen16 a; emit "ld de,%d" (n land 0xFFFF) | _ -> both ());
       emit "call %s" r)
  | "//" | "%" ->
    let r = if signed t || signed b.t then "zt_fdiv16" else "rt_div16" in
    (match b.k with
     | K n when is_pow2 n && r = "rt_div16" ->
       gen16 a;
       if op = "//" then for _ = 1 to log2 n do emit "srl h"; emit "rr l" done
       else (emit "ld de,%d" (n - 1); emit "ld a,l"; emit "and e"; emit "ld l,a"; emit "ld a,h"; emit "and d"; emit "ld h,a")
     | _ ->
       use r;
       (match b.k with K n -> gen16 a; emit "ld de,%d" (n land 0xFFFF) | _ -> both ());
       emit "call %s" r;
       if op = "%" then emit "ex de,hl")
  | "<<" | ">>" ->
    let step () =
      if op = "<<" then emit "add hl,hl"
      else if signed t then (emit "sra h"; emit "rr l")
      else (emit "srl h"; emit "rr l") in
    (match b.k with
     | K n when n >= 16 ->
       (* a signed value shifted right by 16 or more: its sign (-1 or 0) *)
       if op = ">>" && signed t then (gen16 a; emit "ld a,h"; emit "rla"; emit "sbc a,a"; emit "ld h,a"; emit "ld l,a")
       else emit "ld hl,0"
     | K n -> gen16 a; for _ = 1 to n do step () done
     | _ ->
       let l = fresh () and s = fresh () in
       gen16 a; emit "push hl"; gen8 b; emit "ld b,a"; emit "pop hl";
       emit "inc b"; emit "jr %s" s; label l; step (); label s; emit "djnz %s" l)
  | o -> fail "%s on 16 bits" o

(* the flags of a - b: Z equal, C below (signed values compared with
   their sign bits flipped) *)
and compare a b =
  let t = a.t in
  if not (wide t) then begin
    let flip = signed t in
    (match b.k with
     | K n -> gen8 a; if flip then emit "xor 0x80"; emit "cp %d" ((if flip then n lxor 0x80 else n) land 0xFF)
     | V s when not flip && List.mem_assoc s.label !in_reg -> gen8 a; emit "cp %s" (List.assoc s.label !in_reg)
     | V s when not flip -> gen8 a; emit "ld hl,%s" s.label; emit "cp (hl)"
     | _ when simple a ->
       gen8 b; if flip then emit "xor 0x80"; emit "ld b,a"; gen8 a; if flip then emit "xor 0x80"; emit "cp b"
     | _ when simple b ->
       gen8 a; if flip then emit "xor 0x80"; emit "ld d,a"; gen8 b; if flip then emit "xor 0x80";
       emit "ld b,a"; emit "ld a,d"; emit "cp b"
     | _ ->
       gen8 a; if flip then emit "xor 0x80"; emit "push af"; gen8 b; if flip then emit "xor 0x80";
       emit "ld b,a"; emit "pop af"; emit "cp b")
  end else begin
    (match b.k with
     | K n -> gen16 a; emit "ld de,%d" (n land 0xFFFF)
     | V s -> gen16 a; emit "ld de,(%s)" s.label
     | _ when simple a -> de16 b; gen16 a
     | _ when simple b -> gen16 a; emit "ex de,hl"; gen16 b; emit "ex de,hl"
     | _ -> gen16 a; emit "push hl"; de16 b; emit "pop hl");
    if signed t then (emit "ld a,h"; emit "xor 0x80"; emit "ld h,a"; emit "ld a,d"; emit "xor 0x80"; emit "ld d,a");
    emit "or a"; emit "sbc hl,de"
  end

and zero_ok op a =
  let s = signed a.t in
  (is_int a.t || a.t = Fix || a.t = UFix) &&
  (match op with
   | "==" | "!=" -> true
   | ">" | "<=" -> not s
   | "<" | ">=" -> s
   | _ -> false)

(* a comparison with 0: the flags of a's sign and zero, no subtraction
   (16 bits: ld a,h / or l; the sign: bit 7). Some (what to jump on for
   true, for false) as lists of conditions, or None for the general way *)
and zero_cmp op a =
  let s = signed a.t in
  let test_z () =
    if wide a.t then
      (match (simp a).k with
       | Ix (s, i) when column s <> None && not (wide i.t) && simple i && (match i.k with K _ -> false | _ -> true) ->
         (* a column's field: its two planes or'ed *)
         col_addr s i; emit "ld a,(hl)"; emit "inc h"; emit "or (hl)"
       | _ -> gen16 a; emit "ld a,h"; emit "or l")
    else (gen8 a; emit "or a") in
  let test_s () = if wide a.t then (hi8 a; emit "bit 7,a") else (gen8 a; emit "or a") in
  let neg = if wide a.t then "nz" else "m" and pos = if wide a.t then "z" else "p" in
  match op with
  | "==" -> test_z (); Some (`Any [ "z" ], `Any [ "nz" ])
  | "!=" -> test_z (); Some (`Any [ "nz" ], `Any [ "z" ])
  | ">" when not s -> test_z (); Some (`Any [ "nz" ], `Any [ "z" ])
  | "<=" when not s -> test_z (); Some (`Any [ "z" ], `Any [ "nz" ])
  | "<" when s -> test_s (); Some (`Any [ neg ], `Any [ pos ])
  | ">=" when s -> test_s (); Some (`Any [ pos ], `Any [ neg ])
  | _ -> None

(* jump to [f] when [e] is false *)
(* a comparison with a constant made cheaper: a > K as a >= K + 1, a <= K
   as a < K + 1 (one jump, not two; K = 0 keeps the zero test) *)
and norm_cmp e =
  match e.k with
  | Cmp ((">" | "<=") as op, a, ({ k = K n; _ } as b)) when n <> 0 && (is_int a.t || is_fix a.t) && a.t <> Bool
                                                          && n + 1 <= snd (range a.t) ->
    { e with k = Cmp ((if op = ">" then ">=" else "<"), a, { b with k = K (n + 1) }) }
  | _ -> e

(* a wide a < K or a >= K, K's low byte 0: the high bytes only (the carry
   of H - hi(K), both flipped when signed) *)
and hi_cmp op a b =
  match op, b.k with
  | ("<" | ">="), K n when wide a.t && n land 0xFF = 0 ->
    let flip = signed a.t in
    hi8 a;
    if flip then emit "xor 0x80";
    emit "cp %d" ((((n lsr 8) land 0xFF) lxor (if flip then 0x80 else 0)) land 0xFF);
    true
  | _ -> false

and jf e f =
  let e = norm_cmp e in
  match e.k with
  | K n -> if n = 0 then jp_ "" f
  | Not x -> jt x f
  | Log ("and", a, b) -> jf a f; jf b f
  | Log (_, a, b) -> let ok = fresh () in jt a ok; jf b f; label ok
  | Cmp (op, a, { k = K 0; _ }) when zero_ok op a ->
    (match zero_cmp op a with
     | Some (_, `Any fs) -> List.iter (fun c -> jp_ c f) fs
     | None -> ())
  | Cmp (op, a, b) ->
    if not (hi_cmp op a b) then compare a b;
    (match op with
     | "==" -> jp_ "nz" f
     | "!=" -> jp_ "z" f
     | "<" -> jp_ "nc" f
     | ">=" -> jp_ "c" f
     | ">" -> jp_ "c" f; jp_ "z" f
     | "<=" -> let t = fresh () in jp_ "z" t; jp_ "nc" f; label t
     | o -> fail "%s" o)
  | _ -> gen8 e; emit "or a"; jp_ "z" f

(* jump to [l] when [e] is true *)
and jt e l =
  let e = norm_cmp e in
  match e.k with
  | K n -> if n <> 0 then jp_ "" l
  | Not x -> jf x l
  | Log ("or", a, b) -> jt a l; jt b l
  | Log (_, a, b) -> let no = fresh () in jf a no; jt b l; label no
  | Cmp (op, a, { k = K 0; _ }) when zero_ok op a ->
    (match zero_cmp op a with
     | Some (`Any ts, _) -> List.iter (fun c -> jp_ c l) ts
     | None -> ())
  | Cmp (op, a, b) ->
    if not (hi_cmp op a b) then compare a b;
    (match op with
     | "==" -> jp_ "z" l
     | "!=" -> jp_ "nz" l
     | "<" -> jp_ "c" l
     | ">=" -> jp_ "nc" l
     | ">" -> let no = fresh () in jp_ "z" no; jp_ "nc" l; label no
     | "<=" -> jp_ "c" l; jp_ "z" l
     | o -> fail "%s" o)
  | _ -> gen8 e; emit "or a"; jp_ "nz" l

and store s =
  match List.assoc_opt s.label !in_reg with
  | Some r -> emit "ld %s,a" r
  | None -> if wide s.sty then emit "ld (%s),hl" s.label else emit "ld (%s),a" s.label

and call p args =
  (* a method's self goes in A, after the other arguments are stored *)
  let params, args, self = match is_method p, args with
    | true, s :: rest -> List.tl p.params, rest, Some s
    | _ -> p.params, args, None in
  let wrap = !protect <> [] && List.for_all simple args && (match self with Some s -> simple s | None -> true) in
  if wrap then List.iter (fun r -> emit "push %s" r) !protect;
  if List.exists has_call args then begin
    List.iter (fun a -> gen a; emit (if wide a.t then "push hl" else "push af")) args;
    List.iter2 (fun s a -> emit (if wide a.t then "pop hl" else "pop af"); store s) (List.rev params) (List.rev args)
  end else
    List.iter2 (fun s a -> gen a; store s) params args;
  (match self with Some s -> gen8 s | None -> ());
  if wrap then begin
    emit "call %s ;@safe" p.plabel;
    List.iter (fun r -> emit "pop %s ;@safe" r) (List.rev !protect)
  end else if !self_in_c <> None then begin
    (* a method's self kept in C: saved around the call (21 T; a field's
       address from C saves ~9 T an access) *)
    emit "push bc ;@selfc"; emit "call %s ;@safe" p.plabel; emit "pop bc ;@safe"
  end else emit "call %s" p.plabel

(* ---------------------------------------------------------------- statements *)

let asm_blocks = ref 0

(* {name} and the block's .labels in an asm text *)
(* the MSX (its code in ROM): an assembly block's data written as it runs
   (".x: db 0" and "ld (.x),a", Knossos's scratch in its banks full) in
   RAM, its first values copied there at the boot: label, bytes *)
let asm_ram : (string * int list) list ref = ref []

(* a block's lines (labels suffixed): an instruction whose operand the
   code writes (".x: sub 99" and "ld (.x+1),a", Knossos's light and
   labyrinth) reading it from RAM instead (asm_ram), its registers and
   flags as they were: ld r,n through A (saved), an operation on A with n
   through (hl) (HL saved) *)
let asm_smc_to_ram suffix lines =
  let tr = String.trim in
  let code ln = tr (match String.index_opt ln ';' with Some i -> String.sub ln 0 i | None -> ln) in
  let nospace t = String.concat "" (String.split_on_char ' ' t) in
  let lines = Array.of_list lines in
  let n = Array.length lines in
  (* the labels written at +1 *)
  let labs = ref [] in
  Array.iter (fun ln ->
      let c = nospace (code ln) in
      if String.starts_with ~prefix:"ld(." c && String.ends_with ~suffix:"+1),a" c then begin
        let lab = String.sub c 3 (String.length c - 3 - 5) in
        if not (List.mem lab !labs) then labs := lab :: !labs
      end) lines;
  if !labs = [] then Array.to_list lines
  else begin
    let out = ref [] in
    let rewrite = Hashtbl.create 4 in        (* the instruction's line: its new lines *)
    List.iter (fun lab ->
        let var = Printf.sprintf "za%s_%s_n" suffix (String.sub lab 1 (String.length lab - 1)) in
        (* its line, then the next instruction *)
        let li = ref (-1) in
        Array.iteri (fun k ln -> if code ln = lab ^ ":" then li := k) lines;
        if !li < 0 then fail "asm: %s written at +1, no such label alone on its line" lab;
        let k = ref (!li + 1) in
        while !k < n && code lines.(!k) = "" do incr k done;
        if !k >= n then fail "asm: %s: no instruction after it" lab;
        let ins = code lines.(!k) in
        let mn, ops = match String.index_opt ins ' ' with
          | Some i -> String.sub ins 0 i, tr (String.sub ins i (String.length ins - i))
          | None -> ins, "" in
        let imm v = match int_of_string_opt (tr v) with Some x -> x land 0xFF | None -> fail "asm: %s: its operand %s is not a number" lab v in
        let new_lines, init =
          match mn, List.map tr (String.split_on_char ',' ops) with
          | "ld", [ "a"; v ] -> [ Printf.sprintf "ld a,(%s)" var ], imm v
          | "ld", [ r; v ] when List.mem r [ "b"; "c"; "d"; "e"; "h"; "l" ] ->
            [ "push af"; Printf.sprintf "ld a,(%s)" var; "ld " ^ r ^ ",a"; "pop af" ], imm v
          | ("and" | "or" | "xor" | "cp" | "sub"), [ v ] ->
            [ "push hl"; Printf.sprintf "ld hl,%s" var; mn ^ " (hl)"; "pop hl" ], imm v
          | ("add" | "adc" | "sbc"), [ "a"; v ] ->
            [ "push hl"; Printf.sprintf "ld hl,%s" var; mn ^ " a,(hl)"; "pop hl" ], imm v
          | _ -> fail "asm: %s written at +1: %s not rewritten for the ROM (ld r,n or an operation on A with n)" lab ins in
        asm_ram := (var, [ init ]) :: !asm_ram;
        Hashtbl.replace rewrite !k new_lines;
        out := (lab, var) :: !out) !labs;
    Array.to_list (Array.mapi (fun k ln ->
        match Hashtbl.find_opt rewrite k with
        | Some ls -> String.concat "\n" ls
        | None ->
          let c = nospace (code ln) in
          match List.find_opt (fun (lab, _) -> c = "ld(" ^ lab ^ "+1),a") !out with
          | Some (_, var) -> Printf.sprintf "ld (%s),a" var
          | None -> ln) lines)
    |> List.concat_map (String.split_on_char '\n')
  end

(* a block's lines (labels suffixed): its data labels the code writes,
   moved to RAM (asm_ram) and named there; the others as they were *)
let asm_data_to_ram suffix lines =
  let tr = String.trim in
  let code ln = tr (match String.index_opt ln ';' with Some i -> String.sub ln 0 i | None -> ln) in
  let lines = Array.of_list lines in
  let n = Array.length lines in
  (* the runs: a local label alone on its line, then db / dw / ds of numbers *)
  let num w = int_of_string_opt (tr w) in
  (* (a line's items: commas outside quotes; a string its characters) *)
  let items t =
    let out = ref [] and cur = Buffer.create 16 and q = ref false in
    String.iter (fun ch ->
        if ch = '"' then (q := not !q; Buffer.add_char cur ch)
        else if ch = ',' && not !q then (out := tr (Buffer.contents cur) :: !out; Buffer.clear cur)
        else Buffer.add_char cur ch) t;
    List.rev (tr (Buffer.contents cur) :: !out) in
  let data_bytes ln =
    let c = (* a string's semicolon is not a comment *)
      let t = tr ln in
      let q = ref false and k = ref (-1) in
      String.iteri (fun i ch -> if !k < 0 then (if ch = '"' then q := not !q else if ch = ';' && not !q then k := i)) t;
      tr (if !k >= 0 then String.sub t 0 !k else t) in
    let words k = List.map tr (String.split_on_char ',' (String.sub c k (String.length c - k))) in
    if String.starts_with ~prefix:"db " c then
      let ws = items (String.sub c 3 (String.length c - 3)) in
      let one w =
        let n = String.length w in
        if n >= 2 && w.[0] = '"' && w.[n - 1] = '"' then Some (List.init (n - 2) (fun i -> Char.code w.[i + 1]))
        else Option.map (fun v -> [ v land 0xFF ]) (num w) in
      let bs = List.map one ws in
      if List.for_all Option.is_some bs then Some (List.concat_map Option.get bs) else None
    else if String.starts_with ~prefix:"dw " c then
      let ws = words 3 in
      if List.for_all (fun w -> num w <> None) ws then
        Some (List.concat_map (fun w -> let v = Option.get (num w) in [ v land 0xFF; (v lsr 8) land 0xFF ]) ws) else None
    else if String.starts_with ~prefix:"ds " c then
      (match words 3 with
       | [ a ] -> Option.map (fun k -> List.init k (fun _ -> 0)) (num a)
       | [ a; v ] -> (match num a, num v with Some k, Some v -> Some (List.init k (fun _ -> v land 0xFF)) | _ -> None)
       | _ -> None)
    else None in
  let runs = ref [] in
  let i = ref 0 in
  while !i < n do
    let c = code lines.(!i) in
    let l = String.length c in
    let is_lab_start ch = ch = '.' || ch = '_' || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') in
    if l > 2 && is_lab_start c.[0] && c.[l - 1] = ':' && not (String.contains c ' ') then begin
      let lab = String.sub c 0 (l - 1) in
      let j = ref (!i + 1) and bytes = ref [] and ok = ref true in
      while !ok && !j < n && (match data_bytes lines.(!j) with Some b -> bytes := !bytes @ b; true | None -> false) do incr j done;
      if !j > !i + 1 then runs := (lab, !i, !j, !bytes) :: !runs;
      i := max (!i + 1) !j
    end else incr i
  done;
  let all = String.concat "\n" (Array.to_list lines) in
  let has sub = let ls = String.length sub and la = String.length all in
    let rec go k = k + ls <= la && (String.sub all k ls = sub || go (k + 1)) in go 0 in
  let ptr_writes = List.exists has [ "ld (hl),"; "ld (de),"; "ld (bc),"; "ld (ix"; "ld (iy"; "inc (hl)"; "dec (hl)"; "ldir"; "lddr"; "ldi"; "ldd"; "rld"; "rrd"; "set "; "res " ] in
  (* (a global label: written only by a store to it, the RAM short) *)
  let written lab =
    has ("ld (" ^ lab ^ ")") || has ("ld (" ^ lab ^ "+") || has ("ld (" ^ lab ^ " +")
    || (lab.[0] = '.' && ptr_writes && List.exists (fun r -> has (Printf.sprintf "ld %s,%s" r lab)) [ "hl"; "de"; "bc"; "ix"; "iy" ]) in
  (* (a label marked ";@rom" on its line: read only, kept in the ROM, its
     neighbours as if it were not there) *)
  let rom_marked i = let ln = lines.(i) in
    let n = String.length ln in
    let rec has k = k + 4 <= n && (String.sub ln k 4 = "@rom" || has (k + 1)) in has 0 in
  (* (runs one after another, nothing between: moved together, in their
     order, if one of them is written: a text read on from its first) *)
  let runs = List.filter (fun (_, a, _, _) -> not (rom_marked a)) (List.rev !runs) in
  let groups = List.fold_left (fun acc ((_, a, _, _) as r) ->
      match acc with
      | ((_, _, b, _) :: _ as g) :: rest when b = a -> (r :: g) :: rest
      | _ -> [ r ] :: acc) [] runs |> List.rev_map List.rev in
  let moved = List.concat (List.filter (List.exists (fun (lab, _, _, _) -> written lab)) groups) in
  if moved = [] then Array.to_list lines
  else begin
    (* (a block's own global label keeps its name, in RAM) *)
    let rename = List.map (fun (lab, _, _, bytes) ->
        let g = if lab.[0] = '.' then Printf.sprintf "za%s_%s" suffix (String.sub lab 1 (String.length lab - 1)) else lab in
        asm_ram := (g, bytes) :: !asm_ram; lab, g) moved in
    let drop k = List.exists (fun (_, a, b, _) -> k >= a && k < b) moved in
    let is_id c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' in
    let subst ln =
      List.fold_left (fun ln (lab, g) ->
          let b = Buffer.create (String.length ln) and m = String.length ln and ll = String.length lab in
          let k = ref 0 in
          while !k < m do
            if !k + ll <= m && String.sub ln !k ll = lab && (!k + ll = m || not (is_id ln.[!k + ll])) && (!k = 0 || not (is_id ln.[!k - 1]))
            then (Buffer.add_string b g; k := !k + ll)
            else (Buffer.add_char b ln.[!k]; incr k)
          done;
          Buffer.contents b) ln rename in
    List.filteri (fun k _ -> not (drop k)) (Array.to_list lines) |> List.map subst
  end

let asm_text (p : proc) text =
  incr asm_blocks;
  let suffix = Printf.sprintf "_a%d" !asm_blocks in
  let syms = p.params @ p.locals in
  let resolve w =
    let w = String.trim w in
    let addr, w = if w <> "" && w.[0] = '&' then true, String.sub w 1 (String.length w - 1) else false, w in
    let base, part = match String.index_opt w '.' with
      | Some i -> String.sub w 0 i, Some (String.sub w (i + 1) (String.length w - i - 1))
      | None -> w, None in
    let sym = match List.find_opt (fun s -> s.sname = base) syms with
      | Some s -> Some s
      | None -> (match Hashtbl.find_opt Check.globals base with
          | Some ((Check.GVar s | Check.GRom s), _) -> Some s | _ -> None) in
    match sym, part with
    | Some s, Some "lo" -> Printf.sprintf "(%s)" s.label
    | Some s, Some "hi" -> Printf.sprintf "(%s+1)" s.label
    | Some s, None ->
      (match s.sty with
       | Arr _ | Rom _ -> s.label
       | _ -> if addr then s.label else Printf.sprintf "(%s)" s.label)
    | _ ->
      match Hashtbl.find_opt Check.globals base with
      | Some (Check.GProc q, _) -> q.plabel
      | _ ->
        (match Check.eval [] { Syntax.e = Syntax.Name w; at = p.pline } with
         | Check.VInt n -> string_of_int n
         | v -> fail "asm {%s}: %s is not a number" w (Check.show_value v)
         | exception Syntax.Error _ ->
           let toks = Syntax.tokenize p.pline w in
           let st = { Syntax.toks; no = p.pline } in
           let e = Syntax.expr st in
           (match Check.eval [] e with Check.VInt n -> string_of_int n | _ -> fail "asm {%s}: not a number" w)) in
  let b = Buffer.create (String.length text) in
  let n = String.length text in
  let is_id c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' in
  let i = ref 0 in
  while !i < n do
    let c = text.[!i] in
    if c = '{' then begin
      let j = try String.index_from text !i '}' with Not_found -> fail "asm: { without }" in
      Buffer.add_string b (resolve (String.sub text (!i + 1) (j - !i - 1)));
      i := j + 1
    end else if c = ';' then begin
      let j = try String.index_from text !i '\n' with Not_found -> n in
      Buffer.add_string b (String.sub text !i (j - !i)); i := j
    end else if c = '.' && !i + 1 < n && is_id text.[!i + 1] && (!i = 0 || not (is_id text.[!i - 1])) then begin
      let j = ref (!i + 1) in
      while !j < n && is_id text.[!j] do incr j done;
      Buffer.add_string b (String.sub text !i (!j - !i) ^ suffix); i := !j
    end else (Buffer.add_char b c; incr i)
  done;
  (* a line whose first word ends with ':' is a label (column 0); the
     others are instructions (indented) *)
  String.split_on_char '\n' (Buffer.contents b)
  |> (fun ls -> if zx () then ls else asm_data_to_ram suffix (asm_smc_to_ram suffix ls))
  |> List.map (fun ln ->
      let t = String.trim ln in
      let first = match String.index_opt t ' ' with Some i -> String.sub t 0 i | None -> t in
      let first = match String.index_opt first ';' with Some i -> String.sub first 0 i | None -> first in
      if t = "" || t.[0] = ';' then t
      else if String.length first > 1 && first.[String.length first - 1] = ':' then t
      (* (NAME equ X: a definition, at column 0 as a label) *)
      else if (match List.filter (( <> ) "") (String.split_on_char ' ' t) with _ :: "equ" :: _ -> true | _ -> false) then t
      else "    " ^ t)
  |> String.concat "\n"

(* game … cells (msxcell.asm): a game's assembly calling the text's
   routines (rt_txt_at, rt_txt_putc, …: Knossos's) calls the cells' *)
let cells_names text =
  if not !cells then text
  else begin
    let b = Buffer.create (String.length text) and n = String.length text in
    let is_id c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' in
    let i = ref 0 in
    while !i < n do
      if is_id text.[!i] && (!i = 0 || not (is_id text.[!i - 1])) then begin
        let j = ref !i in
        while !j < n && is_id text.[!j] do incr j done;
        let w = String.sub text !i (!j - !i) in
        let w' = if String.starts_with ~prefix:"rt_txt_" w then t5r w else w in
        if w' <> w then use w';
        (* (msxcell.asm's routines a game's assembly calls: linked) *)
        if (String.starts_with ~prefix:"zc_" w' && not (String.ends_with ~suffix:"_buf" w')) || w' = "zx_ula_attr" || w' = "zt_border" || w' = "zt_map" || w' = "zt_color" || w' = "zf_draw" || w' = "zf_dirty" then use w';
        Buffer.add_string b w'; i := !j
      end else (Buffer.add_char b text.[!i]; incr i)
    done;
    Buffer.contents b
  end

(* an instruction that writes register [r] (b c d e); a call may *)
let writes_reg r line =
  let t = String.trim line in
  let safe = (match String.index_opt t ';' with Some i -> String.sub t i (String.length t - i) = ";@safe" | None -> false) in
  let t = match String.index_opt t ';' with Some i -> String.trim (String.sub t 0 i) | None -> t in
  not safe &&
  let r = r in
  let w = match String.index_opt t ' ' with Some i -> String.sub t 0 i | None -> t in
  let ops = match String.index_opt t ' ' with Some i -> String.trim (String.sub t i (String.length t - i)) | None -> "" in
  let first = match String.index_opt ops ',' with Some i -> String.sub ops 0 i | None -> ops in
  let pair = match r with "b" | "c" -> "bc" | _ -> "de" in
  List.mem w [ "call"; "rst"; "exx"; "ldir"; "lddr"; "cpir"; "cpdr"; "inir"; "indr"; "otir"; "otdr";
               "ldi"; "ldd"; "cpi"; "cpd"; "ini"; "ind"; "outi"; "outd" ]
  || (w = "djnz" && r = "b")
  || (w = "ex" && ops = "de,hl" && pair = "de")
  || ((first = r || first = pair) && List.mem w [ "ld"; "inc"; "dec"; "pop"; "in"; "rl"; "rr"; "rlc"; "rrc";
                                                  "sla"; "sra"; "sll"; "srl"; "res"; "set"; "add"; "adc"; "sbc" ])

(* the lines between ;@body and its ;@endbody *)
let body_lines lines =
  let rec go depth acc = function
    | [] -> List.rev acc
    | l :: rest ->
      let t = String.trim l in
      if t = ";@body" then go (depth + 1) acc rest
      else if t = ";@endbody" then go (depth - 1) acc rest
      else go depth (if depth > 0 then l :: acc else acc) rest in
  go 0 [] lines

(* generate with [f]; keep it if [ok] says so of its lines, else undo *)
let attempt f ok =
  let before = Buffer.length buf and c = !counter and j = !jcount and js = Hashtbl.copy jumps in
  let lp = !loops in
  f ();
  let text = Buffer.sub buf before (Buffer.length buf - before) in
  if ok (String.split_on_char '\n' text) then true
  else begin
    Buffer.truncate buf before; counter := c; jcount := j; loops := lp;
    Hashtbl.reset jumps; Hashtbl.iter (Hashtbl.replace jumps) js; false
  end

(* s[i] = s[i] ± b behind casts that keep the bits (fix and ufix, i16
   and u16, i8 and u8: SPEC A3, the raw value kept), as the movement's
   x = ufix(fix(x) + vx): the same sum written as s[i] ± b, for the
   in-place change; None when there is no cast to drop or no such sum *)
let in_place s i v =
  let rec raw e = match e.k with
    | Cast x when size x.t = size e.t && is_fix x.t = is_fix e.t -> raw x
    | _ -> e in
  let rv = raw v in
  match rv.k with
  | B ((("+" | "-") as op), a, b) ->
    let ra = raw a in
    (match ra.k with
     | Ix (s', i') when s'.label = s.label && i' = i && (rv != v || ra != a)
                       && size b.t = size (elem s) && size ra.t = size (elem s) && simple b ->
       Some { k = B (op, ra, b); t = ra.t }
     | _ -> None)
  | _ -> None

let rec stmts l = List.iter stmt l

and stmt = function
  | SSet (s, e) -> gen e; store s
  | SSetIx (s, ({ k = K k; _ }), v) when column s <> None ->
    let c = Option.get (column s) + k in
    if wide v.t then (gen16 v; emit "ld a,l"; emit "ld (0x%04X),a" c; emit "ld a,h"; emit "ld (0x%04X),a" (c + 256))
    else (gen8 v; emit "ld (0x%04X),a" c)
  | SSetIx (s, i, v) when column s <> None && not (wide i.t) && simple i && in_place s i v <> None ->
    (* x = ufix(fix(x) + vx): the casts keep the bits, the field changed in place *)
    stmt (SSetIx (s, i, Option.get (in_place s i v)))
  | SSetIx (s, i, { k = B ((("+" | "-") as op), { k = Ix (s', i'); _ }, b); _ })
    when s.label = s'.label && i = i' && column s <> None && not (wide i.t) && simple i && simple b ->
    (* a field changed in place: one address, add (adc) on its planes *)
    let lo, hi = if op = "+" then "add", "adc" else "sub", "sbc" in
    if wide (elem s) then begin
      (match b.k with
       | K n -> col_addr s i;
         emit "ld a,(hl)"; emit "%s a,%d" lo (n land 0xFF); emit "ld (hl),a";
         emit "inc h"; emit "ld a,(hl)"; emit "%s a,%d" hi ((n lsr 8) land 0xFF); emit "ld (hl),a"
       | _ -> de16 b; col_addr s i;
         emit "ld a,(hl)"; emit "%s a,e" lo; emit "ld (hl),a";
         emit "inc h"; emit "ld a,(hl)"; emit "%s a,d" hi; emit "ld (hl),a")
    end else begin
      (match b.k with
       | K 1 -> col_addr s i; emit (if op = "+" then "inc (hl)" else "dec (hl)")
       | K n -> col_addr s i; emit "ld a,(hl)"; emit "%s %d" (if op = "+" then "add a," else "sub") (n land 0xFF); emit "ld (hl),a"
       | _ -> gen8 b; emit "ld e,a"; col_addr s i; emit "ld a,(hl)"; emit "%s e" (if op = "+" then "add a," else "sub"); emit "ld (hl),a")
    end
  | SSetIx (s, i, v) when column s <> None && not (wide i.t) && simple i ->
    (* the value in E (D), then the address from the index: only A, H, L *)
    (match v.k with
     | K n when not (wide v.t) -> col_addr s i; emit "ld (hl),%d" (n land 0xFF)
     | _ ->
       if wide v.t then (de16 v; col_addr s i; emit "ld (hl),e"; emit "inc h"; emit "ld (hl),d")
       else (gen8 v; emit "ld e,a"; col_addr s i; emit "ld (hl),e"))
  | SSetIx (s, i, v) when column s <> None && not (wide i.t) ->
    if wide v.t then (gen16 v; emit "push hl"; col_addr s i; emit "pop de"; emit "ld (hl),e"; emit "inc h"; emit "ld (hl),d")
    else (gen8 v; emit "push af"; col_addr s i; emit "pop af"; emit "ld (hl),a")
  | SSetIx (s, i, v) ->
    if wide v.t then (gen16 v; emit "push hl"; addr_of s i; emit "pop de"; emit "ld (hl),e"; emit "inc hl"; emit "ld (hl),d")
    else (gen8 v; emit "push af"; addr_of s i; emit "pop af"; emit "ld (hl),a")
  | SIf (c, a, []) -> let f = fresh () in jf c f; stmts a; label f
  | SIf (c, a, b) ->
    let f = fresh () and d = fresh () in
    jf c f; stmts a; jp_ "" d; label f; stmts b; label d
  | SWhile (c, body) ->
    let top = fresh () and out = fresh () in
    label top; jf c out;
    loops := (top, out) :: !loops; stmts body; loops := List.tl !loops;
    jp_ "" top; label out
  | SLoop body ->
    let top = fresh () and out = fresh () in
    label top;
    loops := (top, out) :: !loops; stmts body; loops := List.tl !loops;
    jp_ "" top; label out
  | SFor (s, lo, hi, step, incl, body)
    when not (wide s.sty) && not (List.mem_assoc s.label !in_reg) && (match hi.k with K _ -> true | _ -> false) ->
    (* the counter in a register the body never writes: B, then E, then D;
       only with a constant end (computing another end at each turn would
       take any register: the counter's too) *)
    let taken r = (r = "c" && !self_in_c <> None) || List.exists (fun (_, x) -> x = r) !in_reg in
    let rec try_regs = function
      | [] -> for_loop false s lo hi step incl body
      | r :: rest when taken r -> try_regs rest
      | r :: rest ->
        let ok = attempt (fun () ->
            in_reg := (s.label, r) :: !in_reg;
            let saved = !protect in
            protect := (match r with "b" | "c" -> "bc" | _ -> "de") :: !protect;
            for_loop true s lo hi step incl body;
            protect := saved;
            in_reg := List.tl !in_reg;
            emit "ld a,%s" r; emit "ld (%s),a" s.label)
            (fun lines -> not (List.exists (writes_reg r) (body_lines lines))) in
        if not ok then try_regs rest in
    try_regs [ "b"; "e"; "d" ]
  | SFor (s, lo, hi, step, incl, body) -> for_loop false s lo hi step incl body
  | SBreak -> (match !loops with (_, out) :: _ -> jp_ "" out | [] -> fail "break outside a loop")
  | SContinue -> (match !loops with (next, _) :: _ -> jp_ "" next | [] -> fail "continue outside a loop")
  | SReturn None -> emit "ret"
  | SReturn (Some e) -> gen e; emit "ret"
  | SExpr e -> gen e
  | SAsm (ins, _out, text, p) ->
    (match List.assoc_opt "hl" ins, List.assoc_opt "a" ins with
     | Some h, Some a -> gen16 h; emit "push hl"; gen8 a; emit "pop hl"
     | Some h, None -> gen16 h
     | None, Some a -> gen8 a
     | None, None -> ());
    Buffer.add_string buf (cells_names (asm_text p text)); Buffer.add_char buf '\n'
  | SCmd c -> command c
  | SResume k -> label (Printf.sprintf ".r%d" k)
  | SDispatch (pc, n) ->
    (* pc read once: 255 (the script done) returns, 0 falls through to the
       start, k jumps to resume point k *)
    gen8 pc; emit "cp 255"; emit "ret z";
    for k = 1 to n do emit "dec a"; jp_ "z" (Printf.sprintf ".r%d" k) done

and for_loop marked s lo hi step incl body =
    let top = fresh () and next = fresh () and out = fresh () in
    let bump () =
      match List.assoc_opt s.label !in_reg, step with
      | Some r, 1 -> emit "inc %s" r
      | Some r, -1 -> emit "dec %s" r
      | _ ->
        let one = { k = K step; t = s.sty } in
        gen { k = B ("+", { k = V s; t = s.sty }, one); t = s.sty }; store s in
    (match lo.k, hi.k with
     | K a, K z ->
       (* constant bounds: run while the counter has not come to the end
          (a u8 counter from 0 to 256 wraps to 0: the end) *)
       let z = if incl then z + step else z in
       let count = (z - a) / step in
       if (step > 0 && z > a) || (step < 0 && z < a) then begin
         gen lo; store s;
         label top;
         loops := (next, out) :: !loops; if marked then emit ";@body"; stmts body; if marked then emit ";@endbody"; loops := List.tl !loops;
         label next; bump ();
         if (z - a) mod step = 0 && count > 0 then begin
           let endv = z land (if wide s.sty then 0xFFFF else 0xFF) in
           jf { k = Cmp ("==", { k = V s; t = s.sty }, { k = K endv; t = s.sty }); t = Bool } top
         end else
           jt { k = Cmp ((if step > 0 then "<" else ">"), { k = V s; t = s.sty }, { k = K z; t = s.sty }); t = Bool } top;
         label out
       end
     | _ ->
       gen lo; store s;
       label top;
       let op = match step > 0, incl with true, false -> "<" | true, true -> "<=" | false, false -> ">" | false, true -> ">=" in
       jf { k = Cmp (op, { k = V s; t = s.sty }, hi); t = Bool } out;
       loops := (next, out) :: !loops; if marked then emit ";@body"; stmts body; if marked then emit ";@endbody"; loops := List.tl !loops;
       label next; bump (); jp_ "" top; label out)

(* a text position: column in E, row in C (rt_txt_at's; A free after);
   a constant straight into its register, not through A and the stack
   (mynos-luds: 4 bytes and 21 T less a constant) *)
and at x y =
  match x.k, y.k with
  | K a, K b -> emit "ld e,%d" (a land 0xFF); emit "ld c,%d" (b land 0xFF)
  | K a, _ -> gen8 y; emit "ld c,a"; emit "ld e,%d" (a land 0xFF)
  | _, K b -> gen8 x; emit "ld e,a"; emit "ld c,%d" (b land 0xFF)
  | _ -> gen8 x; emit "push af"; gen8 y; emit "ld c,a"; emit "pop af"; emit "ld e,a"

(* color's ink in A, paper in B (zt_color's, zc_color's): a constant paper
   straight into B (mynos-luds) *)
and ink_paper ink paper =
  match paper.k with
  | K b -> gen8 ink; emit "ld b,%d" (b land 0xFF)
  | _ -> gen8 paper; emit "push af"; gen8 ink; emit "pop bc"

and command = function
  | Screen m when zx () ->
    (* the sprites are drawn in software from spr_patterns: nothing to load;
       "keep": the screen as it is (a loading screen), only the maps cleared *)
    use (if m = "keep" then "rt_screen_keep" else "rt_screen"); di ();
    emit (if m = "keep" then "call rt_screen_keep" else "call rt_screen"); ei ()
  | Screen "bitmap16" ->
    (* screen 5 (MSX2): 212 lines, the sprite tables at 0x7600 / 0x7800
       (R#14 = 1 around the patterns' copy) *)
    use "rt_screen"; use "rt_screen5";
    emit "ld a,15"; emit "ld (FORCLR),a"; emit "ld a,1"; emit "ld (BAKCLR),a"; emit "ld (BDRCLR),a";
    emit "ld a,5"; emit "call rt_screen"; di (); emit "call rt_screen5"; ei ();
    if !has_sprites then begin
      use "rt_sprites_size"; use "rt_vcopy";
      di ();
      emit "ld a,2"; emit "call rt_sprites_size";
      emit "ld a,1"; emit "out (VDP_CTRL),a"; emit "ld a,0x8E"; emit "out (VDP_CTRL),a";
      if !global_sprites then (emit "ld hl,spr_patterns"; emit "ld de,0x3800"; emit "ld bc,spr_patterns_end-spr_patterns"; emit "call rt_vcopy");
      emit "ld a,(RG14SA)"; emit "out (VDP_CTRL),a"; emit "ld a,0x8E"; emit "out (VDP_CTRL),a";
      ei ()
    end
  | Screen "bitmap256" ->
    (* screen 8 (MSX2): 212 lines of 256 bytes, two 64 KB pages, the sprite
       tables at 0xF000 / 0xFA00 of page 0 (R#14 = 3 around the patterns'
       copy); the colours 0 around CHGMOD (rt_screen, SC78) *)
    use "rt_screen"; use "rt_screen78";
    emit "xor a"; emit "ld (FORCLR),a"; emit "ld (BAKCLR),a"; emit "ld (BDRCLR),a";
    emit "ld a,8"; emit "call rt_screen"; di (); emit "call rt_screen78"; ei ();
    if !has_sprites then begin
      use "rt_sprites_size"; use "rt_vcopy";
      di ();
      emit "ld a,2"; emit "call rt_sprites_size";
      emit "ld a,3"; emit "out (VDP_CTRL),a"; emit "ld a,0x8E"; emit "out (VDP_CTRL),a";
      if !global_sprites then (emit "ld hl,spr_patterns"; emit "ld de,0x3000"; emit "ld bc,spr_patterns_end-spr_patterns"; emit "call rt_vcopy");
      emit "ld a,(RG14SA)"; emit "out (VDP_CTRL),a"; emit "ld a,0x8E"; emit "out (VDP_CTRL),a";
      ei ()
    end
  | Screen m when !cells ->
    (* the cells (msxcell.asm): screen 2 a bitmap, white on black, a black
       border, cleared; keep: as it is, only the maps cleared *)
    use "zc_screen";
    emit "ld a,%d" (if m = "keep" then 1 else 0); di (); emit "call zc_screen"; ei ()
  | Screen m ->
    use "rt_screen";
    (* the MSX2: screen 4, screen 2 with sprite mode 2 (SPEC B1) *)
    (* the default colours (SPEC B1): white on black, a black border *)
    emit "ld a,15"; emit "ld (FORCLR),a"; emit "ld a,1"; emit "ld (BAKCLR),a"; emit "ld (BDRCLR),a";
    emit "ld a,%d" (if m = "tiles" || m = "tiles_nofont" then (if !target = "msx2" then 4 else 2) else 1);
    emit "call rt_screen";
    di (); emit "call CHGCLR"; ei ();
    if m = "tiles" then (use "rt_load_font"; di (); emit "call rt_load_font"; ei ());
    if !has_sprites then begin
      (* 16 x 16 sprites, their patterns *)
      use "rt_sprites_size"; use "rt_vcopy";
      di ();
      emit "ld a,2"; emit "call rt_sprites_size";
      if !global_sprites then (emit "ld hl,spr_patterns"; emit "ld de,(PATBAS)"; emit "ld bc,spr_patterns_end-spr_patterns"; emit "call rt_vcopy");
      ei ()
    end
  | Text (x, y, s) ->
    (* (a program in screen 5: the glyphs drawn there, rt_t5_*, which in
       the other modes go on to the name table's routines) *)
    let at_r = t5r "rt_txt_at" and puts = t5r "rt_txt_puts" in
    use at_r; use puts;
    (match s.k with
     | KStr _ -> at x y; di (); emit "call %s" at_r; gen16 s; emit "call %s" puts; ei ()
     | _ -> gen16 s; emit "push hl"; at x y; di (); emit "call %s" at_r; emit "pop hl"; emit "call %s" puts; ei ())
  | Put (x, y, t) ->
    let at_r = t5r "rt_txt_at" and putc = t5r "rt_txt_putc" in
    use at_r; use putc;
    gen8 t; emit "push af"; at x y; di (); emit "call %s" at_r; emit "pop af"; emit "call %s" putc; ei ()
  | Number (x, y, v, digits) when !s5 ->
    use "rt_t5_at"; use "rt_t5_num";
    gen v;
    if not (wide v.t) then (if signed v.t then (emit "ld l,a"; emit "rla"; emit "sbc a,a"; emit "ld h,a") else (emit "ld l,a"; emit "ld h,0"));
    emit "push hl"; at x y; di (); emit "call rt_t5_at"; emit "pop hl";
    emit "ld c,%d" digits; emit "call rt_t5_num"; ei ()
  | Number (x, y, v, digits) ->
    let at_r = t5r "rt_txt_at" and num = t5r "rt_txt_num" and putc = t5r "rt_txt_putc" in
    use at_r; use num;
    gen v;
    if not (wide v.t) then (if signed v.t then (emit "ld l,a"; emit "rla"; emit "sbc a,a"; emit "ld h,a") else (emit "ld l,a"; emit "ld h,0"));
    emit "push hl";
    at x y;
    di ();
    emit "call %s" at_r;
    emit "pop hl";
    if signed v.t then begin
      use putc;
      let pos = fresh () in
      emit "bit 7,h"; jp_ "z" pos; emit "push hl"; emit "ld a,45"; emit "call %s" putc; emit "pop hl";
      neg16 (); label pos
    end;
    emit "ld c,%d" digits;
    emit "call %s" num;
    ei ()
  | Border c when zx () || !cells -> use "zt_border"; gen8 c; emit "call zt_border"
  | Color (ink, paper, border) when !cells ->
    (* the cells (msxcell.asm): the Spectrum's attribute, as zt_color *)
    use "zc_color";
    ink_paper ink paper; emit "call zc_color";
    (match border with Some b -> use "zt_border"; gen8 b; emit "call zt_border" | None -> ())
  | Color (ink, paper, border) when zx () ->
    use "zt_color";
    ink_paper ink paper; emit "call zt_color";
    (match border with Some b -> use "zt_border"; gen8 b; emit "call zt_border" | None -> ())
  | Border c ->
    use "rt_wrvdp";
    gen8 c; emit "and 0x0F"; emit "ld (BDRCLR),a"; emit "ld b,a"; emit "ld a,(RG7SAV)"; emit "and 0xF0";
    emit "or b"; emit "ld b,a"; emit "ld c,7"; di (); emit "call rt_wrvdp"; ei ()
  | Color (ink, paper, border) ->
    gen8 ink; emit "ld (FORCLR),a";
    gen8 paper; emit "ld (BAKCLR),a";
    (match border with Some b -> gen8 b; emit "ld (BDRCLR),a" | None -> ());
    emit "call CHGCLR"
  | Cls -> let r = t5r "rt_txt_clear" in use r; di (); emit "call %s" r; ei ()
  | Logs [] -> ()                    (* a log without --debug: nothing *)
  | Logs parts ->
    (* a method's self kept in C: BC saved around each of the log's calls
       (a debug build's only: not counted against self in C, so that the
       game without --debug is the one measured) *)
    let dcall r =
      if !self_in_c <> None then (emit "push bc"; emit "call %s ;@safe" r; emit "pop bc ;@safe")
      else emit "call %s" r in
    List.iter (function
        | Either.Left l -> use "rt_dbg_str"; emit "ld hl,%s" l; dcall "rt_dbg_str"
        | Either.Right v ->
          gen v;
          if not (wide v.t) then (if signed v.t then (emit "ld l,a"; emit "rla"; emit "sbc a,a"; emit "ld h,a") else (emit "ld l,a"; emit "ld h,0"));
          let r = if signed v.t then "zt_dbg_sdec" else "zt_dbg_dec" in
          use r; dcall r) parts;
    use "zt_dbg_nl"; dcall "zt_dbg_nl"
  | WaitFrame ->
    if !in_irq then fail "wait frame in the interrupt";
    if !line_wait then begin
      (* a line interrupt wakes halt too: wait for the frame counter *)
      let w = fresh () in
      emit "ld a,(sys_frame)"; emit "ld b,a"; label w; halt (); emit "ld a,(sys_frame)"; emit "cp b";
      emit "jr z,%s" w
    end else
    halt ();
    if !has_input then ((if not !custom_input then use "zt_input_poll"); di (); emit "call zt_input_poll"; ei ());
    (* the cells (msxcell.asm): the Spectrum's FLASH, its cells swapped each 16 of its frames *)
    if !cells then (use "zc_flash"; emit "call zc_flash")
  | WaitTick n ->
    (* tick every N: the frames counted from the last step's start, so a
       step whose work passes a frame keeps its N frames (two halts after
       it would make it N + 1) *)
    if !in_irq then fail "wait frame in the interrupt";
    let w = fresh () and d = fresh () in
    label w; emit "ld hl,(sys_frame)"; emit "ld de,(zt_tick0)"; emit "or a"; emit "sbc hl,de";
    emit "ld a,h"; emit "or a"; emit "jr nz,%s" d; emit "ld a,l"; emit "cp %d" n; emit "jr nc,%s" d;
    halt (); emit "jr %s" w;
    label d; emit "ld hl,(sys_frame)"; emit "ld (zt_tick0),hl";
    if !has_input then ((if not !custom_input then use "zt_input_poll"); di (); emit "call zt_input_poll"; ei ())
  | FlushSprites ->
    (* rotated (multiplexed) on the TMS9918; on the MSX2 in sprite mode 2
       in the list's order, as msxdsl's scenes do (rt_dl_auto): 8 sprites a
       line, and a rotation would rewrite the colour slots every frame *)
    let keep = if !target = "msx2" then 0 else !Check.keep_bytes in
    if !masked then begin
      (* sprites masked (zxbeam.asm): the list published, then drawn row
         by row with the beam; a beep's frame after it *)
      use "rt_dl_swap"; use "zbm_flush";
      halt ();
      emit "ld hl,(sys_frame)"; emit "ld (zt_tick0),hl";
      di (); emit "call rt_dl_swap"; ei (); emit "call zbm_flush";
      if !Check.beep_after_flush then (use "rt_beep_update"; emit "call rt_beep_update")
    end else
    if !pixel_scroll then begin
      (* a PixelScroll (zxpix.asm): the list published, then the view and
         the sprites drawn on the hidden screen, interrupts on *)
      use "rt_dl_swap"; use "zxp_frame";
      di (); emit "call rt_dl_swap"; ei (); emit "call zxp_frame"
    end else
    let flush = if !target = "msx2" then "rt_dl_auto" else if keep > 0 then "rt_dl_rotk" else "rt_dl_mux" in
    use "rt_dl_swap"; use flush;
    di (); emit "call rt_dl_swap";
    (* draw … first: its entries at the SAT's head (msxdsl's keep=n) *)
    if keep > 0 then emit "ld a,%d" keep;
    emit "call %s" flush; ei ()
  | DrawFixed (base, idx, x, y, pat, col) ->
    (* a fixed sprite (msxdsl's _msx_rt.sat): its shadow SAT entry n: y - 1
       (208, the list's end, becomes 209), x, pattern, colour; then marked
       written (MSX2: rv_sdirty, after the stores) *)
    use "rt_sprites_flush";
    let ok = fresh () in
    gen8 col; emit "push af";
    gen8 pat; emit "push af";
    gen8 x; emit "push af";
    gen8 y; emit "dec a"; emit "cp 208"; emit "jr nz,%s" ok; emit "inc a"; label ok; emit "push af";
    (match Option.map simp idx with
     | Some { k = K n; _ } -> emit "ld hl,rv_sat+%d" (4 * ((n + base) land 0x1F))
     | None -> emit "ld hl,rv_sat+%d" (4 * base)
     | Some i ->
       gen8 i; if base > 0 then emit "add a,%d" base;
       emit "add a,a"; emit "add a,a"; emit "ld l,a"; emit "ld h,0"; emit "ld de,rv_sat"; emit "add hl,de");
    emit "pop af"; emit "ld (hl),a"; emit "inc hl";
    emit "pop af"; emit "ld (hl),a"; emit "inc hl";
    emit "pop af"; emit "ld (hl),a"; emit "inc hl";
    emit "pop af"; emit "ld (hl),a";
    if !target = "msx2" then (use "rt_spr2_vars"; emit "ld (rv_sdirty),sp")
  | SatHide n ->
    use "rt_sprites_flush";
    (match (simp n).k with
     | K k -> emit "ld hl,rv_sat+%d" (4 * (k land 0x1F))
     | _ -> gen8 n; emit "add a,a"; emit "add a,a"; emit "ld l,a"; emit "ld h,0"; emit "ld de,rv_sat"; emit "add hl,de");
    emit "ld (hl),SPR_HIDE";
    if !target = "msx2" then (use "rt_spr2_vars"; emit "ld (rv_sdirty),sp")
  | Draw (x, y, pat, col) ->
    (* an entry of the display list (msxdsl's): y - 1 (208, the list's end,
       becomes 209), x, pattern, colour; dropped when 32 are there *)
    use "rt_dl_vars";
    let ok = fresh () and full = fresh () in
    if light x && light y && light pat && light col then begin
      (* DE the list's pointer: each value made in A (only A, H, L used) *)
      emit "ld de,(rv_dl_ptr)"; emit "ld a,(rv_dl_end)"; emit "cp e"; emit "jr z,%s" full;
      gen8 y; emit "dec a"; emit "cp 208"; emit "jr nz,%s" ok; emit "inc a"; label ok;
      emit "ld (de),a"; emit "inc de";
      gen8 x; emit "ld (de),a"; emit "inc de";
      gen8 pat; emit "ld (de),a"; emit "inc de";
      gen8 col; emit "ld (de),a"; emit "inc de";
      emit "ld (rv_dl_ptr),de";
      label full
    end else if !self_in_c <> None then begin
      (* self kept in C: the four values on the stack, then stored from
         the entry's end back (A, H, L and DE only) *)
      let done_ = fresh () in
      emit ";@selfd";
      gen8 y; emit "dec a"; emit "cp 208"; emit "jr nz,%s" ok; emit "inc a"; label ok; emit "push af";
      gen8 x; emit "push af";
      gen8 pat; emit "push af";
      gen8 col; emit "push af";
      emit "ld hl,(rv_dl_ptr)"; emit "ld a,(rv_dl_end)"; emit "cp l"; emit "jr z,%s" full;
      emit "inc hl"; emit "inc hl"; emit "inc hl";
      emit "pop af"; emit "ld (hl),a"; emit "dec hl";
      emit "pop af"; emit "ld (hl),a"; emit "dec hl";
      emit "pop af"; emit "ld (hl),a"; emit "dec hl";
      emit "pop af"; emit "ld (hl),a";
      emit "ld de,4"; emit "add hl,de"; emit "ld (rv_dl_ptr),hl"; emit "jr %s" done_;
      label full; emit "ld hl,8"; emit "add hl,sp"; emit "ld sp,hl";
      label done_
    end else if !in_reg = [] && List.length (List.filter (fun v -> not (light v)) [ y; x; pat; col ]) = 1
                && List.for_all (fun v -> light v || not (calls_out v)) [ y; x; pat; col ] then begin
      (* one value that is not light (a colour from a table): made first,
         into its register, then the light ones into theirs (only A, H, L
         used: B, C, D, E kept), none on the stack. The order changes only
         reads: the value made first calls nothing *)
      let one (v, r) =
        gen8 v;
        if r = "b" then (emit "dec a"; emit "cp 208"; emit "jr nz,%s" ok; emit "inc a"; label ok);
        emit "ld %s,a" r in
      let vs = [ y, "b"; x, "c"; pat, "d"; col, "e" ] in
      List.iter one (List.filter (fun (v, _) -> not (light v)) vs);
      List.iter one (List.filter (fun (v, _) -> light v) vs);
      emit "ld hl,(rv_dl_ptr)"; emit "ld a,(rv_dl_end)"; emit "cp l"; emit "jr z,%s" full;
      emit "ld (hl),b"; emit "inc hl"; emit "ld (hl),c"; emit "inc hl"; emit "ld (hl),d"; emit "inc hl";
      emit "ld (hl),e"; emit "inc hl"; emit "ld (rv_dl_ptr),hl";
      label full
    end else begin
    gen8 y; emit "dec a"; emit "cp 208"; emit "jr nz,%s" ok; emit "inc a"; label ok; emit "push af";
    gen8 x; emit "push af";
    gen8 pat; emit "push af";
    gen8 col; emit "ld e,a";
    emit "pop af"; emit "ld d,a"; emit "pop af"; emit "ld c,a"; emit "pop af"; emit "ld b,a";
    emit "ld hl,(rv_dl_ptr)"; emit "ld a,(rv_dl_end)"; emit "cp l"; emit "jr z,%s" full;
    emit "ld (hl),b"; emit "inc hl"; emit "ld (hl),c"; emit "inc hl"; emit "ld (hl),d"; emit "inc hl";
    emit "ld (hl),e"; emit "inc hl"; emit "ld (rv_dl_ptr),hl";
    label full
    end

(* ---------------------------------------------------------------- the program *)

type output = { rom : string; asm : string; symbols : (string * int) list; report : string;
                origin : int;      (* where rom's first byte goes: 0x4000 (MSX), 0x8000 (ZX) *)
                zx_banks : (int * string) list }   (* the 128K: its banks' 16 KB at 0xC000 *)

(* an instruction that writes C (a call may) *)
(* what writes C (self kept there): writes_reg's rule, and an asm block *)
let writes_c line = writes_reg "c" line || String.trim line = "@@asm"

let proc_text ~irq (p : proc) =
  in_irq := irq;
  cur_proc := p.plabel;
  let body () =
    stmts p.body;
    (match List.rev p.body with SReturn _ :: _ -> () | _ -> emit "ret") in
  let self = match p.params with s :: _ when s.sname = "self" -> Some s | _ -> None in
  let has_asm = List.exists (function SAsm _ -> true | _ -> false) p.body in
  (match self with
   | Some s when not has_asm ->
     (* tried with self in C; kept if nothing in the code writes C *)
     let before = Buffer.length buf and saved = (!counter, !jcount, Hashtbl.copy jumps) in
     self_in_c := Some s.label;
     label p.plabel;
     emit "ld c,a";
     let start = Buffer.length buf in
     body ();
     self_in_c := None;
     let text = Buffer.sub buf start (Buffer.length buf - start) in
     let lines = String.split_on_char '\n' text in
     (* worth it: ~9 T an access to self (ld a,c for ld a,(self); the
        entry's ld c,a too) against 21 T a call saved around and ~60 a
        draw without B, C (counted once, in a loop or not) *)
     let n p = List.length (List.filter p lines) in
     let has s l = let t = String.trim l in String.length t >= String.length s
                                            && String.sub t (String.length t - String.length s) (String.length s) = s in
     let gain = 9 * (1 + n (fun l -> String.trim l = "ld a,c" || String.trim l = "ld l,c"))
                - 21 * n (has ";@selfc") - 60 * n (fun l -> String.trim l = ";@selfd") in
     if gain <= 0 || List.exists writes_c lines then begin
       Buffer.truncate buf before;
       let c, j, js = saved in
       counter := c; jcount := j; Hashtbl.reset jumps; Hashtbl.iter (Hashtbl.replace jumps) js;
       label p.plabel; emit "ld (%s),a" s.label; body ()
     end
   | Some s -> label p.plabel; emit "ld (%s),a" s.label; body ()
   | None -> label p.plabel; body ());
  label (p.plabel ^ "__end");
  Buffer.add_char buf '\n'

(* the jumps' text; a few local improvements on the lines *)
let render code =
  let lines = String.split_on_char '\n' code in
  let lines = List.map (fun l ->
      let t = String.trim l in
      if String.length t > 3 && String.sub t 0 3 = "@@J" then begin
        let id = int_of_string (String.sub t 3 (String.length t - 3)) in
        let cc, target, short, _ = Hashtbl.find jumps id in
        Printf.sprintf "    %s %s%s" (if !short then "jr" else "jp") (if cc = "" then "" else cc ^ ",") target
      end else l) lines in
  (* ld (x),a then ld a,(x): the second goes; push then pop of the same:
     both go; a jump to the next line goes *)
  let rec peep = function
    (* ld a,(hl) / ld r,a, then A loaded again: ld r,(hl) (A's value lost
       at once, the flags untouched by both) *)
    | a :: b :: c :: rest
      when String.trim a = "ld a,(hl)"
           && List.mem (String.trim b) [ "ld b,a"; "ld c,a"; "ld d,a"; "ld e,a" ]
           && (let tc = String.trim c in String.starts_with ~prefix:"ld a," tc && tc <> "ld a,a"
                                          && not (String.starts_with ~prefix:"ld a,(hl" tc)) ->
      peep (("    ld " ^ String.sub (String.trim b) 3 1 ^ ",(hl)") :: c :: rest)
    | a :: b :: rest ->
      let ta = String.trim a and tb = String.trim b in
      let store_load =
        (String.length ta > 4 && String.sub ta 0 4 = "ld (" && String.length tb > 6
         && (let ra = String.sub ta 3 (String.length ta - 3) in
             (* "(x),a" against "a,(x)"; "(x),hl" against "hl,(x)" *)
             match String.rindex_opt ra ',' with
             | Some i -> let mem = String.sub ra 0 i and reg = String.sub ra (i + 1) (String.length ra - i - 1) in
               tb = Printf.sprintf "ld %s,%s" reg mem
             | None -> false)) in
      if store_load then peep (a :: rest)
      else if (ta = "push af" && tb = "pop af") || (ta = "push hl" && tb = "pop hl") then peep rest
      else if ta = "cp 0" then "    or a" :: peep (b :: rest)
      (* and/or/xor set the flags as or a does (Z, S, C cleared): the or a
         after one goes *)
      else if tb = "or a" && ta <> "or a"
              && (String.starts_with ~prefix:"and " ta || String.starts_with ~prefix:"or " ta
                  || String.starts_with ~prefix:"xor " ta) then peep (a :: rest)
      else if (ta = "ld a,h" && tb = "ld h,a") || (ta = "ld a,l" && tb = "ld l,a") then peep (a :: rest)
      (* ld r,a then ld a,r: A holds r already (a method's ld c,a, then
         its self read) *)
      else if List.exists (fun r -> ta = "ld " ^ r ^ ",a" && tb = "ld a," ^ r) [ "b"; "c"; "d"; "e"; "h"; "l" ] then peep (a :: rest)
      else a :: peep (b :: rest)
    | l -> l in
  (* a load of A from a memory cell that A holds already goes: A known to
     be (M) after ld a,(M) or ld (M),a, while the lines after touch
     neither A nor memory (the list below; a label that is jumped to, a
     call or anything else forgets it) *)
  let fixed_mem m = not (List.exists (fun r ->
      let n = String.length r and lm = String.length m in
      let rec at i = i + n <= lm && (String.sub m i n = r || at (i + 1)) in at 0) [ "hl"; "de"; "bc"; "ix"; "iy"; "sp" ]) in
  let keeps t =
    let p x = String.starts_with ~prefix:x t in
    p "cp " || p "jr " || (p "jp " && t <> "jp (hl)") || p "djnz " || p "push " || t = "ex de,hl" || t = "or a" || t = "and a"
    || List.exists (fun r -> p ("ld " ^ r ^ ",") && not (String.contains t '(' && p ("ld (" ^ r))) [ "b"; "c"; "d"; "e"; "h"; "l"; "hl"; "de"; "bc" ]
    || List.exists (fun r -> t = "inc " ^ r || t = "dec " ^ r) [ "b"; "c"; "d"; "e"; "h"; "l"; "hl"; "de"; "bc" ]
    || p "add hl," || p "sbc hl," || p "adc hl," || (String.length t > 3 && String.sub t 0 3 = ".zj") in
  let rec reload known = function
    | [] -> []
    | l :: rest ->
      let t = String.trim l in
      let mem_of pre = if String.starts_with ~prefix:pre t then Some (String.sub t (String.length pre) (String.length t - String.length pre)) else None in
      (match mem_of "ld a,(" with
       | Some m when String.ends_with ~suffix:")" m && fixed_mem m ->
         let m = String.sub m 0 (String.length m - 1) in
         if known = Some m then reload known rest else l :: reload (Some m) rest
       | _ ->
         match mem_of "ld (" with
         | Some r when String.ends_with ~suffix:"),a" r && fixed_mem r ->
           l :: reload (Some (String.sub r 0 (String.length r - 3))) rest
         | _ ->
           if t = "" || String.starts_with ~prefix:";" t then l :: reload known rest
           else if keeps t then l :: reload known rest
           else l :: reload None rest) in
  (* a field's address L = base + N (the actors' columns: H the field's
     page, L the slot plus the field's offset) that L holds already goes:
     ld a,c / add a,N / ld l,a (or ld a,(self), ld a,b; ld l,c) before
     ld h,P, when the lines since touched neither L nor the base and the
     line after ld h (and inc h) uses (hl) without reading A (A held the
     address only). Any line not known to keep them forgets it. *)
  let field_addr ls =
    let tr = List.map String.trim in
    let base b = b = "c" || b = "b" || (String.length b > 2 && b.[0] = '(' && b.[String.length b - 1] = ')' && fixed_mem (String.sub b 1 (String.length b - 2))) in
    match ls with
    | a :: b :: c :: d :: rest when (match tr [ a; b; c; d ] with
        | [ ta; tb; "ld l,a"; td ] -> String.starts_with ~prefix:"ld a," ta && base (String.sub ta 5 (String.length ta - 5))
                                      && String.starts_with ~prefix:"add a," tb && String.starts_with ~prefix:"ld h," td
        | _ -> false) ->
      let ta = String.trim a and tb = String.trim b in
      Some (String.sub ta 5 (String.length ta - 5) ^ "+" ^ String.sub tb 6 (String.length tb - 6), [ a; b; c ], d :: rest)
    | a :: c :: d :: rest when (match tr [ a; c; d ] with
        | [ ta; "ld l,a"; td ] -> String.starts_with ~prefix:"ld a," ta && base (String.sub ta 5 (String.length ta - 5))
                                  && String.starts_with ~prefix:"ld h," td
        | _ -> false) ->
      let ta = String.trim a in Some (String.sub ta 5 (String.length ta - 5) ^ "+0", [ a; c ], d :: rest)
    | a :: d :: rest when (let ta = String.trim a in (ta = "ld l,c" || ta = "ld l,b") && String.starts_with ~prefix:"ld h," (String.trim d)) ->
      Some (String.sub (String.trim a) 5 1 ^ "+0", [ a ], d :: rest)
    | _ -> None in
  let src_of key = String.sub key 0 (String.index key '+') in
  (* after ld h,P (and inc h): a use of (hl) that does not read A *)
  let no_a_after = function
    | _ :: rest ->
      let rest = match rest with x :: r when String.trim x = "inc h" -> r | r -> r in
      (match rest with
       | x :: _ -> let t = String.trim x in
         t = "ld a,(hl)" || t = "inc (hl)" || t = "dec (hl)" || t = "ld e,(hl)" || t = "ld d,(hl)"
         || (String.starts_with ~prefix:"ld (hl)," t && t <> "ld (hl),a")
       | [] -> false)
    | [] -> false in
  let l_keeps key t =
    let p x = String.starts_with ~prefix:x t in
    let src = src_of key in
    let writes_src = (src = "c" && (p "ld c," || t = "inc c" || t = "dec c" || p "pop bc" || p "ld bc,"))
                     || (src = "b" && (p "ld b," || t = "inc b" || t = "dec b" || p "pop bc" || p "ld bc," || p "djnz "))
                     || (src.[0] = '(' && p ("ld " ^ src)) in
    not writes_src &&
    (t = "" || p ";" || (String.length t > 3 && String.sub t 0 3 = ".zj")
     || p "ld h," || t = "inc h" || t = "dec h" || t = "ld a,(hl)" || p "ld (hl)," || t = "inc (hl)" || t = "dec (hl)"
     || List.mem t [ "ld e,(hl)"; "ld d,(hl)"; "ld b,(hl)"; "ld c,(hl)"; "ld e,a"; "ld d,a"; "ld b,a"; "ld c,a"; "ld a,e"; "ld a,d";
                     "ld a,b"; "ld a,c"; "ld a,h"; "inc a"; "dec a"; "neg"; "cpl"; "rla"; "rra"; "rlca"; "rrca"; "or a"; "and a";
                     "srl a"; "sla a"; "sra a"; "push af"; "pop af"; "push de"; "pop de"; "push bc"; "pop bc" ]
     || (p "ld a," && not (p "ld a,(hl")) || p "ld e," && not (p "ld e,(") || p "ld d," && not (p "ld d,(") || p "ld de,"
     || p "add a," || p "adc a," || p "sub " || p "sbc a," || p "and " || p "or " || p "xor " || p "cp "
     || (p "jr " || (p "jp " && t <> "jp (hl)"))
     || (p "ld (" && String.ends_with ~suffix:"),a" t && fixed_mem (String.sub t 4 (String.length t - 6)))) in
  let rec lre known = function
    | [] -> []
    | (l :: rest) as ls ->
      (match field_addr ls with
       | Some (key, addr, after) ->
         if known = Some key && no_a_after after then lre known after
         else addr @ lre (Some key) after
       | None ->
         let t = String.trim l in
         l :: lre (match known with Some k when l_keeps k t -> known | _ -> None) rest) in
  String.concat "\n" (lre None (reload None (peep lines)))

let string_db s =
  let b = Buffer.create (String.length s * 2) in
  let quote = ref false in
  let item x = if Buffer.length b > 0 then Buffer.add_char b ','; Buffer.add_string b x in
  String.iter (fun c ->
      if c >= ' ' && c <= '~' && c <> '"' then begin
        if not !quote then (if Buffer.length b > 0 then Buffer.add_char b ','; Buffer.add_char b '"'; quote := true);
        Buffer.add_char b c
      end else begin
        if !quote then (Buffer.add_char b '"'; quote := false);
        item (string_of_int (Char.code c))
      end) s;
  if !quote then Buffer.add_char b '"';
  item "0";
  Buffer.contents b

(* the tables named prunable (a font's tiles') left out of the text when
   no line but their own definition names them: their label's line and
   the db/dw lines after it *)
let prune labels text =
  if labels = [] then text else begin
    let lines = String.split_on_char '\n' text in
    let word_in l w =
      let n = String.length w and m = String.length l in
      let ident c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' || c = '.' in
      let rec from i =
        match String.index_from_opt l i w.[0] with
        | None -> false
        | Some k ->
          if k + n <= m && String.sub l k n = w
             && (k = 0 || not (ident l.[k - 1])) && (k + n = m || not (ident l.[k + n])) then true
          else if k + 1 < m then from (k + 1) else false in
      n > 0 && m >= n && from 0 in
    let unused = List.filter (fun lb ->
        not (List.exists (fun l -> String.trim l <> lb ^ ":" && word_in l lb) lines)) labels in
    let rec drop acc skip = function
      | [] -> List.rev acc
      | l :: rest ->
        let t = String.trim l in
        if List.exists (fun lb -> t = lb ^ ":") unused then drop acc true rest
        else if skip && (String.starts_with ~prefix:"db " t || String.starts_with ~prefix:"dw " t) then drop acc true rest
        else drop (l :: acc) false rest in
    String.concat "\n" (drop [] false lines)
  end

let build (g : game) =
  Buffer.clear buf; Hashtbl.reset used; counter := 0; loops := []; asm_blocks := 0; asm_ram := [];
  (* sprites: the size set by screen; the global patterns copied there,
     a group's by sprites.load *)
  s5 := g.uses_s5 && !target = "msx2";
  cells := g.cells;
  masked := g.masked;
  has_sprites := g.sprite_bytes <> [] || g.sprite_groups <> []; global_sprites := g.sprite_bytes <> []; has_input := g.uses_input; custom_input := g.uses_input && g.controls;
  if g.uses_dl then (use "rt_dl_reset"; use "rt_dl_vars");
  let reachable =
    let seen = Hashtbl.create 32 in
    let byname n = List.find (fun p -> p.pname = n) g.procs in
    let rec go (p : proc) = if not (Hashtbl.mem seen p.pname) then (Hashtbl.add seen p.pname (); List.iter (fun c -> go (byname c)) p.calls) in
    go (List.hd g.procs);
    (match g.vblank with Some v -> go v | None -> ());
    List.filter (fun p -> Hashtbl.mem seen p.pname) g.procs in
  (* the two worlds (SPEC §A9): a procedure reached from main and from the
     interrupt is an error *)
  let world root =
    let seen = Hashtbl.create 16 in
    let byname n = List.find (fun p -> p.pname = n) g.procs in
    let rec go (p : proc) = if not (Hashtbl.mem seen p.pname) then (Hashtbl.add seen p.pname (); List.iter (fun c -> go (byname c)) p.calls) in
    go root; seen in
  (match g.vblank with
   | Some v ->
     let m = world (List.hd g.procs) and i = world v in
     Hashtbl.iter (fun n () -> if n <> "main" && Hashtbl.mem m n then
                      fail "%s is called from main and from on vblank: one world only (or inline it)" n) i
   | None -> ());
  (* no recursion (SPEC §A6): frames are static *)
  let byname n = List.find (fun (p : proc) -> p.pname = n) g.procs in
  let rec visit path (p : proc) =
    if List.mem p.pname path then
      fail "recursion is not allowed: %s" (String.concat " -> " (List.rev (p.pname :: path)));
    List.iter (fun c -> visit (p.pname :: path) (byname c)) p.calls in
  List.iter (visit []) reachable;
  (* the columns, at 0xC000 (page-aligned): a 16-bit field's two planes on
     a pair of pages at the same offset, the 8-bit ones on single pages *)
  Hashtbl.reset columns;
  let col_syms = List.filter (fun s -> String.length s.label > 2 && String.sub s.label 0 2 = "f_") g.globals in
  (* the RAM's start: the MSX's page 3; on the Spectrum above the stack,
     0x5C00 (the ROM's system variables, unused: an IM2 handler of ours) *)
  let ram_page = if zx () then 0x5C else 0xC0 in
  let next_page = ref ram_page in
  let pairs = ref [] and singles = ref [] in   (* (page, used) *)
  let place s =
    let n = match s.sty with Arr (_, n) -> n | _ -> 1 in
    let w = wide (elem s) in
    let pool = if w then pairs else singles in
    let fits (_, used) = used + n <= 256 in
    let page, used = match List.find_opt fits !pool with
      | Some pu -> pu
      | None ->
        let pu = (!next_page, 0) in
        next_page := !next_page + (if w then 2 else 1);
        pool := !pool @ [ pu ]; pu in
    pool := List.map (fun (p, u) -> if p = page then (p, used + n) else (p, u)) !pool;
    Hashtbl.replace columns s.label ((page lsl 8) + used) in
  List.iter (fun s -> if wide (elem s) then place s) col_syms;
  List.iter (fun s -> if not (wide (elem s)) then place s) col_syms;
  let columns_end = !next_page lsl 8 in
  (* the code *)
  Hashtbl.reset jumps; jcount := 0;
  (* (the 128K with bank 7 kept at 0xC000, a world's or a scroller's
     second screen, the game's: the songs stay in the program) *)
  audio_bank := (if zx () && ((g.bank7 && not (List.mem_assoc "ZXP_ROWS" g.equates))
                                || (List.mem_assoc "ZW_TAKEN" g.equates || List.mem_assoc "ZS_ROWS" g.equates) && !shadow_ok)
                 then 0 else g.audio_bank);
  (* a PixelScroll's game (bank 7 kept at 0xC000): its songs in a data
     bank all the same, mapped by the audio's trampolines from the copy of
     port 0x7FFD (the screen shown kept), bank 7 back after *)
  keep7 := zx () && g.bank7 && !audio_bank > 0;
  Hashtbl.reset audio_calls;
  line_wait := g.line_irq <> None && not (zx ());
  pixel_scroll := List.mem_assoc "ZXP_ROWS" g.equates;
  let irq_world = match g.vblank with Some v -> world v | None -> Hashtbl.create 1 in
  (* MegaROM code banks: a proc's text cut out to its bank's buffer *)
  let bank_code : (int, Buffer.t) Hashtbl.t = Hashtbl.create 4 in
  (* (bank auto's measuring build: the procs' banks, by label, for the
     calls in each text) *)
  let proc_banks = Hashtbl.create 64 in
  List.iter (fun (q : proc) -> Hashtbl.replace proc_banks q.plabel q.pbank) reachable;
  let const_tables = Hashtbl.fold (fun n (b, _) acc -> if b > 0 then ("t_" ^ n, b) :: acc else acc) Syntax.const_banks []
                     @ !Check.tile_tables in
  let banked_labels = List.filter_map (fun (p : proc) -> if p.pbank > 0 then Some (p.plabel, p.pbank) else None) reachable in
  List.iter (fun (p : proc) ->
      let irq = Hashtbl.mem irq_world p.pname in
      let measuring = !Check.auto_top > 0 in
      let virt b = b >= Check.auto_base && b < !Check.auto_top in
      if irq && p.pbank > 0 && not (measuring && virt p.pbank) then
        fail "%s is in bank %d but the interrupt calls it: the interrupt's code stays in the home" p.pname p.pbank;
      let before = Buffer.length buf in
      proc_text ~irq p;
      (* a const table in bank N is read by the code of bank N only: page 2
         holds another bank while other code runs (SPEC B9) *)
      let named = ref [] and called = ref [] in
      if const_tables <> [] || measuring then begin
        let text = Buffer.sub buf before (Buffer.length buf - before) in
        (* (a line marked ;@far names a table only to copy it out of its
           bank: zt_bank_copy) *)
        let text = String.concat "\n" (List.filter (fun l -> let k = String.length l in not (k >= 5 && (let rec f i = i + 5 <= k && (String.sub l i 5 = ";@far" || f (i + 1)) in f 0))) (String.split_on_char '\n' text)) in
        let n = String.length text in
        let is_id c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' in
        let i = ref 0 in
        while !i < n do
          if is_id text.[!i] && (!i = 0 || not (is_id text.[!i - 1])) then begin
            let j = ref !i in
            while !j < n && is_id text.[!j] do incr j done;
            let w = String.sub text !i (!j - !i) in
            if measuring then (match Hashtbl.find_opt proc_banks w with
                | Some b -> called := (b, w) :: !called
                | None ->
                  (* a scroller's runtime routine, in the scroller's bank *)
                  let rt pre = String.starts_with ~prefix:pre w in
                  let quiet = List.exists (fun x -> String.ends_with ~suffix:x w) [ "_vblank"; "_split"; "_off"; "_vars" ] in
                  if g.sbank_b > 0 && rt "zhb_" && not quiet then called := (g.sbank_b, w) :: !called
                  else if g.sbank > 0 && (rt "zh_" || rt "zs_" || rt "zsx_" || w = "zw_tiles" || w = "zw_rows") && not quiet then
                    called := (g.sbank, w) :: !called);
            (match List.assoc_opt w const_tables with
             | Some tb when measuring -> if not (List.mem tb !named) then named := tb :: !named
             | Some tb when tb <> p.pbank ->
               fail "%s (%s) reads the table %s of bank %d from %s" p.pname
                 (if p.pline > 0 then Syntax.where p.pline else "the game")
                 (String.sub text (!i + 2) (!j - !i - 2)) tb
                 (if p.pbank = 0 then "the home" else Printf.sprintf "bank %d" p.pbank)
             | _ -> ());
            i := !j
          end else incr i
        done
      end;
      if measuring then begin
        Check.auto_refs := (p.pbank, p.plabel, !named, !called, irq) :: !Check.auto_refs
      end;
      if p.pbank > 0 then begin
        let text = Buffer.sub buf before (Buffer.length buf - before) in
        Buffer.truncate buf before;
        let b = match Hashtbl.find_opt bank_code p.pbank with
          | Some b -> b | None -> let b = Buffer.create 4096 in Hashtbl.replace bank_code p.pbank b; b in
        Buffer.add_string b text
      end) reachable;
  let code_banks = banked_labels <> [] || g.sbank > 0 || g.sbank_b > 0 in
  (* (an isometric world's tables in page 1, with the strings: a MegaROM
     with its pictures in banks and code banks, mynos-4zav.77) *)
  let iso_low = code_banks && not (zx ()) && g.megarom > 0 && g.sbank = 0 && g.extra_rom <> ""
                && (List.mem_assoc "ZI_BANKED" g.equates || List.mem_assoc "ZI_BLKB" g.equates) in
  if code_banks && zx () && (Hashtbl.mem used "zx_ula_shadow" || Hashtbl.mem used "zx_ula_bank") then
    fail "ula.shadow and ula.bank with code banks: both write port 0x7FFD (not yet together)";
  if !audio_bank > 0 && zx () && (Hashtbl.mem used "zx_ula_shadow" || Hashtbl.mem used "zx_ula_bank") then
    fail "ula.shadow and ula.bank with the audio bank (bank auto on the songs): both write port 0x7FFD (not yet together)";
  (* (the large sprites map their banks too: zxfig.asm) *)
  let banking = code_banks || !audio_bank > 0 || g.fig_banks <> [] in
  if g.fig_banks <> [] && g.bank7 then fail "large sprites (figure) with a second screen in bank 7: both want the 16 KB at 0xC000";
  if banking then use "zt_bank_vars";
  if g.stage_roms <> [] then use "zs_stage_vars";
  let hook = g.uses_ticks || g.vblank <> None in
  (match g.line_irq with Some (_, r) -> use r; use "rt_v9938_sync"; use "rt_v9938_vars" | None -> ());
  (* the controls of a controls: block: the routine that reads them *)
  if !custom_input then begin
    let text, joy = Controls.asm ~zx:(zx ()) in
    if joy then use "rt_joy_port";
    Buffer.add_string buf text
  end;
  let code = Buffer.contents buf in
  Buffer.clear buf;
  (* the runtime *)
  (* the 128K with a world: its rooms drawn on the screen not shown (bank 7
     always at 0xC000), then shown (LIBRARY D12) *)
  (* a world (its rooms) or a scroller (LIBRARY L5): the scroller redraws
     its view on the screen shown, without the second screen *)
  let world = List.mem_assoc "ZW_TAKEN" g.equates and scroll = List.mem_assoc "ZS_ROWS" g.equates in
  let shadow = !target = "zx128" && world && !shadow_ok in
  (* the 128K's vertical scroller: its next view on the hidden screen
     (bank 7 at 0xC000, the program under it; else one screen) *)
  let scroll2 = !target = "zx128" && scroll && !shadow_ok in
  let scroll2 = scroll2 && not code_banks in
  if g.bank7 && code_banks then fail "code banks with ula.draw_to or a Canvas of 2 pages: both want the 16 KB at 0xC000";
  if shadow && code_banks then fail "code banks and a world on the 128K: the world keeps bank 7 at 0xC000 (put the banked procedures in a game without a world)";
  let lib = if zx () then library (String.uppercase_ascii !target)
        ([ "ZX" ] @ (if List.mem_assoc "ZW_AFTER" g.equates then [ "WAFTER" ] else []) @ (if g.extra_rom <> "" || Hashtbl.mem used "zt_tiles_load" then [ "TILES" ] else []) @ (if g.clash then [ "CLASH" ] else []) @ (if List.mem_assoc "ZI_BANKED" g.equates then [ "ZIBANKS" ] else []) @ (if List.mem_assoc "ZI_SH4" g.equates then [ "ZISH4" ] else []) @ (if List.mem_assoc "ZI_COMP" g.equates then [ "ZICOMP" ] else []) @ (if List.mem_assoc "ZI_FACE" g.equates then [ "ZIFACE" ] else []) @ (if List.mem_assoc "ZI_BLKB" g.equates then [ "ZIBLK" ] else []) @ (if List.mem_assoc "ZI_ONCE" g.equates then [ "ZIONCE" ] else []) @ (if List.mem_assoc "ZI_FLIP" g.equates then [ "ZIFLIP" ] else []) @ (if List.mem_assoc "ZI_DARK" g.equates then [ "ZIDARK" ] else []) @ (if g.fig_rom <> "" && List.mem_assoc "ZI_X" g.equates then [ "ZFIBUF" ] else []) @ (if List.mem_assoc "ZT_SNDATT" g.equates then [ "SNDATT" ] else []) @ (if List.mem_assoc "ZT_SFXREP" g.equates then [ "SFXREP" ] else []) @ (if List.mem_assoc "ZT_SFXMIX" g.equates then [ "SFXMIX" ] else []) @ tone_flags g @ (if List.mem_assoc "ZI_RBUF" g.equates then [ "ZIRBUF" ] else []) @ (if g.fig_rom <> "" && (let k = "ZF_TILES equ" in let n = String.length k in let rec has i = i + n <= String.length g.fig_rom && (String.sub g.fig_rom i n = k || has (i + 1)) in has 0) then [ "ZFTILES" ] else []) @ (if g.fig_rom <> "" && (let k = "ZF_TURN equ" in let n = String.length k in let rec has i = i + n <= String.length g.fig_rom && (String.sub g.fig_rom i n = k || has (i + 1)) in has 0) then [ "ZFTURN" ] else []) @ (if g.fig_rom <> "" && (let k = "ZF_CLIP equ" in let n = String.length k in let rec has i = i + n <= String.length g.fig_rom && (String.sub g.fig_rom i n = k || has (i + 1)) in has 0) then [ "ZFCLIP" ] else []) @ (if g.fig_rom <> "" && (let k = "ZF_RUNS equ" in let n = String.length k in let rec has i = i + n <= String.length g.fig_rom && (String.sub g.fig_rom i n = k || has (i + 1)) in has 0) then [ "ZFRUNS" ] else [])
         @ (if shadow then [ "SHADOW" ] else []) @ (if scroll then [ "SCROLL" ] else [])
         @ (if scroll2 then [ "SCROLL2" ] else [])
         @ (if List.mem ("ZS_ROAD", 1) g.equates then [ "CROAD" ] else [])
         (* the sprites that did not change kept (not with a world or a
            scroller: they draw the screen with routines of their own) *)
         @ (if world || scroll then [] else [ "KEEP" ]))
    else library (String.uppercase_ascii !target)
        ((if List.mem_assoc "ZSX_SMOOTH" g.equates then [ "SMOOTH" ] else [])
         @ iso_flags g
         (* game … cells: msxcell.asm's (the isometric rooms' colours
            through its table) *)
         @ (if g.cells then [ "ZCELLS" ] else [])
         (* (and large sprites: the cells drawn in their backdrop while it
            is the screen, msxcell.asm) *)
         @ (if g.cells && g.fig_rom <> "" then [ "CELLFIG" ] else [])
         @ (if List.exists (fun l -> String.starts_with ~prefix:"ZF_CLIP equ" l) (String.split_on_char '\n' g.fig_rom) then [ "ZFCLIP" ] else [])
         @ (if !Check.figs <> [] && !Check.fig_tiles then [ "FIGTEXT" ] else [])
         @ (if g.scc then [ "SCC" ] else [])
         @ (if List.mem_assoc "ZSX_FAR" g.equates then [ "FAR" ] else [])
         @ (if List.mem_assoc "ZS_ONEBANK" g.equates then [ "ONEBANK" ] else [])
         @ (if List.mem_assoc "ZW_AFTER" g.equates then [ "WAFTER" ] else [])
         (* screen 8: its sprite tables and mode changes (SC78), the
            multi-mode text (SC678); text on a bitmap page (TBX) *)
         @ (if g.sc8 then [ "SC78"; "SC678" ] else [])
         (* a road: the hardware scroller's rows made by a proc, a RAM ring *)
         @ (if List.mem ("ZH_ROAD", 1) g.equates || List.mem ("ZHB_ROAD", 1) g.equates then [ "ROAD" ] else [])
         @ (if List.mem ("ZS_ROAD", 1) g.equates then [ "CROAD" ] else [])
         @ (if g.tbtext then [ "TBX" ] @ (if g.sc8 then [] else [ "SC678" ]) else [])
         (* the effects' and songs' volumes, an effect repeated, tone and
            noise mixed: the AY's players are the PSG's (mynos-4zav.77) *)
         @ List.filter_map (fun (e, f) -> if List.mem_assoc e g.equates then Some f else None)
             [ "ZT_SNDATT", "SNDATT"; "ZT_SFXREP", "SFXREP"; "ZT_SFXMIX", "SFXMIX" ]
         @ tone_flags g) in
  (* a second Scroller hardware: a renamed copy of the scroller's routines
     (zh_ names become zhb_), and the line interrupt trying both splits *)
  if g.scroll_b then begin
    let own n = String.starts_with ~prefix:"zh_" n in
    Hashtbl.iter (fun n r -> if own n then
                     Hashtbl.replace lib (Check.rename_b n)
                       { rname = Check.rename_b r.rname; text = Check.rename_b r.text;
                         deps = List.map Check.rename_b r.deps;
                         ram = List.map (fun (a, b, c) -> Check.rename_b a, b, c) r.ram;
                         provides = List.map Check.rename_b r.provides })
      (Hashtbl.copy lib);
  end;
  (* the line interrupt with more than one split (scrollers, a scrolling
     bitmap world): each in turn, a no-op but the one armed *)
  (match g.zt_splits with
   | [] -> ()
   | l ->
     let rec body = function
       | [ last ] -> Printf.sprintf "    jp %s\n" last
       | x :: r -> Printf.sprintf "    call %s\n" x ^ body r
       | [] -> "    ret\n" in
     Hashtbl.replace lib "zt_splits" { rname = "zt_splits"; text = "zt_splits:\n" ^ body l; deps = l; ram = []; provides = [] });
  let routines = resolve lib (Hashtbl.fold (fun k () acc -> k :: acc) used []) in
  (* the MSX with large sprites and an isometric world (Knossos's duel and
     labyrinth, never on the screen together, mynos-4zav.77): the world's
     compositor's buffers in the figures' backdrop (zf_area, 6655 bytes:
     zi_buf, then zi_cbuf), each the other's scratch; 2352 bytes kept *)
  let has_ram n = List.exists (fun r -> List.exists (fun (m, _, _) -> m = n) r.ram) routines in
  let overlay = not (zx ()) && has_ram "zf_area" && has_ram "zi_buf" in
  (* the RAM: values first (copied from the ROM at boot), zeros after *)
  let init_items = ref [] and zero_items = ref [] in
  let add_init label sz bytes = init_items := (label, sz, bytes) :: !init_items in
  let add_zero label sz = zero_items := (label, sz) :: !zero_items in
  let raw_bytes t v =
    let r = Check.raw_of 0 t v in
    if size t = 1 then [ r land 0xFF ] else [ r land 0xFF; (r lsr 8) land 0xFF ] in
  List.iter (fun s ->
      match s.init, s.sty with
      | _ when Hashtbl.mem columns s.label -> ()
      | _ when overlay && s.label = "zi_cbuf" -> ()
      | Some (VList l), Arr (et, _) -> add_init s.label (size s.sty) (List.concat_map (raw_bytes et) l)
      | Some v, t -> add_init s.label (size t) (raw_bytes t v)
      | None, t -> add_zero s.label (size t)) g.globals;
  List.iter (fun (l, bytes) -> add_init l (List.length bytes) bytes) (List.rev !asm_ram);
  (* (ZT_ASMRAM=1: what the assembly's moved to RAM, the MSX's) *)
  if Sys.getenv_opt "ZT_ASMRAM" <> None then
    List.iter (fun (l, bytes) -> Printf.eprintf "asm ram: %s %d\n" l (List.length bytes)) (List.rev !asm_ram);
  if hook then add_zero "sys_frame" 2;
  if !Lib.tick > 1 || g.masked then add_zero "zt_tick0" 2;
  if !custom_input then (add_zero "zt_in_cur" (Controls.bytes ()); add_zero "zt_in_prev" (Controls.bytes ()));
  let rt_ram = Hashtbl.create 16 in
  List.iter (fun r -> List.iter (fun (n, sz, init) ->
      if overlay && n = "zi_buf" then ()
      else if not (Hashtbl.mem rt_ram n) then begin
        Hashtbl.add rt_ram n ();
        match init with
        | Some v ->
          (* port 0x7FFD's copy: bank 7 at 0xC000 when the boot put it there *)
          let v = if n = "rv_7ffd" && g.bank7 then 0x17 else v in
          add_init n sz (List.init sz (fun i -> (v lsr (8 * i)) land 0xFF))
        | None -> add_zero n sz
      end) r.ram) routines;
  let equs = Buffer.create 1024 in
  if overlay then Printf.bprintf equs "zi_buf equ zf_area\nzi_cbuf equ zf_area + ZI_BUF\n";
  Hashtbl.iter (fun l a -> Printf.bprintf equs "%s equ 0x%04X\n" l a) columns;
  List.iter (fun (l, v) -> Printf.bprintf equs "%s equ %d\n" l v) g.equates;
  (* each scene's number in zt_scene, named (no bytes: a test reads the
     scene shown, run_zx's PEEKS) *)
  List.iter (fun (x : Check.scene_info) -> Printf.bprintf equs "zt_scene_%s equ %d\n" x.sc_name (x.sc_index + 1)) !Check.scenes;
  let ram_base = columns_end in
  let addr = ref ram_base in
  let init_bytes = ref [] in
  List.iter (fun (l, sz, bytes) ->
      Printf.bprintf equs "%s equ 0x%04X\n" l !addr; addr := !addr + sz;
      init_bytes := List.rev_append bytes !init_bytes) (List.rev !init_items);
  let zero_start = !addr in
  List.iter (fun (l, sz) -> Printf.bprintf equs "%s equ 0x%04X\n" l !addr; addr := !addr + sz) (List.rev !zero_items);
  let zero_end = !addr in
  (* the frames (SPEC §A6): a procedure's starts after its callers' ends,
     so procedures never active together share the RAM; the interrupt's
     world after the main world's whole *)
  let frame_size (p : proc) = List.fold_left (fun n s -> n + size s.sty) 0 (p.params @ p.locals) in
  let starts : (string, int) Hashtbl.t = Hashtbl.create 32 in
  let callers n = List.filter (fun (p : proc) -> List.mem n p.calls) reachable in
  let rec start (p : proc) base =
    match Hashtbl.find_opt starts p.pname with
    | Some s -> s
    | None ->
      let s = List.fold_left (fun m (c : proc) ->
          if Hashtbl.mem irq_world c.pname <> Hashtbl.mem irq_world p.pname then m
          else max m (start c base + frame_size c)) base (callers p.pname) in
      Hashtbl.replace starts p.pname s; s in
  let main_world = List.filter (fun (p : proc) -> not (Hashtbl.mem irq_world p.pname)) reachable in
  let irq_procs = List.filter (fun (p : proc) -> Hashtbl.mem irq_world p.pname) reachable in
  List.iter (fun p -> ignore (start p !addr)) main_world;
  let main_end = List.fold_left (fun m p -> max m (Hashtbl.find starts p.pname + frame_size p)) !addr main_world in
  List.iter (fun p -> ignore (start p main_end)) irq_procs;
  let frames_end = List.fold_left (fun m p -> max m (Hashtbl.find starts p.pname + frame_size p)) main_end irq_procs in
  List.iter (fun (p : proc) ->
      let a = ref (Hashtbl.find starts p.pname) in
      List.iter (fun s -> Printf.bprintf equs "%s equ 0x%04X\n" s.label !a; a := !a + size s.sty) (p.params @ p.locals))
    reachable;
  addr := frames_end;
  let ram_end = !addr in
  let stack = if zx () then 0x5C00 else 0xF380 in
  (* (the RAM full: its largest parts named, as the ROM's) *)
  let largest () =
    let parts = List.map (fun (l, sz, _) -> l, sz) !init_items @ !zero_items @ [ "(the procedures' frames)", ram_end - zero_end ] in
    let parts = List.sort (fun (_, a) (_, b) -> Stdlib.compare b a) parts in
    String.concat ", " (List.map (fun (l, sz) -> Printf.sprintf "%s %d" l sz) (List.filteri (fun i _ -> i < 10) parts)) in
  if zx () then begin
    if ram_end > 0x7700 then fail "the RAM is full: %d bytes from 0x5C00, 0x7700 at most (the glyph pages')" (ram_end - 0x5C00)
  end else
  if !cells && ram_end > 0xE900 then fail "the RAM is full: %d bytes from 0x%04X, 0xE900 at most (the cells' glyph pages, msxcell.asm); the largest: %s" (ram_end - ram_base) ram_base (largest ())
  else if ram_end > stack - 256 then fail "the RAM is full: %d bytes from 0x%04X, the stack needs 0x%04X; the largest: %s" (ram_end - ram_base) ram_base (stack - 256) (largest ());
  let init_bytes = List.rev !init_bytes in
  (* the assembly *)
  let out = Buffer.create 65536 in
  let pr fmt = Printf.bprintf out fmt in
  pr "; %s: Zeta, for %s\n" g.title (if zx () then "the ZX Spectrum" else String.uppercase_ascii !target);
  Buffer.add_string out (read (Filename.concat (find_runtime ()) (if zx () then "zx.inc" else "bios.inc")));
  pr "\n";
  Buffer.add_buffer out equs;
  (* the fixed sprites (msxdsl's): the hidden y, the highest slot shown + 1,
     the flush's loop that ends at a y of 208 *)
  (* sprites masked: the beam's times, in units of 8 T-states (a 48K's
     line 224, its picture's first at line 64; a 128K's 228, 63), the
     flush's clock at its start (the interrupt, the wait, the input) *)
  if g.masked then begin
    let lt, l0 = if !target = "zx128" then 228, 63 else 224, 64 in
    pr "ZBM_S0 equ %d\nZBM_RU equ %d\nZBM_T0 equ %d\nZBM_MARGIN equ %d\n" (l0 * lt / 8) lt 145 125
  end;
  if g.fixed_top > 0 then begin
    pr "SPR_HIDE equ 213\n";
    if !target = "msx2" then pr "SPR_TOP equ %d\nSPR_FLUSH_LOOP equ rt_sprites_flush2.l\n" g.fixed_top
  end;
  let ram0 = ram_page lsl 8 in
  if zx () then begin
    (* a snapshot's code from 0x8000; IM2 through a table at 0xFE00 (257
       bytes 0xFD) to a jump at 0xFDFD: the ROM's IM1 handler would write
       its system variables, where the RAM is *)
    pr "\n    org 0x8000\nrt_boot:\n    di\n    ld sp,0x%04X\n" stack;
    (* bank 7 at 0xC000 from the boot: a world's second screen, or the
       game's own (ula.draw_to, a Canvas of 2 pages); IM2's table below
       goes there *)
    if shadow || scroll2 || g.bank7 then pr "    ld a,0x17\n    ld bc,0x7FFD\n    out (c),a\n";
    pr "    ld hl,0xFE00\n    ld de,0xFE01\n    ld bc,256\n    ld (hl),0xFD\n    ldir\n";
    pr "    ld a,0xC3\n    ld (0xFDFD),a\n    ld hl,rt_isr\n    ld (0xFDFE),hl\n    ld a,0xFE\n    ld i,a\n    im 2\n"
  end else
  pr "\n    org 0x4000\nrom_header:\n    db \"AB\"\n    dw rt_boot\n    dw 0,0,0\n    ds 6,0\nrt_boot:\n    di\n    ld sp,0x%04X\n" stack;
  if g.rom_size > 0x4000 && not (zx ()) then
    pr "    ; page 2 (0x8000-0xBFFF) from the cartridge's slot\n    call RSLREG\n    rrca\n    rrca\n    and 3\n    ld c,a\n    ld b,0\n    ld hl,EXPTBL\n    add hl,bc\n    ld a,(hl)\n    and 0x80\n    or c\n    ld c,a\n    inc hl\n    inc hl\n    inc hl\n    inc hl\n    ld a,(hl)\n    and 0x0C\n    or c\n    ld h,0x80\n    call ENASLT\n    di\n";
  (* a MegaROM's bank in page 2, A = Zeta's 16 KB bank (A lost): ASCII16's
     one write; Konami SCC's 8 KB banks 2A at 0x8000, 2A + 1 at 0xA000 *)
  let p2 = if g.scc then "    add a,a\n    ld (0x9000),a\n    inc a\n    ld (0xB000),a\n" else "    ld (0x77FF),a\n" in
  (* an ASCII16 MegaROM: bank 1 in page 2 (the home's second half); the
     SCC's are there from the start, written again (a mapper told by its writes) *)
  if g.megarom > 0 then pr "    ld a,1\n%s" p2;
  if columns_end > ram0 then
    pr "    ld hl,0x%04X\n    ld de,0x%04X\n    ld bc,%d\n    ld (hl),0\n    ldir\n" ram0 (ram0 + 1) (columns_end - ram0 - 1);
  if init_bytes <> [] then pr "    ld hl,ram_init_data\n    ld de,0x%04X\n    ld bc,%d\n    ldir\n" ram_base (List.length init_bytes);
  (* the 128K: bank 0 at 0xC000 from the boot (rv_bank's 1 is the MSX's) *)
  if zx () && banking then pr (if !keep7 then "    ld a,7\n    ld (rv_bank),a\n" else "    xor a\n    ld (rv_bank),a\n");
  let zsize = ram_end - zero_start in
  if zsize = 1 then pr "    xor a\n    ld (0x%04X),a\n" zero_start
  else if zsize > 1 then pr "    ld hl,0x%04X\n    ld de,0x%04X\n    ld bc,%d\n    ld (hl),0\n    ldir\n" zero_start (zero_start + 1) (zsize - 1);
  (* the fixed sprites' shadow SAT (after the zeros): every one hidden *)
  if g.fixed_top > 0 then pr "    ld hl,rv_sat\n    ld b,32\n    ld de,4\n.zsat:\n    ld (hl),SPR_HIDE\n    add hl,de\n    djnz .zsat\n";
  if Hashtbl.mem rt_ram "rv_txtpos" && not (zx ()) then pr "    ld hl,(NAMBAS)\n    ld (rv_txtpos),hl\n";
  (* stages: the first's bank *)
  if g.stage_roms <> [] then pr "    ld a,%d\n    ld (rv_sbank),a\n" g.sbank;
  if g.uses_dl then pr "    call rt_dl_reset\n";
  if List.exists (fun r -> r.rname = "zx_glinit") routines then pr "    call zx_glinit\n";
  if List.exists (fun r -> r.rname = "zc_glinit") routines then pr "    call zc_glinit\n";
  (* the line interrupt (msxdsl's @proc(line=N), SPEC §8): on H.KEYI;
     R#19 = N - 2 (FH rises a line after R#19, the BIOS and the hook take
     ~1.4 lines: the routine starts early in line N), IE1 *)
  (match g.line_irq with
   | Some (l, _) when not (zx ()) ->
     pr "    ld a,%d\n    ld (rv_line),a\n    ld a,0x10\n    ld (rv_ie1),a\n    ld a,0xC3\n    ld (H_KEYI),a\n    ld hl,rt_keyi\n    ld (H_KEYI+1),hl\n    call rt_v9938_sync\n" ((l - 2) land 0xFF)
   | _ -> ());
  if hook && not (zx ()) then pr "    ld a,0xC3\n    ld (H_TIMI),a\n    ld hl,rt_isr\n    ld (H_TIMI+1),hl\n";
  pr "    ei\n    call p_main\nrt_exit:\n    halt\n    jr rt_exit\n\n";
  if zx () then begin
    (* the frame interrupt: every register kept (ours, not the ROM's) *)
    pr "; the frame interrupt (IM2): the frame counter, the handler\nrt_isr:\n    push af\n    push bc\n    push de\n    push hl\n    push ix\n    push iy\n    ex af,af'\n    push af\n    exx\n    push bc\n    push de\n    push hl\n";
    if hook then pr "    ld hl,(sys_frame)\n    inc hl\n    ld (sys_frame),hl\n";
    (* code banks: the home's bank 0 at 0xC000 while the handler runs *)
    if banking && not !keep7 then pr "    ld a,(rv_bank)\n    push af\n    xor a\n    ld (rv_bank),a\n    ld a,0x10\n    ld bc,0x7FFD\n    out (c),a\n";
    (match g.vblank with Some v -> pr "    call %s\n" v.plabel | None -> ());
    if banking && not !keep7 then pr "    pop af\n    ld (rv_bank),a\n    or 0x10\n    ld bc,0x7FFD\n    out (c),a\n";
    pr "    pop hl\n    pop de\n    pop bc\n    exx\n    pop af\n    ex af,af'\n    pop iy\n    pop ix\n    pop hl\n    pop de\n    pop bc\n    pop af\n    ei\n    reti\n\n"
  end else
  if hook then begin
    pr "; the frame interrupt (H.TIMI): the frame counter, the handler\nrt_isr:\n    push af\n    ld hl,(sys_frame)\n    inc hl\n    ld (sys_frame),hl\n";
    (* code banks: the home's bank 1 in page 2 while the handler runs *)
    (* (rv_bank too: a wrapper the handler calls maps back what it finds there) *)
    if code_banks || !audio_bank > 0 || g.fig_banks <> [] then pr "    ld a,(rv_bank)\n    push af\n    ld a,1\n    ld (rv_bank),a\n%s" p2;
    (match g.vblank with Some v -> pr "    call %s\n" v.plabel | None -> ());
    if code_banks || !audio_bank > 0 || g.fig_banks <> [] then pr "    pop af\n    ld (rv_bank),a\n%s" p2;
    pr "    pop af\n    ret\n\n"
  end;
  (match g.line_irq with
   | Some (_, r) ->
     (* S#1 read (it clears FH), R#15 back to 0 before the BIOS reads S#0;
        the routine when FH was set *)
     pr "; the line interrupt (H.KEYI)\nrt_keyi:\n    ld a,1\n    out (VDP_CTRL),a\n    ld a,0x8F\n    out (VDP_CTRL),a\n    in a,(VDP_CTRL)\n    ld b,a\n    xor a\n    out (VDP_CTRL),a\n    ld a,0x8F\n    out (VDP_CTRL),a\n    ld a,b\n    rrca\n    ret nc\n%s" (if code_banks || !audio_bank > 0 then Printf.sprintf "    ld a,(rv_bank)\n    push af\n    ld a,1\n    ld (rv_bank),a\n%s    call %s\n    pop af\n    ld (rv_bank),a\n%s    ret\n\n" p2 r p2 else Printf.sprintf "    jp %s\n\n" r)
   | None -> ());
  (* a MegaROM: the routines that map a bank in page 2 (and what they
     call while it is in) stay in page 1, before the code *)
  (* the 128K's audio bank: its tables written there, not here *)
  let in_audio (s : Check.sym) = zx () && !audio_bank > 0 && List.mem s.label g.audio_tables in
  let print_tables () =
    pr "; ---- tables\n";
    List.iter (fun s -> if not (in_audio s) then
        match s.sty with
        | Rom (Str, _) ->
          pr "%s:\n" s.label;
          List.iter (function Check.VStr l -> pr "    dw %s\n" l | _ -> ()) s.rom
        | Rom (et, _) ->
          pr "%s:\n" s.label;
          let vals = List.map (Check.raw_of 0 et) s.rom in
          let rec rows = function
            | [] -> ()
            | l ->
              let row = List.filteri (fun i _ -> i < 16) l and rest = List.filteri (fun i _ -> i >= 16) l in
              if elem_size et = 1 then pr "    db %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFF)) row))
              else pr "    dw %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFFFF)) row));
              rows rest in
          rows vals
        | _ -> ()) g.tables;
  in
  (* the 128K's banks at 0xC000: code's, the audio's *)
  let zx_bank_list bank_texts = List.sort_uniq Stdlib.compare (List.map fst bank_texts @ (if !audio_bank > 0 then [ !audio_bank ] else []) @ List.map fst g.fig_banks) in
  let audio_rts = if !audio_bank > 0 then List.filter audio_family (List.map (fun r -> r.rname) routines) else [] in
  (* stages (Scroller smooth … stages): the scroller's routines in page 1,
     its data in the stage's bank (rv_sbank) mapped in page 2 *)
  let stages = g.stage_roms <> [] in
  let stage_family r =
    stages && (List.exists (fun p -> String.starts_with ~prefix:p r) [ "zs_"; "zsx_" ] || r = "zw_tiles" || r = "zw_rows")
    && not (String.ends_with ~suffix:"_vars" r) in
  (* the 128K's routines that read their caller's bank (a screen's picture
     in it: zx_dzx0): below 0xC000 and called straight, no trampoline (one
     maps bank 0 in page 2 for the home's routines) *)
  (* (and a debug build's log printers: they only write to a port and read
     the home, so a bank's code calls them as they are) *)
  let direct = if zx () then List.filter (fun n -> List.exists (fun r -> r.rname = n) routines)
                   [ "zx_dzx0"; "zx_dzx0_far"; "rt_dbg_str"; "zt_dbg_dec"; "zt_dbg_sdec"; "zt_dbg_nl" ] else [] in
  let pinned = if g.megarom > 0 then [ "zt_img_load_b"; "rt_img_load_di" ]
                                      @ List.filter stage_family (List.map (fun r -> r.rname) routines)
                                      (* the SCC's flush maps the SCC over page 2 *)
                                      @ (if g.scc then [ "rt_scc_flush" ] else [])
                                      @ (if g.sprite_group_banks <> [] then [ "zt_spr_load_b"; "zt_spr_load"; "rt_vcopy" ] else [])
                                      (* the large sprites' (figmsx.asm) *)
                                      @ (if g.fig_banks <> [] then [ "zf_flush" ] else [])
                                      (* game … cells: a picture drawn from its bank (msxcell.asm) *)
                                      @ (if g.cells then [ "zc_pic"; "zc_lines" ] @ (if g.fig_rom <> "" then [ "zc_fig_get" ] else []) else [])
                                      (* an isometric world's pictures in banks: what maps them (isomsx.asm, iso.asm) *)
                                      @ (if List.mem_assoc "ZI_BANKED" g.equates then [ "zi_robjs" ] @ (if List.mem_assoc "ZI_COMP" g.equates then [ "zi_comp" ] else []) else [])
                                      @ (if List.mem_assoc "ZI_BLKB" g.equates then [ "zi_blk" ] else [])
                                      @ audio_rts
    else direct @ audio_rts in
  (* (and what they call: page 2 is the bank they read while they run) *)
  let pinned =
    let rec close acc = function
      | [] -> acc
      | n :: rest when List.mem n acc -> close acc rest
      | n :: rest ->
        let deps = match List.find_opt (fun r -> r.rname = n) routines with Some r -> r.deps | None -> [] in
        close (n :: acc) (deps @ rest) in
    close [] pinned in
  (* the 128K: the players themselves in the audio bank (mapped as they
     run, by their za_ wrappers), and the AY's ports' (theirs alone): the
     home's room kept (mynos-4zav.30) *)
  let in_audio_bank = if !target = "zx128" && !audio_bank > 0 then audio_rts @ [ "zx_ay" ] else [] in
  List.iter (fun r -> if List.mem r.rname pinned && not (List.mem r.rname in_audio_bank) then
                pr ";@@ %s (page 1)\n%s\n" r.rname r.text) routines;
  (* the audio bank: a player called with its bank in page 2 (A kept
     through AF', as the trampolines; rv_bank first, so the interrupt
     maps it back) *)
  if !audio_bank > 0 then
    Hashtbl.iter (fun r () ->
        let map = if !keep7 then "    ld (rv_bank),a\n    push bc\n    ld b,a\n    ld a,(rv_7ffd)\n    and 0xF8\n    or b\n    ld bc,0x7FFD\n    out (c),a\n    pop bc\n"
          else if zx () then "    ld (rv_bank),a\n    or 0x10\n    push bc\n    ld bc,0x7FFD\n    out (c),a\n    pop bc\n"
          else "    ld (rv_bank),a\n" ^ p2 in
        pr "za_%s:\n    ex af,af'\n    ld a,(rv_bank)\n    push af\n    ld a,%d\n%s    ex af,af'\n    call %s\n    ex af,af'\n    pop af\n%s    ex af,af'\n    ret\n" r !audio_bank map r map)
      audio_calls;
  (* code banks: a call (or jp) to a proc of another bank, or from a bank
     to the home, goes through a trampoline in page 1 that maps the
     callee's bank (bank 1 for the home: it may sit in page 2) and maps
     the caller's back after *)
  (* a scroller in bank N (LIBRARY L4): its map and flags (the world data,
     extra_rom) and the runtime's routines that read them there, called
     through trampolines as the banked procs; the interrupt's (zh_vblank,
     zh_split) and the RAM labels stay in the home *)
  let scroll_family r =
    g.sbank > 0
    && (List.exists (fun p -> String.starts_with ~prefix:p r) [ "zs_"; "zsx_"; "zh_" ] || r = "zw_tiles" || r = "zw_rows")
    && not (List.mem r [ "zh_vblank"; "zh_split"; "zh_off" ]) && not (String.ends_with ~suffix:"_vars" r) in
  let scroll_family_b r =
    g.sbank_b > 0 && String.starts_with ~prefix:"zhb_" r
    && not (List.mem r [ "zhb_vblank"; "zhb_split"; "zhb_off" ]) && not (String.ends_with ~suffix:"_vars" r) in
  let banked_labels =
    if g.sbank = 0 then banked_labels
    else begin
      let b = match Hashtbl.find_opt bank_code g.sbank with
        | Some b -> b | None -> let b = Buffer.create 4096 in Hashtbl.replace bank_code g.sbank b; b in
      if not stages then
        List.iter (fun r -> if scroll_family r.rname then Printf.bprintf b ";@@ %s (bank %d)\n%s\n" r.rname g.sbank r.text) routines;
      if g.extra_rom <> "" then Printf.bprintf b "; ---- the scroller's data\n%s" g.extra_rom;
      (* the other stages' data, each in its bank *)
      List.iter (fun (sb, text) ->
          let b = match Hashtbl.find_opt bank_code sb with
            | Some b -> b | None -> let b = Buffer.create 4096 in Hashtbl.replace bank_code sb b; b in
          Printf.bprintf b "; ---- the scroller's stage in bank %d\n%s" sb text) g.stage_roms;
      banked_labels @ List.filter_map (fun r -> if scroll_family r.rname then Some (r.rname, g.sbank) else None) routines
    end in
  let banked_labels =
    if g.sbank_b = 0 then banked_labels
    else begin
      let b = match Hashtbl.find_opt bank_code g.sbank_b with
        | Some b -> b | None -> let b = Buffer.create 4096 in Hashtbl.replace bank_code g.sbank_b b; b in
      List.iter (fun r -> if scroll_family_b r.rname then Printf.bprintf b ";@@ %s (bank %d)\n%s\n" r.rname g.sbank_b r.text) routines;
      if g.extra_rom_b <> "" then Printf.bprintf b "; ---- the second scroller's data\n%s" g.extra_rom_b;
      banked_labels @ List.filter_map (fun r -> if scroll_family_b r.rname then Some (r.rname, g.sbank_b) else None) routines
    end in
  (* a road's row proc, called by its scroller's put_row through an alias
     (zh_rowproc equ p_…): in the scroller's bank, a direct call *)
  let banked_labels = banked_labels
                      @ (if g.sbank > 0 then [ "zh_rowproc", g.sbank ] else [])
                      @ (if g.sbank_b > 0 then [ "zhb_rowproc", g.sbank_b ] else []) in
  let tramps = Hashtbl.create 16 in
  (* the MSX's cells: zc_lines (page 1) called straight from a bank, no
     trampoline (its table in its caller's bank), and the names a game's
     assembly gives it ("txt_lines equ zc_lines", Knossos's) *)
  let msx_direct =
    if zx () || not g.cells then []
    else begin
      let names = ref [ "zc_lines" ] in
      let scan text = List.iter (fun l ->
          match List.filter (( <> ) "") (String.split_on_char ' ' (String.trim l)) with
          | [ n; "equ"; "zc_lines" ] -> names := n :: !names
          | _ -> ()) (String.split_on_char '\n' text) in
      scan code; Hashtbl.iter (fun _ b -> scan (Buffer.contents b)) bank_code;
      !names
    end in
  let rewrite own text =
    if not code_banks then begin
      if List.exists (fun l ->
          let t = String.trim l in
          let t = match String.index_opt t ';' with Some i -> String.sub t 0 i | None -> t in    (* (a comment's ;@scr is no bank) *)
          String.starts_with ~prefix:"call " t && String.contains t '@')
           (String.split_on_char '\n' text) then
        fail "tiles … data N: in a game with banked procedures (bank N on its procs; not yet without)";
      text end
    else
      String.split_on_char '\n' text |> List.map (fun line ->
          let t = String.trim line in
          let op, rest = match String.index_opt t ' ' with
            | Some i -> String.sub t 0 i, String.trim (String.sub t (i + 1) (String.length t - i - 1))
            | None -> t, "" in
          if op <> "call" && op <> "jp" then line
          else begin
            let rest, comment = match String.index_opt rest ';' with
              | Some i -> String.trim (String.sub rest 0 i), " " ^ String.sub rest i (String.length rest - i)
              | None -> rest, "" in
            let cc, target = match String.index_opt rest ',' with
              | Some i -> String.sub rest 0 (i + 1), String.sub rest (i + 1) (String.length rest - i - 1)
              | None -> "", rest in
            (* (the MSX's cells: data N's tables in the home, NAME@N a call
               as any, mynos-4zav.77) *)
            let line, target =
              if !cells && String.contains target '@' then
                let t = String.sub target 0 (String.index target '@') in
                Printf.sprintf "    %s %s%s%s" op cc t comment, t
              else line, target in
            if target = "" || target.[0] = '.' || target.[0] = '(' || target.[0] = '$' || List.mem target direct || List.mem target msx_direct then line
            else if String.contains target '@' then begin
              (* NAME@N (tiles … data N): NAME with data bank N mapped *)
              let i = String.index target '@' in
              let name = String.sub target 0 i and b = int_of_string (String.sub target (i + 1) (String.length target - i - 1)) in
              let tr = Printf.sprintf "tr_%d_%s" b name in
              Hashtbl.replace tramps tr (b, name);
              Printf.sprintf "    %s %s%s%s" op cc tr comment
            end else begin
              let tb = match List.assoc_opt target banked_labels with Some b -> b | None -> 0 in
              let home = if zx () then 0 else 1 in
              let via = if own = 0 then (if tb > 0 then Some tb else None)
                else if tb = own then None
                else Some (if tb > 0 then tb else home) in
              match via with
              | None -> line
              | Some b ->
                let tr = Printf.sprintf "tr_%d_%s" b target in
                Hashtbl.replace tramps tr (b, target);
                Printf.sprintf "    %s %s%s%s" op cc tr comment
            end
          end) |> String.concat "\n" in
  let code = rewrite 0 code in
  let bank_texts = Hashtbl.fold (fun b buf acc -> (b, rewrite b (Buffer.contents buf)) :: acc) bank_code [] in
  (* game … strings 0: the strings the home's code never names (banked
     code prints them through tr_0_: bank 0 mapped) in bank 0, the others
     in page 1 as ever *)
  let strings_home, strings_b0 =
    if !Check.strings_bank0 && zx () && List.mem_assoc Check.zx_bank0 bank_texts then begin
      let named = Hashtbl.create 64 in
      let n = String.length code in
      let i = ref 0 in
      while !i + 4 < n do
        if String.sub code !i 4 = "str_" && (!i = 0 || not (let c = code.[!i - 1] in c = '_' || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))) then begin
          let j = ref (!i + 4) in
          while !j < n && code.[!j] >= '0' && code.[!j] <= '9' do incr j done;
          Hashtbl.replace named (String.sub code !i (!j - !i)) ();
          i := !j
        end else incr i
      done;
      List.partition (fun (l, _) -> Hashtbl.mem named l) g.strings
    end else g.strings, [] in
  (* the tables a bank's whole text names (its procs, the runtime's
     routines and data placed there, their equ): bank auto's measuring
     build keeps them with it; the final build checks they are its own *)
  if const_tables <> [] then
    List.iter (fun (b, text) ->
        let named = ref [] in
        let n = String.length text in
        let is_id c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' in
        let i = ref 0 in
        while !i < n do
          if is_id text.[!i] && (!i = 0 || not (is_id text.[!i - 1])) then begin
            let j = ref !i in
            while !j < n && is_id text.[!j] do incr j done;
            let w = String.sub text !i (!j - !i) in
            (* a definition (w: at a line's start) is not a reference *)
            let defn = (!i = 0 || text.[!i - 1] = '\n') && !j < n && text.[!j] = ':' in
            (match List.assoc_opt w const_tables with
             | Some tb when not defn ->
               if !Check.auto_top > 0 then (if not (List.mem tb !named) then named := tb :: !named)
               else if tb <> b then
                 fail "bank %d's code or data names the table %s of bank %d (a table is read in its own bank)" b
                   (String.sub w 2 (String.length w - 2)) tb
             | _ -> ());
            i := !j
          end else incr i
        done;
        if !named <> [] then Check.auto_refs := (b, Printf.sprintf "bank%d" b, !named, [], false) :: !Check.auto_refs)
      bank_texts;
  if code_banks then begin
    (* the trampolines; the ROM's tables and strings in page 1, seen
       from every bank *)
    let map = if zx () then "    ld (rv_bank),a\n    or 0x10\n    push bc\n    ld bc,0x7FFD\n    out (c),a\n    pop bc\n"
      else "    ld (rv_bank),a\n" ^ p2 in
    (* on the Spectrum, a procedure seldom called (a screen's, the
       labyrinth's, a message's: not every frame of play) goes through
       one shared trampoline, zt_far, from a stub of 6 bytes (its bank, its
       address), not a trampoline of 39 of its own: the hot ones keep
       theirs (the runtime's routines; the updates of the scenes played
       and of the actors, and what those call), zt_far's 80 T more a call
       spent only where no frame waits on it *)
    let hot = Hashtbl.create 32 in
    if zx () then begin
      let byname n = List.find_opt (fun (p : proc) -> p.pname = n) g.procs in
      let mark n = match byname n with
        | Some p ->
          Hashtbl.replace hot p.plabel ();
          List.iter (fun c -> match byname c with Some q -> Hashtbl.replace hot q.plabel () | None -> ()) p.calls
        | None -> () in
      List.iter (fun (x : Check.scene_info) -> if not x.sc_screen then mark (x.sc_name ^ "_update")) !Check.scenes;
      List.iter (fun (a, _) -> mark (a ^ "_update")) !Check.actors
    end;
    let far tr b target = zx () && not (stages && b = g.sbank)
                          && String.length target > 2 && String.sub target 0 2 = "p_" && not (Hashtbl.mem hot target) && tr <> "" in
    let fars = ref 0 and maps = ref 0 in
    Hashtbl.iter (fun tr (b, target) ->
        if far tr b target then begin
          incr fars;
          pr "%s:\n    call zt_far\n    db %d\n    dw %s\n" tr (Check.phys_bank b) target
        end else begin
        (* a stage's routine: the stage's bank, rv_sbank *)
        let load = if stages && b = g.sbank then "ld a,(rv_sbank)" else Printf.sprintf "ld a,%d" (if zx () then Check.phys_bank b else b) in
        (* on the Spectrum the mapping shared (zt_map, zt_mapx: 19 bytes a
           trampoline, not 40; 37 T more a call, Knossos's play some 7
           calls a frame: 0.4% of it) *)
        if zx () then (incr maps; pr "%s:\n    ex af,af'\n    ld a,(rv_bank)\n    push af\n    %s\n    call zt_map\n    ex af,af'\n    call %s\n    ex af,af'\n    pop af\n    jp zt_mapx\n" tr load target)
        else pr "%s:\n    ex af,af'\n    ld a,(rv_bank)\n    push af\n    %s\n%s    ex af,af'\n    call %s\n    ex af,af'\n    pop af\n%s    ex af,af'\n    ret\n" tr load map target map
        end) tramps;
    if !maps > 0 then pr "zt_map:\n%s    ret\nzt_mapx:\n%s    ex af,af'\n    ret\n" map map;
    (* zt_far: the stub's bank mapped, its procedure called (A kept: a
       method's self; BC kept: the caller's), its result (A, HL, the
       flags) back through the bank before *)
    if !fars > 0 then
      pr "zt_far:\n    ex af,af'\n    pop hl\n    ld a,(rv_bank)\n    push af\n    ld a,(hl)\n    inc hl\n    ld e,(hl)\n    inc hl\n    ld d,(hl)\n%s    ex de,hl\n    ex af,af'\n    call .go\n    ex af,af'\n    pop af\n%s    ex af,af'\n    ret\n.go:\n    jp (hl)\n" map map;
    pr "; ---- strings (page 1)\npage1_data:\n";
    List.iter (fun (l, s) -> pr "%s:\n    db %s\n" l (string_db s)) strings_home;
    print_tables ();
    (* an isometric world's tables on a MegaROM with its pictures in
       banks: in page 1 too, zi_robjs, zi_comp and zi_blk reading them with
       a bank in page 2 (mynos-4zav.77) *)
    if iso_low then pr "; ---- the world (page 1: read with a bank in page 2)\n%s" g.extra_rom;
    if zx () then pr "page1_data_end:\n    ASSERT page1_data_end <= 0xC000, \"the tables do not fit under 0xC000 (the banked code reads them there)\"\n"
    else pr "page1_data_end:\n    ASSERT page1_data_end <= 0x8000, \"the tables do not fit in page 1 (the banked code reads them there)\"\n"
  end;
  Buffer.add_string out code;
  if not code_banks then begin
    pr "; ---- strings\n";
    List.iter (fun (l, s) -> pr "%s:\n    db %s\n" l (string_db s)) g.strings
  end;
  (* the MSX2's sprite mode 2: the sheets' colour blocks (a colour id of
     16 up); Zeta's sprites have one colour (ids 0..15): none yet *)
  if !target = "msx2" then begin
    pr "spr2_blocks:\n";
    List.iter (fun b -> pr "    db %s\n" (String.concat "," (List.map string_of_int b))) g.spr2
  end;
  (* sprite groups: each its own patterns, loaded by sprites.load(G) (a
     MegaROM's in their banks) *)
  let group_text gname bytes =
    let b = Buffer.create 4096 in
    Printf.bprintf b "spr_group_%s:\n" gname;
    let rec rows = function
      | [] -> ()
      | l -> let row = List.filteri (fun i _ -> i < 16) l in
        Printf.bprintf b "    db %s\n" (String.concat "," (List.map string_of_int row));
        rows (List.filteri (fun i _ -> i >= 16) l) in
    rows bytes;
    Printf.bprintf b "spr_group_%s_end:\n" gname;
    Buffer.contents b in
  List.iter (fun (gname, bytes) -> if List.mem_assoc gname g.sprite_group_banks then () else
      pr "%s" (group_text gname bytes)) g.sprite_groups;
  if false then List.iter (fun (gname, bytes) ->
      pr "spr_group_%s:\n" gname;
      let rec rows = function
        | [] -> ()
        | l -> let row = List.filteri (fun i _ -> i < 16) l in
          pr "    db %s\n" (String.concat "," (List.map string_of_int row));
          rows (List.filteri (fun i _ -> i >= 16) l) in
      rows bytes;
      pr "spr_group_%s_end:\n" gname) g.sprite_groups;
  if g.sprite_bytes <> [] then begin
    pr "; ---- the sprites' patterns\nspr_patterns:\n";
    let rec rows = function
      | [] -> ()
      | l -> let row = List.filteri (fun i _ -> i < 16) l in
        pr "    db %s\n" (String.concat "," (List.map string_of_int row));
        rows (List.filteri (fun i _ -> i >= 16) l) in
    (* (the Spectrum draws from spr_zx below: the patterns themselves are
       not needed in its memory) *)
    if not (zx ()) then rows g.sprite_bytes;
    pr "spr_patterns_end:\n";
    if zx () && g.masked then begin
      (* sprites masked (zxbeam.asm): each frame's mask, the image with its
         holes filled (what the frame's edges do not reach through its
         paper) grown by a pixel all round; its box; at the 4 even shifts
         the pairs (mask, image) of the bytes the mask touches, row by row,
         a row left to right, the next right to left *)
      let b = Array.of_list g.sprite_bytes in
      let nf = Array.length b / 32 in
      let img f = Array.init 16 (fun r -> (b.(f * 32 + r) lsl 8) lor b.(f * 32 + 16 + r)) in
      let mask_of im =
        let out = Array.make_matrix 16 16 false in
        let ink y x = im.(y) land (0x8000 lsr x) <> 0 in
        let rec fill y x =
          if y >= 0 && y < 16 && x >= 0 && x < 16 && not out.(y).(x) && not (ink y x) then begin
            out.(y).(x) <- true; fill (y - 1) x; fill (y + 1) x; fill y (x - 1); fill y (x + 1) end in
        for k = 0 to 15 do fill 0 k; fill 15 k; fill k 0; fill k 15 done;
        let sil = Array.init 16 (fun y -> List.fold_left (fun m x -> if out.(y).(x) then m else m lor (0x8000 lsr x)) 0 (List.init 16 Fun.id)) in
        Array.init 16 (fun y ->
            List.fold_left (fun m dy ->
                let yy = y + dy in
                if yy < 0 || yy > 15 then m else m lor sil.(yy) lor ((sil.(yy) lsl 1) land 0xFFFF) lor (sil.(yy) lsr 1)) 0 [ -1; 0; 1 ]) in
      let boxes = Array.init nf (fun f ->
          let im = img f in
          let m = mask_of im in
          let used = List.filter (fun r -> m.(r) <> 0) (List.init 16 Fun.id) in
          match used with
          | [] -> None
          | r0 :: _ ->
            let r1 = List.fold_left max r0 used in
            let cm = List.fold_left (fun a r -> a lor m.(r)) 0 used in
            let cols = List.filter (fun c -> cm land (0x8000 lsr c) <> 0) (List.init 16 Fun.id) in
            Some (im, m, r0, r1, List.hd cols, List.fold_left max 0 cols)) in
      pr "spr_zm:\n";
      let offs = Array.make_matrix nf 4 0 and at = ref 0 in
      Array.iteri (fun f bx ->
          match bx with
          | None -> ()
          | Some (im, m, r0, r1, p0, p1) ->
            for sl = 0 to 3 do
              let sh = 2 * sl in
              let c0 = (p0 + sh) / 8 and c1 = (p1 + sh) / 8 in
              offs.(f).(sl) <- !at;
              let bytes = List.concat (List.init (r1 - r0 + 1) (fun k ->
                  let r = r0 + k in
                  let vi = (im.(r) lsl 8) lsr sh and vm = (m.(r) lsl 8) lsr sh in
                  let byte v c = (v lsr (8 * (2 - c))) land 255 in
                  let cs = List.init (c1 - c0 + 1) (fun j -> c0 + j) in
                  let cs = if k land 1 = 1 then List.rev cs else cs in
                  List.concat_map (fun c -> [ 255 - byte vm c; byte vi c ]) cs)) in
              at := !at + List.length bytes;
              rows bytes
            done) boxes;
      (* each frame's 4 shifts, 8 bytes each: the pairs, the first byte,
         the bytes, the box's first row, its rows - 1 (255: empty), the
         drawing's cost and the erase's in its first character row (units
         of 16 T-states, measured with tmp/zx/calls.ml: the flush's clock,
         zxbeam.asm) *)
      let dcost n l = (330 + 640 + l * (37 * n + 35) + 8) / 16
      and ecost n l = (22 * n * l + 640 + 280 + 100 * n + 8) / 16 in
      pr "spr_zm_desc:\n";
      Array.iteri (fun f bx ->
          match bx with
          | None -> for _ = 0 to 3 do pr "    dw spr_zm\n    db 0,1,0,255,0,0\n" done
          | Some (_, _, r0, r1, p0, p1) ->
            for sl = 0 to 3 do
              let sh = 2 * sl in
              let c0 = (p0 + sh) / 8 and c1 = (p1 + sh) / 8 in
              let n = c1 - c0 + 1 and l = r1 - r0 + 1 in
              pr "    dw spr_zm + %d\n    db %d,%d,%d,%d,%d,%d\n" offs.(f).(sl) c0 n r0 (r1 - r0) (dcost n l) (ecost n l)
            done) boxes
    end else
    if zx () then begin
      (* the Spectrum's sprites, pre-shifted (SPEC §B2): each 16 x 16 frame
         (four patterns, the left column's 16 bytes then the right's) shifted
         right 0 to 7 pixels, 16 rows of 3 bytes each: 384 bytes a frame *)
      let b = Array.of_list g.sprite_bytes in
      pr "spr_zx:\n";
      let shifts = if !half_shifts then [ 0; 2; 4; 6 ] else [ 0; 1; 2; 3; 4; 5; 6; 7 ] in
      let per = List.length shifts * 48 in
      (* shift sh's data: its own, or (4 positions) the even one's *)
      let slot sh = if !half_shifts then sh / 2 else sh in
      let data_sh sh = if !half_shifts then sh land 6 else sh in
      for f = 0 to Array.length b / 32 - 1 do
        List.iter (fun sh ->
          rows (List.concat (List.init 16 (fun r ->
              let v = ((b.(f * 32 + r) lsl 16) lor (b.(f * 32 + 16 + r) lsl 8)) lsr sh in
              [ (v lsr 16) land 255; (v lsr 8) land 255; v land 255 ])))) shifts
      done;
      (* each frame's box: its first row, rows - 1, first pixel column,
         width - 1 (an empty frame: 0, 255, 0, 0), so that the drawing, the
         erase and the clash cover its pixels only *)
      pr "spr_zx_box:\n";
      for f = 0 to Array.length b / 32 - 1 do
        let row r = (b.(f * 32 + r) lsl 8) lor b.(f * 32 + 16 + r) in
        let used = List.filter (fun r -> row r <> 0) (List.init 16 Fun.id) in
        match used with
        | [] -> pr "    db 0,255,0,0\n"
        | r0 :: _ ->
          let r1 = List.fold_left max r0 used in
          let m = List.fold_left (fun m r -> m lor row r) 0 used in
          let cols = List.filter (fun c -> m land (0x8000 lsr c) <> 0) (List.init 16 Fun.id) in
          let p0 = List.hd cols and p1 = List.fold_left max 0 cols in
          pr "    db %d,%d,%d,%d\n" r0 (r1 - r0) p0 (p1 - p0)
      done;
      (* each frame's shifts: the box's first row's bytes that its pixels
         touch: where they are (dw), the first (0-2), how many (1-3) *)
      pr "spr_zx_desc:\n";
      for f = 0 to Array.length b / 32 - 1 do
        let row r = (b.(f * 32 + r) lsl 8) lor b.(f * 32 + 16 + r) in
        let used = List.filter (fun r -> row r <> 0) (List.init 16 Fun.id) in
        let m = List.fold_left (fun m r -> m lor row r) 0 used in
        let cols = List.filter (fun c -> m land (0x8000 lsr c) <> 0) (List.init 16 Fun.id) in
        for sh = 0 to 7 do
          let ds = data_sh sh in
          match used, cols with
          | r0 :: _, p0 :: _ ->
            let p1 = List.fold_left max 0 cols in
            let c0 = (p0 + ds) / 8 and c1 = (p1 + ds) / 8 in
            pr "    dw spr_zx + %d\n    db %d,%d\n" (f * per + slot ds * 48 + r0 * 3 + c0) c0 (c1 - c0 + 1)
          | _ -> pr "    dw spr_zx\n    db 0,1\n"
        done
      done
    end
  end;
  if not code_banks then print_tables ();
  if g.extra_rom <> "" && g.sbank = 0 && not iso_low then pr "; ---- the world\n%s" g.extra_rom;
  if (List.mem_assoc "ZI_BANKED" g.equates || List.mem_assoc "ZI_BLKB" g.equates) && not (zx ()) && g.megarom > 0 then
    pr "    ASSERT zi_rooms_addr < 0x8000, \"an isometric world's tables in page 1 (its pictures' banks are mapped in page 2): code banks for the rest\"\n";
  if g.extra_rom_b <> "" && g.sbank_b = 0 then pr "; ---- the second scroller\n%s" g.extra_rom_b;
  if g.fig_rom <> "" then pr "; ---- the large sprites' frames (zxfig.asm)\n%s" g.fig_rom;
  pr "; ---- runtime\n";
  (* the home's routines: their calls into a banked scroller's through
     trampolines *)
  List.iter (fun r -> if not (List.mem r.rname pinned) && (stages || not (scroll_family r.rname)) && not (scroll_family_b r.rname) then
                pr ";@@ %s\n%s\n" r.rname (if g.sbank > 0 || g.sbank_b > 0 then rewrite 0 r.text else r.text)) routines;
  if List.exists (fun r -> r.rname = "zx_flip") routines then
    pr "zx_scr_tab:\n%s    dw 0\n" (String.concat "" (List.map (fun e -> "    dw " ^ e ^ "\n") (scr_table routines)));
  if init_bytes <> [] then begin
    pr "ram_init_data:\n";
    let rec rows = function
      | [] -> ()
      | l -> let row = List.filteri (fun i _ -> i < 16) l in
        pr "    db %s\n" (String.concat "," (List.map string_of_int row));
        rows (List.filteri (fun i _ -> i >= 16) l) in
    rows init_bytes
  end;
  (* the 128K's data banks (const … bank N with bank 7 kept: no code
     banks): each at 0xC000, its tables, copied out by zt_bank_copy *)
  let data_banks () =
    (* far_LABEL: a data bank's table named by the home only to copy it
       out (zt_bank_copy), outside the check of the tables a bank reads *)
    List.iter (fun (_, (s : Check.sym)) -> pr "far_%s equ %s\n" s.label s.label) g.banked;
    List.iter (fun b ->
        pr "; ---- bank %d (data)\n    org 0xC000\n" b;
        List.iter (fun (b', (s : Check.sym)) ->
            if b' = b then begin
              pr "%s:\n" s.label;
              let et = match s.sty with Rom (et, _) -> et | t -> t in
              let rec rows = function
                | [] -> ()
                | l -> let row = List.filteri (fun i _ -> i < 16) l and rest = List.filteri (fun i _ -> i >= 16) l in
                  if elem_size et = 2 then pr "    dw %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFFFF)) row))
                  else pr "    db %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFF)) row));
                  rows rest in
              rows (List.map (Check.raw_of 0 et) s.rom)
            end) g.banked;
        if b = !audio_bank then
          List.iter (fun r -> if List.mem r.rname in_audio_bank then pr ";@@ %s (the audio bank)\n%s\n" r.rname r.text) routines;
        if b = !audio_bank then
          List.iter (fun (s : Check.sym) ->
              if in_audio s then begin
                pr "%s:\n" s.label;
                let et = match s.sty with Rom (et, _) -> et | t -> t in
                let rec rows = function
                  | [] -> ()
                  | l -> let row = List.filteri (fun i _ -> i < 16) l and rest = List.filteri (fun i _ -> i >= 16) l in
                    if elem_size et = 2 then pr "    dw %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFFFF)) row))
                    else pr "    db %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFF)) row));
                    rows rest in
                rows (List.map (Check.raw_of 0 et) s.rom)
              end) g.tables;
        pr "bank%d_end:\n    ASSERT bank%d_end <= 0xFDFD, \"bank %d is full\"\n    ds 0xFDFD - $, 0\n    jp rt_isr\n    ds 257, 0xFD\n    ds 0x10000 - $, 0\n" b b b)
      (List.sort_uniq Stdlib.compare (List.map fst g.banked @ (if !audio_bank > 0 then [ !audio_bank ] else []))) in
  if shadow || scroll2 then (pr "rom_end:\n    ASSERT rom_end <= 0xC000, \"%s (bank 7, the second screen, is there)\"\n" shadow_full; if zx () then data_banks ())
  else if g.bank7 then (pr "rom_end:\n    ASSERT rom_end <= 0xC000, \"the program must end under 0xC000 (bank 7, the second screen, is there)\"\n"; data_banks ())
  else if zx () then begin
    if !Check.ula_bank_used then
      pr "rom_end:\n    ASSERT rom_end <= 0xC000, \"ula.bank: the program must end under 0xC000 (the bank window)\"\n"
    else if g.fig_banks <> [] then
      pr "rom_end:\n    ASSERT rom_end <= 0xC000, \"large sprites (figure), or an isometric world's pictures in banks: the program must end under 0xC000 (their banks are mapped there)\"\n"
    else pr "rom_end:\n    ASSERT rom_end <= 0xFDFD, \"the memory is full\"\n";
    (* code in bank 0, the home's second half: the program under it *)
    if List.mem_assoc Check.zx_bank0 bank_texts then
      pr "    ASSERT rom_end <= 0xC000, \"code in bank 0: the program must end under 0xC000 (bank 0 is its second half)\"\n";
    (* the 128K's code banks, each at 0xC000 *)
    List.iter (fun b ->
        pr "; ---- bank %d\n    org 0xC000\n%s%s" b (match List.assoc_opt b bank_texts with Some t -> t | None -> "")
          (match List.assoc_opt b g.fig_banks with Some t -> t | None -> "");
        (* the tables the program puts in this bank (const … bank N) *)
        List.iter (fun (b', (s : Check.sym)) ->
            if b' = b then begin
              pr "%s:\n" s.label;
              let et = match s.sty with Rom (et, _) -> et | t -> t in
              let rec rows = function
                | [] -> ()
                | l -> let row = List.filteri (fun i _ -> i < 16) l and rest = List.filteri (fun i _ -> i >= 16) l in
                  if elem_size et = 2 then pr "    dw %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFFFF)) row))
                  else pr "    db %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFF)) row));
                  rows rest in
              rows (List.map (Check.raw_of 0 et) s.rom)
            end) g.banked;
        if b = !audio_bank then
          List.iter (fun r -> if List.mem r.rname in_audio_bank then pr ";@@ %s (the audio bank)\n%s\n" r.rname r.text) routines;
        if b = !audio_bank then
          List.iter (fun (s : Check.sym) ->
              if in_audio s then begin
                pr "%s:\n" s.label;
                let et = match s.sty with Rom (et, _) -> et | t -> t in
                let rec rows = function
                  | [] -> ()
                  | l -> let row = List.filteri (fun i _ -> i < 16) l and rest = List.filteri (fun i _ -> i >= 16) l in
                    if elem_size et = 2 then pr "    dw %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFFFF)) row))
                    else pr "    db %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFF)) row));
                    rows rest in
                rows (List.map (Check.raw_of 0 et) s.rom)
              end) g.tables;
        if b = Check.zx_bank0 && strings_b0 <> [] then begin
          pr "; ---- strings (bank 0: strings 0)\n";
          List.iter (fun (l, s) -> pr "%s:\n    db %s\n" l (string_db s)) strings_b0
        end;
        (* IM2's table and jump (0xFDFD, 0xFE00) in every bank: an
           interrupt while a bank is at 0xC000 finds them there too *)
        pr "bank%d_end:\n    ASSERT bank%d_end <= 0xFDFD, \"bank %d is full\"\n    ds 0xFDFD - $, 0\n    jp rt_isr\n    ds 257, 0xFD\n    ds 0x10000 - $, 0\n" b b b)
      (zx_bank_list bank_texts)
  end
  else
  pr "rom_end:\n    ASSERT rom_end <= 0x%04X, \"the ROM is full\"\n    ds 0x%04X - $, 0xFF\n" (0x4000 + g.rom_size) (0x4000 + g.rom_size);
  (* a MegaROM's banks 2..: 16 KB each at 0x8000, their tables *)
  if g.megarom > 0 && not (zx ()) then
    (* (bank auto's measuring build: its banks past the MegaROM's too) *)
    for b = 2 to max (g.megarom / 16) !Check.auto_top - 1 do
      pr "; ---- bank %d\n    org 0x8000\n" b;
      (match List.assoc_opt b bank_texts with Some t -> pr "%s" t | None -> ());
      (match List.assoc_opt b g.fig_banks with Some t -> pr "%s" t | None -> ());
      List.iter (fun (gname, gb) -> if gb = b then pr "%s" (group_text gname (List.assoc gname g.sprite_groups))) g.sprite_group_banks;
      List.iter (fun (b', (s : Check.sym)) ->
          if b' = b then begin
            pr "%s:\n" s.label;
            let vals = match s.sty with Rom (et, _) -> List.map (Check.raw_of 0 et) s.rom | _ -> [] in
            let rec rows = function
              | [] -> ()
              | l -> let row = List.filteri (fun i _ -> i < 16) l and rest = List.filteri (fun i _ -> i >= 16) l in
                (* (an element of 2 bytes: dw, as page 1's tables) *)
                (match s.sty with
                 | Rom (et, _) when elem_size et = 2 ->
                   pr "    dw %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFFFF)) row))
                 | _ -> pr "    db %s\n" (String.concat "," (List.map (fun v -> string_of_int (v land 0xFF)) row)));
                rows rest in
            rows vals
          end) g.banked;
      pr "bank%d_end:\n    ASSERT bank%d_end <= 0xC000, \"bank %d is full\"\n    ds 0xC000 - $, 0xFF\n" b b b
    done;
  let template = prune g.prunable (Buffer.contents out) in
  (* the text without its size checks and the paddings to a bank's end
     (each followed by an org): its labels only *)
  let loose asm =
    String.concat "\n" (List.filter (fun l -> let t = String.trim l in
                                      not (String.starts_with ~prefix:"ASSERT " t
                                           || (String.starts_with ~prefix:"ds 0x" t && String.ends_with ~suffix:"- $, 0xFF" t)
                                           || (String.starts_with ~prefix:"ds 0x" t && String.ends_with ~suffix:"- $, 0" t)))
                          (String.split_on_char '\n' asm)) in
  let rec assemble ?(strict = true) asm =
    (* bank auto's measuring build: only its labels count (the home may
       be over, with every call between them a trampoline) *)
    if strict && !Check.auto_top > 0 then assemble ~strict:false asm else
    let asm = if strict then asm else loose asm in
    try Zasm.assemble ~file:"zeta" ~lax:(not strict) asm
    with Zasm.Error (_, line, m) when zx () && (let k = "must end under 0xC000" in
                                                 let n = String.length k and l = String.length m in
                                                 let rec has i = i + n <= l && (String.sub m i n = k || has (i + 1)) in has 0) ->
      (* the 128K's home past 0xC000: how much, and its largest parts *)
      let lines = String.split_on_char '\n' asm in
      let free = String.concat "\n" (List.filter (fun l ->
          let t = String.trim l in
          not (String.starts_with ~prefix:"ASSERT" t || String.starts_with ~prefix:"ds 0x" t)) lines) in
      (match Zasm.assemble ~file:"zeta" free with
       | o ->
         let rom_end = try List.assoc "rom_end" o.Zasm.symbols with Not_found -> 0 in
         let syms = List.filter (fun (n, a) -> a >= 0x8000 && a <= rom_end && not (String.contains n '.')) o.Zasm.symbols
                    |> List.sort (fun (_, a) (_, b) -> Stdlib.compare a b) in
         let rec sizes = function
           | (n, a) :: ((_, b) :: _ as rest) -> (b - a, n) :: sizes rest
           | _ -> [] in
         let big = List.sort Stdlib.compare (sizes syms) |> List.rev |> List.filteri (fun i _ -> i < 10) in
         fail "%s: %d bytes over; the home's largest parts: %s" m (rom_end - 0xC000)
           (String.concat ", " (List.map (fun (sz, n) -> Printf.sprintf "%s %d" n sz) big))
       | exception Zasm.Error _ -> fail "the assembly fails at its line %d (%s)" line m)
    | Zasm.Error (_, line, m) ->
      let lines = String.split_on_char '\n' asm in
      if String.length m >= 15 && String.sub m (String.length m - 15) 15 = "the ROM is full" then begin
        (* how much over, and the largest parts (the ROM's labels' sizes) *)
        let free = String.concat "\n" (List.filter (fun l ->
            let t = String.trim l in
            not (String.starts_with ~prefix:"ASSERT rom_end" t || String.starts_with ~prefix:"ds 0x" t)) lines) in
        match Zasm.assemble ~file:"zeta" free with
        | o ->
          let syms = List.filter (fun (n, a) -> a >= 0x4000 && a < 0x10000 && not (String.contains n '.')) o.Zasm.symbols
                     |> List.sort (fun (_, a) (_, b) -> Stdlib.compare a b) in
          let rec sizes = function
            | (n, a) :: ((_, b) :: _ as rest) -> (b - a, n) :: sizes rest
            | _ -> [] in
          let big = List.sort Stdlib.compare (sizes syms) |> List.rev |> List.filteri (fun i _ -> i < 8) in
          let over = (try List.assoc "rom_end" o.Zasm.symbols with Not_found -> 0) - (0x4000 + g.rom_size) in
          fail "the ROM is full: %d bytes over %d KB; the largest parts: %s" over (g.rom_size / 1024)
            (String.concat ", " (List.map (fun (sz, n) -> Printf.sprintf "%s %d" n sz) big))
        | exception Zasm.Error (_, l2, m2) ->
          fail "the ROM is full (and then line %d: %s: %s)" l2
            (match List.nth_opt (String.split_on_char '\n' free) (l2 - 1) with Some l -> String.trim l | None -> "?") m2
      end else if (match List.rev (String.split_on_char ' ' m) with "full" :: "is" :: n :: "bank" :: _ -> int_of_string_opt n <> None | _ -> false) then begin
        (* a bank over: by how much, its largest parts *)
        let b = match List.rev (String.split_on_char ' ' m) with _ :: _ :: n :: _ -> int_of_string n | _ -> 0 in
        match Zasm.assemble ~file:"zeta" (loose asm) with
        | o ->
          let e = try List.assoc (Printf.sprintf "bank%d_end" b) o.Zasm.symbols with Not_found -> 0 in
          let top = if zx () then 0xC000 else 0x8000 in
          (* its labels: those of its text, between its org and its end *)
          let names = String.split_on_char '\n' asm in
          let rec within acc inside = function
            | [] -> acc
            | l :: r ->
              if l = Printf.sprintf "; ---- bank %d" b then within acc true r
              else if inside && String.starts_with ~prefix:(Printf.sprintf "bank%d_end:" b) l then acc
              else if inside && String.length l > 1 && l.[String.length l - 1] = ':' && l.[0] <> ' ' && not (String.contains l '.') then
                within (String.sub l 0 (String.length l - 1) :: acc) true r
              else within acc inside r in
          let labels = within [] false names in
          let syms = List.filter_map (fun n -> Option.map (fun a -> n, a) (List.assoc_opt n o.Zasm.symbols)) labels
                     @ [ "end", e ] |> List.sort (fun (_, a) (_, b) -> Stdlib.compare a b) in
          let rec sizes = function (n, a) :: ((_, b) :: _ as rest) -> (b - a, n) :: sizes rest | _ -> [] in
          let big = List.sort Stdlib.compare (sizes syms) |> List.rev |> List.filteri (fun i _ -> i < 8) in
          (* (full: past 0xFDFD on the ZX, the IM2 table's; past the 16 KB on the MSX) *)
          fail "bank %d is full: %d bytes over; the largest: %s" b (e - (if zx () then 0xFDFD else top + 0x4000))
            (String.concat ", " (List.map (fun (sz, n) -> Printf.sprintf "%s %d" n sz) big))
        | exception Zasm.Error _ -> fail "bank %d is full" b
      end else if String.starts_with ~prefix:"the tables do not fit" m
                  || (let k = "the tables do not fit" in
                      let n = String.length k and lm = String.length m in
                      let rec at i = i + n <= lm && (String.sub m i n = k || at (i + 1)) in at 0) then begin
        (* the tables over page 1: by how much, the largest ones *)
        let free = String.concat "\n" (List.filter (fun l ->
            let t = String.trim l in
            not (String.starts_with ~prefix:"ASSERT page1_data_end" t || String.starts_with ~prefix:"ASSERT rom_end" t
                 || (String.starts_with ~prefix:"ASSERT bank" t) || String.starts_with ~prefix:"ds 0x" t)) lines) in
        match Zasm.assemble ~file:"zeta" free with
        | o ->
          let a0 = try List.assoc "page1_data" o.Zasm.symbols with Not_found -> 0 in
          let a1 = try List.assoc "page1_data_end" o.Zasm.symbols with Not_found -> 0 in
          let syms = List.filter (fun (n, a) -> a >= a0 && a <= a1 && not (String.contains n '.')) o.Zasm.symbols
                     |> List.sort (fun (_, a) (_, b) -> Stdlib.compare a b) in
          let rec sizes = function
            | (n, a) :: ((_, b) :: _ as rest) -> (b - a, n) :: sizes rest
            | _ -> [] in
          let big = List.sort Stdlib.compare (sizes syms) |> List.rev |> List.filteri (fun i _ -> i < 8) in
          fail "the tables do not fit in page 1: %d bytes over; the largest: %s (a world's or an object's bank N moves its tables)"
            (a1 - (if zx () then 0xC000 else 0x8000))
            (String.concat ", " (List.map (fun (sz, n) -> Printf.sprintf "%s %d" n sz) big))
        | exception Zasm.Error (_, l2, m2) ->
          fail "the tables do not fit in page 1 (and then line %d: %s: %s)" l2
            (match List.nth_opt (String.split_on_char '\n' free) (l2 - 1) with Some l -> String.trim l | None -> "?") m2
      end else begin
      (* ZT_FAILASM=FILE: the source that failed, to read *)
      (match Sys.getenv_opt "ZT_FAILASM" with
       | Some f -> Out_channel.with_open_bin f (fun oc -> output_string oc (String.concat "\n" lines))
       | None -> ());
      fail "the assembly fails at its line %d (%s): %s" line
        (match List.nth_opt lines (line - 1) with Some l -> String.trim l | None -> "?") m end in
  (* a jump to a local label whose first instruction is a jump always
     goes straight to that one's target (jump threading: .r7: jr .z76) *)
  let () =
    let alias = Hashtbl.create 64 in
    let pending = ref [] and scope = ref "" in
    List.iter (fun l ->
        let t = String.trim l in
        if t = "" || t.[0] = ';' then ()
        else if String.ends_with ~suffix:":" t && not (String.contains t ' ') then begin
          let name = String.sub t 0 (String.length t - 1) in
          if name.[0] = '.' then (if not (String.starts_with ~prefix:".zj" name) then pending := name :: !pending)
          else (scope := name; pending := [])
        end else begin
          (if String.starts_with ~prefix:"@@J" t then
             match Hashtbl.find_opt jumps (int_of_string (String.sub t 3 (String.length t - 3))) with
             | Some ("", target, _, pl) when target.[0] = '.' && pl = !scope ->
               List.iter (fun n -> Hashtbl.replace alias (pl, n) target) !pending
             | _ -> ());
          pending := []
        end) (String.split_on_char '\n' template);
    let rec final pl t n = match Hashtbl.find_opt alias (pl, t) with
      | Some t' when n < 8 && t' <> t -> final pl t' (n + 1)
      | _ -> t in
    Hashtbl.filter_map_inplace (fun _ ((cc, target, short, pl) as j) ->
        if target <> "" && target.[0] = '.' then Some (cc, final pl target 0, short, pl) else Some j) jumps in
  (* jr where the target is near: assemble, shorten, again until nothing
     changes (shortening a jump only brings the others' targets nearer) *)
  (* (the sizes checked once the jumps are short: a bank full with the
     long ones may fit) *)
  let rec relax k =
    let asm = render template in
    let o = assemble ~strict:false asm in
    let sym n = List.assoc_opt n o.Zasm.symbols in
    let changed = ref false in
    Hashtbl.iter (fun id (cc, target, short, pl) ->
        if not !short && List.mem cc [ ""; "nz"; "z"; "nc"; "c" ] then
          match sym (Printf.sprintf "%s.zj%d" pl id), sym (if target.[0] = '.' then pl ^ target else target) with
          | Some from, Some dest ->
            let d = dest - (from + 2) in
            if d >= -128 && d <= 127 then (short := true; changed := true)
          | _ -> ()) jumps;
    if !changed && k < 20 then relax (k + 1) else asm, o in
  let asm, _ = relax 0 in
  let o = assemble asm in
  if !Check.auto_top > 0 then begin
    let cur = ref 0 in
    List.iter (fun l ->
        if String.starts_with ~prefix:"; ---- bank " l then
          cur := (try int_of_string (String.trim (String.sub l 12 (String.length l - 12))) with _ -> 0)
        else if !cur >= 2 && String.trim l = "ds (256 - ($ & 255)) & 255" && not (List.mem !cur !Check.auto_aligned) then
          Check.auto_aligned := !cur :: !Check.auto_aligned
        else
          (* a scroller's row proc: called right from its bank's runtime,
             so in that bank (as a table of it) *)
          match String.split_on_char ' ' (String.trim l) with
          | [ ("zh_rowproc" | "zhb_rowproc") as r; "equ"; lab ] ->
            let sb = if r = "zh_rowproc" then g.sbank else g.sbank_b in
            (match Hashtbl.find_opt proc_banks lab with
             | Some pb when sb > 0 -> Check.auto_refs := (sb, r, [ pb ], [], false) :: !Check.auto_refs
             | _ -> ())
          | _ -> ()) (String.split_on_char '\n' asm)
  end;
  let romend = List.assoc "rom_end" o.Zasm.symbols in
  let sym n = Option.value (List.assoc_opt n o.Zasm.symbols) ~default:0 in
  let report = Buffer.create 1024 in
  if zx () then
    (Printf.bprintf report "%s (%s): code %d bytes from 0x8000 (to 0x%04X), RAM %d bytes from 0x5C00\n"
      g.title !target (romend - 0x8000) (if shadow then 0xC000 else 0xFDFD) (ram_end - 0x5C00);
     if !target = "zx128" && world && not shadow then
       Printf.bprintf report "  the code passes 0xC000: the rooms change as on the 48K, without the second screen\n";
     if !half_shifts then
       Printf.bprintf report "  the sprites pre-shifted in 4 positions, not 8 (8 do not fit): an odd x drawn a pixel left\n")
  else
  Printf.bprintf report "%s: ROM %d of %d bytes, RAM %d bytes from 0x%04X\n"
    g.title (romend - 0x4000) g.rom_size (ram_end - 0xC000) 0xC000;
  List.iter (fun (p : proc) ->
      Printf.bprintf report "  %-24s %5d bytes  frame %3d bytes at 0x%04X%s\n" p.pname
        (sym (p.plabel ^ "__end") - sym p.plabel) (frame_size p) (Hashtbl.find starts p.pname)
        (if Hashtbl.mem irq_world p.pname then "  (interrupt)" else "")) reachable;
  Printf.bprintf report "  runtime: %s\n" (String.concat " " (List.map (fun r -> r.rname) routines));
  let report = Buffer.contents report in
  (* the 128K's code banks follow the image: each 16 KB, cut out *)
  let rom, zx_banks =
    if zx () && (code_banks || !audio_bank > 0) && !Check.auto_top > 0 then o.Zasm.bytes, []    (* bank auto's measuring build: its labels only *)
    else if zx () && (code_banks || !audio_bank > 0 || g.banked <> [] || g.fig_banks <> []) then begin
      let main = (try List.assoc "rom_end" o.Zasm.symbols with Not_found -> 0) - 0x8000 in
      let bs = if not code_banks then List.sort_uniq Stdlib.compare (List.map fst g.banked @ (if !audio_bank > 0 then [ !audio_bank ] else []) @ List.map fst g.fig_banks)
        else zx_bank_list (Hashtbl.fold (fun b _ acc -> (b, ()) :: acc) bank_code []) in
      String.sub o.Zasm.bytes 0 main,
      List.mapi (fun i b -> Check.phys_bank b, String.sub o.Zasm.bytes (main + i * 0x4000) 0x4000) bs
    end else o.Zasm.bytes, [] in
  { rom; asm; symbols = o.Zasm.symbols; report; origin = (if zx () then 0x8000 else 0x4000); zx_banks }
