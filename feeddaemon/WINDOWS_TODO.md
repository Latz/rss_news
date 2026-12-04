# Windows: what is still to be run

Done on Windows on 2026-11-23: `nimble test`, `nimble testpy`, the client tests (incl. test_push_win), the rebuild of
the apps, and the live push checks against a Linux daemon (test daemon on pascal, a client through feedlink as the
apps use it): a new article arrived ~0.5 s after the daemon fetched it, over http and over https with a self-signed
certificate and "insecure"; after a daemon restart the stream was open again within 2 s; the process exited at once
with the stream open. Delete this file once the point below is done.

## Install the service
The installed service (`C:\Users\latz\FeedDaemon\feeddaemon.exe`) is the build of Nov 3: it lacks the first-run fixes
and the step-wise prune. The new exes wait in `C:\Users\latz\FeedDaemon\new\`; run elevated (confirm the UAC prompt):

    Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','C:\Users\latz\FeedDaemon\new\update-service.ps1'

It stops the service, keeps `.bak-<date>` copies, copies both exes and starts it again; log in `new\update-service.log`.

## Noticed, not done
Without "insecure", a self-signed certificate makes the app fall back to built-in fetching with the text
"daemon not found" instead of "certificate not trusted" (`feedremote.transportReason` exists, but the AutoBackend
status uses `friendlyError`).
