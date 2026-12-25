(* The clipboard over typed IPC: see clipboard.mli. The service is
   services/clipboard/clipboard_service.ml. *)

type item =
  | Text of string
  | Files of { paths : string list; cut : bool }
  | Picture of string

type copied = { id : int; kind : string; summary : string; size : int }

type _ request =
  | Get : string request
  | Set : string -> unit request
  | Get_item : item option request
  | Set_item : item -> unit request
  | History : copied list request
  | Choose : int -> unit request
  | Forget : unit request

let item_codec =
  Wire.(variant [
      case ~name:"text" 0 string (fun s -> Text s) (function Text s -> Some s | _ -> None);
      case ~name:"files" 1 (pair (field "paths" (list string)) (field "cut" bool))
        (fun (paths, cut) -> Files { paths; cut })
        (function Files { paths; cut } -> Some (paths, cut) | _ -> None);
      case ~name:"picture" 2 string (fun s -> Picture s) (function Picture s -> Some s | _ -> None) ])

let copied_codec =
  Wire.(conv (fun c -> ((c.id, c.kind), (c.summary, c.size)))
          (fun ((id, kind), (summary, size)) -> { id; kind; summary; size })
          (pair (pair (field "id" int) (field "kind" string))
             (pair (field "summary" string) (field "size" int))))

module Protocol = struct
  let id = "clipboard/1"
  let summary = "The clipboard: what was copied last, a text, files or a picture, for any program \
                 to paste; and what was copied before."
  let requests = Ipc.[
      request ~safe:true 0 "get"
        "The text copied last (\"\": none yet, or a picture; files: their paths, one a line)."
        Wire.unit Wire.string;
      request 1 "set" "Copy a text (up to 1 MB): what get gives from now on."
        Wire.(field "text" string) Wire.unit;
      request ~safe:true 2 "get_item"
        "What was copied last: a text, files (their paths; cut: to be moved, not copied) or a \
         picture (a PNG file's bytes)."
        Wire.unit (Wire.option item_codec);
      request 3 "set_item" "Copy a text (up to 1 MB), files or a picture (up to 4 MB)."
        item_codec Wire.unit;
      (* not safe: an agent asks before it reads what was copied long ago *)
      request 4 "history"
        "What was copied, the last first: for each its number, its kind (text, files, picture), \
         its start or its names, and its size in bytes."
        Wire.unit (Wire.list copied_codec);
      request 5 "choose" "One of history's, by its number: copied again, so the last."
        Wire.(field "id" int) Wire.unit;
      request 6 "forget" "Forget all that was copied, the last too." Wire.unit Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed
  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Get -> case 0
    | Set s -> case 1; Wire.write w Wire.string s
    | Get_item -> case 2
    | Set_item i -> case 3; Wire.write w item_codec i
    | History -> case 4
    | Choose id -> case 5; Wire.write w Wire.int id
    | Forget -> case 6
  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Get
    | 1 -> Request (Set (Wire.read r Wire.string))
    | 2 -> Request Get_item
    | 3 -> Request (Set_item (Wire.read r item_codec))
    | 4 -> Request History
    | 5 -> Request (Choose (Wire.read r Wire.int))
    | 6 -> Request Forget
    | n -> raise (Wire.Error (Printf.sprintf "clipboard: unknown request %d" n))
  let reply : type a. a request -> a Wire.t = function
    | Get -> Wire.string
    | Set _ -> Wire.unit
    | Get_item -> Wire.option item_codec
    | Set_item _ -> Wire.unit
    | History -> Wire.list copied_codec
    | Choose _ -> Wire.unit
    | Forget -> Wire.unit
end

module I = Ipc.Make (Protocol)

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve = I.serve

(* another's clipboard, as MYNOS_DISPLAY another's display: that of the X
   screen xbridge shows the windows on *)
let name () =
  match Sys.getenv_opt "MYNOS_CLIPBOARD" with Some n when n <> "" -> n | _ -> "clipboard"

(* (a bridge may be starting still, with the session) *)
let rec connect tries =
  match I.connect (name ()) with
  | c -> c
  | exception Mynos.Error _ when tries > 0 && name () <> "clipboard" -> Mynos.sleep 0.1; connect (tries - 1)

let call r = I.call (connect 10) r

let get () = try call Get with _ -> ""
let set s = try call (Set s) with _ -> ()
