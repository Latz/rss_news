## Types common to all HTTP transport backends (winhttp.nim, stdhttp.nim).

import std/tables

type
  TransportError* = object of CatchableError
    ## Raised ONLY for transport-level failures (DNS/connect/TLS/timeout);
    ## an HTTP status such as 404 or 503 is a normal HttpResponse.

  HttpResponse* = object
    statusCode*: int
    headers*: Table[string, string] # keys lowercased; last-wins on duplicate
    body*: string                   # raw bytes, already decompressed
                                    # (gzip/deflate/br -- see compression.nim)
                                    # per Content-Encoding; NOT charset-
                                    # transcoded -- see charset.nim
