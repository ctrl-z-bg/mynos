(* Display_buffers: a window's content drawn in displayd's own buffers
   (display/1's buffers and show, mynos-vpe1), for Gui.run ~direct.
   Linked by the system's programs only: its primitive is the system
   runtime's, not in 2.0's list (packages built for 2.0 do as before). *)

external recv_shared : int -> int -> int -> int -> Gfx.t = "caml_gfx_recv_shared"

let () =
  Gui.buffers_hook := (fun win -> Display.buffers ~recv:recv_shared win);
  Gui.recv_shared_hook := Some recv_shared
