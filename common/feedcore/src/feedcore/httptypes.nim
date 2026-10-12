## Types common to all HTTP transport backends (winhttp.nim, stdhttp.nim).

import std/tables

const MaxResponseBytes* = 16 * 1024 * 1024 ## largest response body (as sent, before decompression) a backend reads

type
  TransportError* = object of CatchableError
    ## Raised ONLY for transport-level failures (DNS/connect/TLS/timeout);
    ## an HTTP status such as 404 or 503 is a normal HttpResponse.

  HttpResponse* = object
    statusCode*: int
    headers*: Table[string, string] # keys lowercased; last-wins on duplicate
    permanentUrl*: string           # set by httpGet when the request ended (200/304) after a chain of
                                    # permanent redirects (301/308) from the start: the URL to ask directly
                                    # next time. "" = none, or the backend cannot tell (std/httpclient)
    body*: string                   # raw bytes, already decompressed
                                    # (gzip/deflate/br -- see compression.nim)
                                    # per Content-Encoding; NOT charset-
                                    # transcoded -- see charset.nim
