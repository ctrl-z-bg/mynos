(* The Approvals window: what agents ask before they change things,
   answered with a click (approvalsd, protocol approvals/1; mynos-hhmr.7).
   The questions of every agent that asks approvalsd: the command's
   (agent -a approvals), the agent window's, another machine's through the
   IPC bridge. A note goes with the answer, for the agent's model: "yes,
   but leave the .ml files", "no: write it in /tmp".

     approvals.byte [SERVICE]       (SERVICE: approvals; pc/approvals: the
                                     PC's, through the bridge) *)

let width = 640 and height = 420

type state = {
  mutable note : string;
  mutable shown : Approvals.pending list;
  mutable said : string;                   (* the last answer, or a problem *)
}

let () =
  let service = if Array.length Sys.argv > 1 then Sys.argv.(1) else "approvals" in
  let ap = ref None in
  let connect () =
    match !ap with
    | Some c -> Some c
    | None -> (match Approvals.connect ~service () with
        | c -> ap := Some c; Some c
        | exception Mynos.Error _ -> None) in
  let st = { note = ""; shown = []; said = "" } in
  Gui.run ~title:"Approvals" ~tick:0.5 ~resizable:(420, 240) width height st (fun ui st ->
      let width = Gui.width ui and height = Gui.height ui in
      let g = ui.Gui.g in
      (match connect () with
       | None -> st.shown <- []; st.said <- "no " ^ service ^ " service: start approvalsd.byte"
       | Some c ->
         (match Approvals.call c Approvals.Pending with
          | ps -> st.shown <- ps
          | exception (Ipc.Remote_error (_, m)) -> st.said <- m
          | exception Mynos.Error _ -> ap := None; st.said <- service ^ " is not answering"));
      Gfx.fill g 0 0 width 30 0x1B3A57;
      Gui.label ~colour:0xFFFFFF ~bold:true ui 12 7 "Approvals";
      ignore (Gfx.text g 110 7 (Printf.sprintf "what agents ask before they change things (%s)" service)
                0xB8C7D3);
      Gui.label ui 12 42 "A note for the agent, with the next answer:";
      st.note <- Gui.text_field ui 1 12 62 (width - 24) st.note;
      ignore (Gfx.text g 12 (height - 22) st.said Gui.muted);
      let answer (p : Approvals.pending) a =
        match connect () with
        | None -> ()
        | Some c ->
          (match Approvals.call c (Approvals.Answer (p.id, a, st.note)) with
           | () ->
             st.said <- Printf.sprintf "%d: %s%s" p.id (Approvals.answer_name a)
                 (if st.note = "" then "" else " (" ^ st.note ^ ")");
             st.note <- ""
           | exception Ipc.Remote_error (_, m) -> st.said <- m) in
      Gui.scroll ui 2 8 94 (width - 16) (height - 124) (fun top ->
          if st.shown = [] then begin
            ignore (Gfx.text g 14 (top + 8) "Nothing waits for an answer." Gui.muted);
            32
          end else begin
            let y = ref (top + 6) in
            List.iter (fun (p : Approvals.pending) ->
                let y0 = !y in
                Gui.panel ~colour:0xF2F5F8 ui 6 y0 (width - 40) 96;
                ignore (Gui.text ~bold:true ~max:((width - 64) / Gfx.char_w) ui 14 (y0 + 6)
                          p.action 0x1A2228);
                ignore (Gui.text ~max:((width - 64) / Gfx.char_w) ui 14 (y0 + 26)
                          (let t = int_of_float p.since mod 86400 in
                           Printf.sprintf "%s, asking since %02d:%02d UTC" p.asker
                             (t / 3600) (t mod 3600 / 60)) Gui.muted);
                ignore (Gui.text ~max:((width - 64) / Gfx.char_w) ui 14 (y0 + 44)
                          ("task: " ^ p.task) Gui.muted);
                if Gui.button ui 14 (y0 + 64) 90 "Allow" then answer p Approvals.Yes;
                if Gui.button ui 112 (y0 + 64) 80 "Deny" then answer p Approvals.No;
                if Gui.button ui 200 (y0 + 64) 150 "Allow the task" then answer p Approvals.All;
                y := !y + 104)
              st.shown;
            !y - top
          end);
      st)
