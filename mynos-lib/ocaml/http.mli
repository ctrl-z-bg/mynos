(** HTTP/1.1 clients, over the network service ({!Net}): [http://] and
    [https://] (TLS in netd, {!Net.Connect_tls}).

    {[
      let r = Http.get "https://example.com/";;
      r.Http.status;;                         (* 200 *)
      Http.header "content-type" r;;
      let r = Http.post ~headers:[ "content-type", "application/json" ]
          ~body:{|{"q": 1}|} "https://httpbin.org/post";;
    ]}

    A connection is kept open after an answer whose end was known, and the
    next request to the same server (scheme, host, port) uses it. Per
    server, at most 6 connections (as browsers, for HTTP/1.1), opened
    together when requests come together (netd carries them at once): a
    request waits for a free connection rather than open a seventh. At
    most 16 are kept idle, shared by the program's threads; one the server had
    closed is replaced, the request sent again on a new one. [Connection: close] in [headers]
    asks for one connection for the request. The body of the answer is
    decoded from chunked transfer, not decompressed (the request asks for
    none). Redirects (301, 302, 303, 307, 308) are followed, at
    most [redirects] of them (5 by default; 0: the redirect itself is the
    answer, as a browser that follows them itself asks): 303, and 301 or
    302 after a POST, become a GET without a body, 307 and 308 repeat the
    request; [Authorization], [Proxy-Authorization], [Cookie] and
    [x-api-key] are not sent to another host than the one they were given
    for (GitHub's release assets, for instance, answer from another
    host). [max_body] and [stream] apply to each answer, a redirect's
    too. *)

type response = {
  status : int;                         (** 200, 404... *)
  reason : string;                      (** ["OK"] *)
  headers : (string * string) list;     (** names in lower case *)
  body : string;
  truncated : bool;                     (** its body cut at [max_body]: the rest not read *)
}

exception Error of string
(** A bad URL, the network's error (["host not found"], ["TLS: bad
    certificate: ..."], ["timeout"]...), or an answer that is not HTTP. *)

val request :
  ?net:Net.t -> ?meth:string -> ?headers:(string * string) list ->
  ?body:string -> ?timeout:int -> ?max_body:int ->
  ?stream:(int -> (string * string) list -> (string -> unit) option) ->
  ?redirects:int -> string -> response
(** [request url]: [meth] is ["GET"] by default, or ["POST"] with a
    [body]. [timeout] (ms, default 30000) bounds each wait for the server;
    the connection, with its TLS handshake, waits at most 20 s (netd).
    [Host], [User-Agent] and [Content-Length] are added unless given in
    [headers]. Past [max_body] bytes (the head's too) the answer is not
    read further: [truncated], its body what came. [stream status headers],
    asked once the head is in: a writer that takes the body as it comes (a
    download; the response's body then empty, [truncated] if the
    connection ended before the body did), or None. *)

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

val parse_response : ?truncated:bool -> string -> response
(** The bytes of a whole answer. @raise Error if they are not HTTP. *)
