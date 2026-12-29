(* hwsupport's table read and matched, on the host (mynos-ypwd): the
   repository's table without faults, and made-up and QEMU devices
   classified as they should be. Run at the build (make -C tests/hwsupport,
   the dev container: result.txt), checked by tools/run-tests.sh's
   sec_hwsupport.

     tabletest.byte TABLE *)

open Table

let failed = ref 0
let check what ok =
  if not ok then (incr failed; Printf.printf "hwsupport-host: FAIL %s\n" what)

let st = function
  | Supported -> "supported" | Partial -> "partial" | Unsupported -> "unsupported"
  | Internal -> "internal" | Unknown -> "unknown"

let () =
  let file = if Array.length Sys.argv > 1 then Sys.argv.(1) else "../../system/hwsupport.txt" in
  let t, errors = load file in
  List.iter (Printf.printf "hwsupport-host: %s: %s\n" file) errors;
  check "the table has no faults" (errors = []);
  check "the table has its lines" (List.length t > 150);
  let pci what (v, d) cls want_status ?kind ?driver () =
    let r = Table.pci t { place = "00:00.0"; vendor = v; device = d; cls; subsystem = "" } in
    check (Printf.sprintf "%s %04x:%04x: %s, not %s" what v d (st want_status) (st r.status)) (r.status = want_status);
    Option.iter (fun k -> check (Printf.sprintf "%s: kind %s, not %s" what k r.kind) (r.kind = k)) kind;
    Option.iter (fun dr -> check (Printf.sprintf "%s: driver %s" what dr) (List.mem dr r.drivers)) driver in
  (* QEMU's *)
  pci "virtio-net" (0x1af4, 0x1000) [ 2; 0; 0 ] Supported ~kind:"network" ~driver:"netd" ();
  pci "virtio-blk" (0x1af4, 0x1001) [ 1; 0; 0 ] Supported ~kind:"storage" ~driver:"vblkd" ();
  pci "virtio-sound" (0x1af4, 0x1059) [ 4; 1; 0 ] Supported ~kind:"sound" ();
  pci "virtio-rng" (0x1af4, 0x1005) [ 0xff; 0; 0 ] Unsupported ();
  pci "std VGA" (0x1234, 0x1111) [ 3; 0; 0 ] Supported ~kind:"display" ~driver:"displayd" ();
  pci "e1000" (0x8086, 0x100e) [ 2; 0; 0 ] Unsupported ~kind:"network" ();
  pci "qemu-xhci" (0x1b36, 0x000d) [ 0x0c; 3; 0x30 ] Supported ~kind:"usb" ~driver:"usbd" ();
  pci "pci-testdev" (0x1b36, 0x0005) [ 0xff; 0; 0 ] Unknown ~kind:"other" ();
  pci "i440FX" (0x8086, 0x1237) [ 6; 0; 0 ] Internal ();
  pci "Q35 AHCI" (0x8086, 0x2922) [ 1; 6; 1 ] Partial ~kind:"storage" ~driver:"ahcid" ();
  (* made-up devices: by their classes *)
  pci "a Wi-Fi card unknown" (0x9999, 0x0001) [ 2; 0x80; 0 ] Unknown ~kind:"wifi" ();
  pci "an Ethernet card unknown" (0x9999, 0x0002) [ 2; 0; 0 ] Unknown ~kind:"network" ();
  pci "an xHCI unknown" (0x9999, 0x0003) [ 0x0c; 3; 0x30 ] Supported ~kind:"usb" ();
  pci "a UHCI" (0x9999, 0x0004) [ 0x0c; 3; 0 ] Unsupported ~kind:"usb" ();
  pci "a PCI bridge" (0x9999, 0x0005) [ 6; 4; 0 ] Internal ();
  pci "a GPU unknown" (0x9999, 0x0006) [ 3; 0; 0 ] Partial ~kind:"display" ();
  pci "an HD Audio controller" (0x9999, 0x0007) [ 4; 3; 0 ] Partial ~kind:"sound" ~driver:"soundd" ();
  pci "no class at all" (0x9999, 0x0008) [ 0x42; 0; 0 ] Unknown ~kind:"other" ();
  (* ranges, vendors and classes together *)
  pci "a Palm" (0x1002, 0x9806) [ 3; 0; 0 ] Partial ~driver:"gpud" ();
  pci "a Palm's id of another class" (0x1002, 0x9806) [ 4; 3; 0 ] Partial ~kind:"sound" ~driver:"soundd" ();
  pci "another Radeon" (0x1002, 0x6798) [ 3; 0; 0 ] Partial ~kind:"display" ();
  pci "an Ivy Bridge host bridge" (0x8086, 0x0154) [ 6; 0; 0 ] Internal ();
  pci "a Gemini Lake GPU" (0x8086, 0x3185) [ 3; 0; 0 ] Partial ~driver:"gpud" ();
  pci "a Skylake host bridge" (0x8086, 0x1904) [ 6; 0; 0 ] Internal ();
  pci "an LPSS I2C" (0x8086, 0x31ac) [ 0x11; 0x80; 0 ] Partial ~kind:"input" ~driver:"i2chid" ();
  pci "an AR9485" (0x168c, 0x0032) [ 2; 0x80; 0 ] Supported ~driver:"athd" ();
  pci "an Atheros of no driver" (0x168c, 0x002b) [ 2; 0x80; 0 ] Unsupported ~kind:"wifi" ();
  (* USB *)
  let usb what ?(vendor = 0x9999) ?(product = 1) ?(dclass = 0) ifs want ?kind () =
    let r = Table.usb t ~vendor ~product ~dclass ~interfaces:ifs in
    check (Printf.sprintf "usb %s: %s, not %s" what (st want) (st r.status)) (r.status = want);
    Option.iter (fun k -> check (Printf.sprintf "usb %s: kind %s, not %s" what k r.kind) (r.kind = k)) kind in
  usb "a keyboard" [ (3, 1, 1) ] Supported ~kind:"input" ();
  usb "a stick" [ (8, 6, 0x50) ] Supported ~kind:"storage" ();
  usb "a camera with a microphone" [ (0x0e, 1, 0); (0x0e, 2, 0); (1, 1, 0); (1, 2, 0) ] Supported ();
  usb "a keyboard with a vendor's interface" [ (3, 1, 1); (0xff, 0, 0) ] Partial ~kind:"input" ();
  usb "a Bluetooth adapter" [ (0xe0, 1, 1); (0xe0, 1, 1) ] Unsupported ();
  usb "a vendor's device" [ (0xff, 0xff, 0xff) ] Unknown ();
  usb "a hub" ~dclass:9 [ (9, 0, 0) ] Supported ~kind:"usb" ();
  usb "an NCM adapter" [ (2, 0x0d, 0); (0x0a, 0, 1) ] Unsupported ~kind:"network" ();
  usb "an RT5370 by its ids" ~vendor:0x148f ~product:0x5370 [ (0xff, 0xff, 0xff) ] Unsupported ~kind:"wifi" ();
  (* HD Audio codecs *)
  (* (vendor and device apart: an i386's int has 31 bits) *)
  let hda (vendor, device) want =
    let r = Table.hda t ~vendor ~device in
    check (Printf.sprintf "hda %04x:%04x: %s, not %s" vendor device (st want) (st r.status)) (r.status = want) in
  hda (0x10ec, 0x0269) Partial; hda (0x10ec, 0x0899) Partial; hda (0x1af4, 0x0022) Supported;
  hda (0x1002, 0xaa01) Unsupported; hda (0x8086, 0x280d) Unsupported; hda (0x1234, 0x5678) Unknown;
  (* ACPI *)
  check "acpi fixed" ((Table.acpi t "fixed").status = Supported);
  check "acpi battery" ((Table.acpi t "PNP0C0A").status = Supported);
  check "acpi unknown" ((Table.acpi t "ABCD0001").status = Unknown);
  (* faults said with their lines *)
  let _, e = parse "pci 1234 display supported - X\n# a comment\n\npci 1:2 dsp supported - X\n\
                    pci 1:2 display fine - X\npci 1:2 display supported -\nusb 03.01.01.07 input supported - X\n\
                    hda 03 sound partial - X\npci 1:5-2 display supported - X\n" in
  check (Printf.sprintf "faults: 7, not %d" (List.length e)) (List.length e = 7);
  check "a fault's line" (List.exists (fun m -> String.starts_with ~prefix:"line 4:" m) e);
  (* the most precise line *)
  let t2, _ = parse "pci 1234:* other supported a Vendor\npci 1234:0010-0020 other partial b Range\n\
                     pci 1234:0015-0016 other unsupported c Narrow\npci 1234:0015 other internal d Device\n\
                     pci 02 network unknown - Class\npci 02.00 network partial e Subclass | its note\n" in
  let name v d cls = match find t2 ~bus:Pci ~vendor:v ~device:d ~cls () with Some e -> e.name | None -> "" in
  check "device over range" (name 0x1234 0x15 [] = "Device");
  check "narrow range over wide" (name 0x1234 0x16 [] = "Narrow");
  check "range over vendor" (name 0x1234 0x11 [] = "Range");
  check "vendor" (name 0x1234 0x99 [] = "Vendor");
  check "subclass over class" (name 0x5678 1 [ 2; 0; 0 ] = "Subclass");
  check "class" (name 0x5678 1 [ 2; 0x80; 0 ] = "Class");
  check "a note" ((match find t2 ~bus:Pci ~vendor:0 ~device:0 ~cls:[ 2; 0 ] () with Some e -> e.note | None -> "") = "its note");
  (* hwinfo's pci.txt *)
  let ps = parse_pci "# bus:dev.fn vendor:device class.subclass.progif subsys irq-line pin BAR0 BAR1\n\
                      00:00.0 8086:1237 06.00.00 1af4:1100 0 0 00000000 00000000\n\
                      00:03.0 1af4:1000 02.00.00 1af4:0001 11 1 0000c001 febf1000\nnonsense\n" in
  check "pci.txt: two functions" (List.length ps = 2);
  check "pci.txt: ids" (match ps with [ _; p ] -> p.vendor = 0x1af4 && p.device = 0x1000 && p.cls = [ 2; 0; 0 ] | _ -> false);
  Printf.printf "hwsupport-host: %d lines, %d failed\n" (List.length t) !failed;
  exit (if !failed = 0 then 0 else 1)
