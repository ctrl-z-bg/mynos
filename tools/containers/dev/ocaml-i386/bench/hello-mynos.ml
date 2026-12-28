let () = print_endline "hello from native OCaml 5.5 on MyNOS i386"
let rec fib n = if n < 2 then n else fib (n-1) + fib (n-2)
let () = Printf.printf "fib 27 = %d, sqrt 2 = %.6f\n" (fib 27) (sqrt 2.0)
let () = Gc.full_major (); print_endline "gc ok"
let () = try failwith "boom" with Failure s -> Printf.printf "caught %s\n" s
