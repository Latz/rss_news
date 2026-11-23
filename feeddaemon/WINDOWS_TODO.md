# Windows: what is still to be run

Done on Windows on 2026-11-23: `nimble test` (test_pipe), `nimble testpy` (test_robust, test_polite), the client tests
(test_selection, test_link, test_push, test_remote, test_adapters, and test_push_win against a local SSE server), and the
build of all 14 apps that use the client library. Delete this file once the points below are checked.

## Push from an external daemon, live
`test_push_win.nim` covers the WinHTTP thread over plain http against a local SSE server (connect with token and
after_id, event -> newsEvent, reconnect after a dropped stream from the last `id:`, close while blocked < 1.5 s).
Still to check with a real app and the Linux daemon (setting "external daemon", URL and token):
- A new article in a subscribed feed shows up within seconds, not at the next poll.
- Stop the Linux daemon and start it again. The app reconnects after 5 s to 5 min.
- https with a self-signed certificate and "insecure" switched on.

## Install and rebuild
- Install the Windows service again (UAC script): it still runs without the first-run fixes and the step-wise prune.
- Rebuild the apps (the exes are from Nov 2..23, none has push from an external daemon), then do the live checks above.
