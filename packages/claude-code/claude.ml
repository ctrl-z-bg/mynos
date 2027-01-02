(* claude: Claude Code on MyNOS (mynos-n1kt.5). Anthropic's Linux build,
   unmodified, is not in this package: at the first run it is downloaded
   from npm (the version below, checked against its SHA-512) into
   ~/.claude/mynos/VERSION; then, each time, the user's ~/.claude is made
   ready (BusyBox's commands for its Bash tool, a memory that this is
   MyNOS) and it is started in this program's place, with its arguments.
   doc/guides/claude-code.md says the same by hand. *)

let version = "2.1.358"
let sha512 =
  "e2d0845b2c6e09190bcd38ccb641a92dc6c764f04a05b6745affc48171901259\
   f508660e9a8d55bfa949e747735d400caf25f4a85ed8429fc13030e76bb7aac4"
let url = Printf.sprintf
    "https://registry.npmjs.org/@anthropic-ai/claude-code-linux-x64-musl/-/claude-code-linux-x64-musl-%s.tgz" version

let busybox = "/usr/local/bin/busybox"
let bash = "/usr/local/bin/bash"

let say fmt = Printf.ksprintf (fun s -> prerr_endline ("claude: " ^ s)) fmt
let fail fmt = Printf.ksprintf (fun s -> prerr_endline ("claude: " ^ s); exit 1) fmt

let rec mkdir_p d =
  if not (Sys.file_exists d) then begin
    mkdir_p (Filename.dirname d);
    try Sys.mkdir d 0o700 with Sys_error _ when Sys.file_exists d -> ()
  end

let read_file f = In_channel.with_open_bin f In_channel.input_all
let write_file f s = Out_channel.with_open_bin f (fun oc -> output_string oc s)

(* this package's own files (its EXTRA): where pkg put it, or beside the
   program (a tree's build) *)
let own name =
  let exe = Filename.dirname Sys.executable_name in
  let cands = [ "/usr/local/pkg/claude-code"; exe; Filename.concat exe ".." ] in
  match List.find_opt (fun d -> Sys.file_exists (Filename.concat d name)) cands with
  | Some d -> Filename.concat d name
  | None -> fail "%s not found (the package claude-code is not whole: pkg install claude-code again)" name

(* a program run to its end: its exit code *)
let run prog args =
  let pid = Unix.create_process prog (Array.of_list (prog :: args)) Unix.stdin Unix.stdout Unix.stderr in
  match snd (Unix.waitpid [] pid) with
  | Unix.WEXITED n -> n
  | _ -> 255

let output_of prog args =
  let ic = Unix.open_process_args_in prog (Array.of_list (prog :: args)) in
  let s = In_channel.input_all ic in
  ignore (Unix.close_process_in ic);
  s

(* Anthropic's binary into dir/claude: downloaded, checked, unpacked *)
let fetch dir =
  let bin = Filename.concat dir "claude" in
  let part = bin ^ ".tgz.part" in
  mkdir_p dir;
  say "Claude Code %s is downloaded once from npm (Anthropic's, about 155 MB), into %s" version dir;
  let got = ref 0 and shown = ref 0 in
  let oc = open_out_bin part in
  let r =
    try
      Http.request ~timeout:60_000 url ~stream:(fun status _ ->
          if status <> 200 then None
          else Some (fun s ->
              output_string oc s;
              got := !got + String.length s;
              if !got - !shown >= 8 * 1024 * 1024 then begin
                shown := !got;
                Printf.eprintf "\rclaude: %d MB" (!got / (1024 * 1024)); flush stderr
              end))
    with Http.Error e -> close_out_noerr oc; Sys.remove part; fail "the download: %s" e in
  close_out oc;
  if !shown > 0 then prerr_newline ();
  if r.Http.status <> 200 || r.Http.truncated then begin
    Sys.remove part;
    fail "the download: %d %s%s" r.Http.status r.Http.reason (if r.Http.truncated then ", cut short" else "")
  end;
  let sum = match String.split_on_char ' ' (output_of busybox [ "sha512sum"; part ]) with
    | s :: _ -> s | [] -> "" in
  if sum <> sha512 then begin
    Sys.remove part;
    fail "the download is not Claude Code %s as npm publishes it (SHA-512 %s): not kept" version sum
  end;
  (* npm's archive: package/claude, package/package.json... *)
  if run busybox [ "sh"; "-c"; "busybox gzip -dc \"$0\" | busybox tar -x -f - -C \"$1\" package/claude"; part; dir ] <> 0
  then (Sys.remove part; fail "the archive could not be unpacked (room on the disk?)");
  Sys.rename (Filename.concat dir "package/claude") bin;
  Unix.chmod bin 0o755;
  (try Sys.rmdir (Filename.concat dir "package") with Sys_error _ -> ());
  Sys.remove part;
  say "Claude Code %s ready" version

let () =
  if Machine.name () <> "x86_64" then
    fail "Claude Code runs on MyNOS for x86-64 for now (this one is %s)" (Machine.name ());
  if not (Sys.file_exists bash && Sys.file_exists busybox) then
    fail "bash and busybox are needed: pkg install bash busybox";
  let home = Users.home () in
  let dot = Filename.concat home ".claude" in
  mkdir_p dot;
  (* BusyBox's commands at the end of PATH, for bash and for its Bash tool
     (CLAUDE_ENV_FILE: it keeps ~/.bashrc's functions, not its PATH) *)
  let env_file = Filename.concat dot "busybox-path.sh" in
  let ours = read_file (own "busybox-path.sh") in
  if not (Sys.file_exists env_file) || read_file env_file <> ours then write_file env_file ours;
  (* a memory that this is MyNOS, unless the user has one *)
  let memory = Filename.concat dot "CLAUDE.md" in
  if not (Sys.file_exists memory) then write_file memory (read_file (own "CLAUDE.md"));
  let dir = Filename.concat dot (Filename.concat "mynos" version) in
  let bin = Filename.concat dir "claude" in
  if not (Sys.file_exists bin) then fetch dir;
  (* the folder made now (bash runs the file), and for claude itself too *)
  ignore (run bash [ "-c"; ". \"$1\""; "claude"; env_file ]);
  let bbdir = Filename.concat dot "busybox-bin" in
  let path = match Sys.getenv_opt "PATH" with Some p when p <> "" -> p ^ ":" ^ bbdir | _ -> bbdir in
  let set = [ "DISABLE_AUTOUPDATER", "1";        (* it would put another binary in this one's place *)
              "CLAUDE_CODE_SHELL", bash;
              "CLAUDE_ENV_FILE", env_file;
              "PATH", path ] in
  (* the account: an API key or a token given already, else ~/.claude/token *)
  let token_file = Filename.concat dot "token" in
  let set =
    if Sys.getenv_opt "ANTHROPIC_API_KEY" = None && Sys.getenv_opt "CLAUDE_CODE_OAUTH_TOKEN" = None
       && Sys.file_exists token_file
    then ("CLAUDE_CODE_OAUTH_TOKEN", String.trim (read_file token_file)) :: set else set in
  let keep = Array.to_list (Unix.environment ()) |> List.filter (fun kv ->
      match String.index_opt kv '=' with
      | Some i -> not (List.mem_assoc (String.sub kv 0 i) set)
      | None -> true) in
  let env = Array.of_list (keep @ List.map (fun (k, v) -> k ^ "=" ^ v) set) in
  let args = Array.sub Sys.argv 1 (Array.length Sys.argv - 1) in
  try Unix.execve bin (Array.append [| "claude" |] args) env
  with Unix.Unix_error (e, _, _) -> fail "%s: %s" bin (Unix.error_message e)
