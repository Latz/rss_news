## Asking an external feeddaemon (Linux, over HTTP) for a token instead of copying one by hand:
##   1. pairStart sends pair_request without a token; the daemon answers a 4-digit code
##   2. the program shows the code; the user allows the request on the server (feeddaemonctl or `feeddaemon pair allow <code>`)
##   3. pairCheck every few seconds until the state is "approved" (then `token` is set, handed out only once),
##      "denied" or "expired" (10 minutes, or the daemon restarted)
## Both block on the network: call them from a background thread. feedremote.remoteCall fits as `call`.
import std/json

type
  PairCall* = proc (url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.}
    ## The program's remoteCall (same signature as feedbackend.RemoteCall); called with an empty token.
  PairStart* = tuple[requestId, code, error: string]
  PairCheck* = tuple[state, token, error: string]

proc pairStart*(call: PairCall, url: string, insecure: bool, appId, clientName: string): PairStart =
  ## error is "" on success.
  let reply = call(url, "", insecure, %*{"action": "pair_request", "app_id": appId, "client_name": clientName})
  if not reply{"ok"}.getBool():
    let error = reply{"error"}.getStr("no answer")
    # a daemon without pairing asks for a token (401) or, with API codes, does not know the action
    let tooOld = reply{"code"}.getStr() in ["unauthorized", "unknown_action"] or error == "invalid or missing token"
    return ("", "", if tooOld: "this feeddaemon is too old for access requests" else: error)
  (reply{"request_id"}.getStr(), reply{"code"}.getStr(), "")

proc pairCheck*(call: PairCall, url: string, insecure: bool, requestId: string): PairCheck =
  ## state: "pending" | "approved" (token set) | "denied" | "expired" | "error" (error set; worth retrying)
  let reply = call(url, "", insecure, %*{"action": "pair_poll", "request_id": requestId})
  if reply{"ok"}.getBool():
    return (reply{"state"}.getStr(), reply{"token"}.getStr(), "")
  let error = reply{"error"}.getStr("no answer")
  if reply{"code"}.getStr() == "not_found" or error == "unknown or expired pairing request": ("expired", "", "")
  else: ("error", "", error)
