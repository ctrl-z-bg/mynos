(* Display_buffers: displayd's buffers and layers for the programs that
   link it (display/1's buffers, show, layer: mynos-vpe1, mynos-irm1).
   Asks the runtime whether it can receive a picture displayd shares
   (caml_gfx_recv_shared, through Caps: the runtime's capabilities); if
   so, Display.buffers and Display.layer work and Gui.run ~direct draws in
   displayd's buffers; else everything as before. *)

let () =
  if Caps.has "caml_gfx_recv_shared" then begin
    let recv ch w pitch h : Gfx.t = Caps.call4 "caml_gfx_recv_shared" ch w pitch h in
    Display.shared_recv := Some recv;
    Gui.buffers_hook := (fun win -> Display.buffers ~recv win)
  end
