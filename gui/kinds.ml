(* What a file is, by its name, and what opens it (Files, mynos-0bvw.4): the
   system's own programs, or a package's if it is installed. *)

type opener =
  | Run                             (* a program *)
  | Recordings
  | Picture                         (* shown here: what imaged reads, and .pgm *)
  | Text                            (* shown here, if it is text *)
  | Package of string * string      (* a package, the name to say *)

let table = [
  "program", Run, [ ".byte"; ".opt" ];
  "recording", Recordings, [ ".trc"; ".trace" ];
  "picture", Picture, [ ".png"; ".jpg"; ".jpeg"; ".gif"; ".bmp"; ".svg"; ".pgm" ];
  "web page", Package ("ariadne", "Ariadne"), [ ".html"; ".htm"; ".xhtml" ];
  "music", Package ("orpheus", "Orpheus"),
  [ ".mp3"; ".ogg"; ".oga"; ".opus"; ".flac"; ".wav"; ".m4a"; ".aac"; ".m3u"; ".m3u8" ];
  "video", Package ("orpheus", "Orpheus"), [ ".mp4"; ".m4v"; ".webm" ];
  "story", Package ("zmachine", "the Z-machine"), [ ".z3"; ".z4"; ".z5"; ".z8" ];
  "Game Boy game", Package ("camlboy", "CAMLBOY"), [ ".gb" ];
  "Spectrum game", Package ("zxspectrum", "the ZX Spectrum"), [ ".tap"; ".sna"; ".z80" ];
  "MSX game", Package ("msx", "the MSX"), [ ".rom"; ".mx1"; ".mx2" ];
  "OCaml", Text, [ ".ml"; ".mli" ];
  "text", Text, [ ".txt"; ".md"; ".log"; ".json"; ".sh"; ".c"; ".h"; ".css"; ".js"; ".csv"; ".env"; ".rc"; ".bas" ];
]

let of_name name =
  let ext = String.lowercase_ascii (Filename.extension name) in
  match List.find_opt (fun (_, _, exts) -> List.mem ext exts) table with
  | Some (kind, opener, _) -> (kind, opener)
  | None -> ("file", Text)

(* a package's program, its native code if pkg optimize made it *)
let installed package =
  List.find_opt Sys.file_exists
    [ "/usr/local/bin/" ^ package ^ ".opt"; "/usr/local/bin/" ^ package ^ ".byte" ]
