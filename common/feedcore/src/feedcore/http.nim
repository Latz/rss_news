## Picks the HTTP transport backend at compile time. Both backends are modules
## the program provides and puts on the path with --path:
##   Windows:     `winhttp_backend`  (rss_news/common/Windows/winhttp: WinHTTP, system
##                certificate store and proxy, keep-alive pooling)
##   elsewhere:   `stdhttp_backend`  (e.g. MidashiGawa/Wayland/src/desktopticker:
##                std/httpclient, needs -d:ssl)
## Both provide HttpSession, openSession, closeSession, httpGet, HttpResponse,
## TransportError and DefaultUserAgent.

when defined(windows):
  import winhttp_backend
  export winhttp_backend
else:
  import stdhttp_backend
  export stdhttp_backend
