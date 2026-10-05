# winhttp

WinHTTP client for Windows (`winhttp_backend`): `openSession`, `httpGet`,
`httpRequest`, `httpPostJson`, proxy support, conditional requests, gzip/deflate/br
via `feedcore/compression`. It is the Windows transport backend of
`feedcore/http`, which imports it by name on Windows; programs put it on the path
with `--path:"../../../common/Windows/winhttp/src"` (and feedcore too).
