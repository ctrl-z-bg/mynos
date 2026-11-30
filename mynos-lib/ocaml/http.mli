(** HTTP/1.1 clients, over the network service ({!Net}): [http://] and
    [https://] (TLS in netd, {!Net.Connect_tls}).

    {[
      let r = Http.get "https://example.com/";;
      r.Http.status;;                         (* 200 *)
      Http.header "content-type" r;;
      let r = Http.post ~headers:[ "content-type", "application/json" ]
          ~body:{|{"q": 1}|} "https://httpbin.org/post";;
    ]}

    One connection per request ([Connection: close]). The body of the
    answer is decoded from chunked transfer, not decompressed (the request
    asks for none). Redirects (301, 302, 303, 307, 308) are followed, at
    most [redirects] of them (5 by default; 0: the redirect itself is the
    answer): 303, and 301 or 302 after a POST, become a GET without a
    body, 307 and 308 repeat the request; [Authorization],
    [Proxy-Authorization], [Cookie] and [x-api-key] are not sent to
    another host than the one they were given for (GitHub's release
    assets, for instance, answer from another host). *)

type response = {
  status : int;                         (** 200, 404... *)
  reason : string;                      (** ["OK"] *)
  headers : (string * string) list;     (** names in lower case *)
  body : string;
}

exception Error of string
(** A bad URL, the network's error (["host not found"], ["TLS: bad
    certificate: ..."], ["timeout"]...), or an answer that is not HTTP. *)

val request :
  ?net:Net.t -> ?meth:string -> ?headers:(string * string) list ->
  ?body:string -> ?timeout:int -> ?redirects:int -> string -> response
(** [request url]: [meth] is ["GET"] by default, or ["POST"] with a
    [body]. [timeout] (ms, default 30000) bounds each wait for the server;
    the connection, with its TLS handshake, waits at most 20 s (netd).
    [Host], [User-Agent], [Content-Length] and [Connection] are added
    unless given in [headers]. *)

val get : ?net:Net.t -> ?headers:(string * string) list -> ?timeout:int ->
  ?redirects:int -> string -> response

val post : ?net:Net.t -> ?headers:(string * string) list -> ?timeout:int ->
  ?redirects:int -> body:string -> string -> response

val header : string -> response -> string option
(** A header of the answer (the name in any case). *)

val resolve : string -> string -> string
(** [resolve url location]: the URL a [Location] header names, from the
    URL that answered (absolute, [//host/...], [/...], or relative). *)

val parse_url : string -> bool * string * int * string
(** [(tls, host, port, path)]. @raise Error for another scheme. *)

val parse_response : string -> response
(** The bytes of a whole answer. @raise Error if they are not HTTP. *)
