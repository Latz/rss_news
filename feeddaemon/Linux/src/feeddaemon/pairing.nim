## Pairing: a remote client asks for a token without having one ("pair_request" over HTTP), the user
## allows or denies it on the server (feeddaemonctl or `feeddaemon pair allow <code>`), the client
## collects the token with "pair_poll". Requests live in memory only and expire after 10 minutes.
## Used from the async loop only (HTTP and Unix socket handlers), so no lock is needed.
import std/[json, times, strutils, sequtils]
import ./registry

const
  PairTtlS* = 10 * 60
  MaxPending = 16

type
  PairState* = enum psPending = "pending", psApproved = "approved", psDenied = "denied"
  PairRequest* = object
    id*, appId*, clientName*, ip*, code*: string
    createdAt*: float
    state*: PairState
    token: string

var requests: seq[PairRequest]

proc expire(now: float) =
  requests.keepItIf(now - it.createdAt < PairTtlS)

proc newCode(): string =
  ## 4 digits, unique among the open requests so `pair allow <code>` is unambiguous.
  while true:
    result = align($(parseHexInt(newToken()[0 ..< 8]) mod 10_000), 4, '0')
    var taken = false
    for request in requests:
      if request.code == result: taken = true
    if not taken: return

proc pairRequest*(appId, clientName, ip: string, now = epochTime()): PairRequest =
  ## A new pending request; one per (ip, app): a repeated request replaces the old one.
  if not validTokenTarget(appId): raise newException(ValueError, "invalid app_id")
  expire(now)
  requests.keepItIf(not (it.ip == ip and it.appId == appId))
  if requests.len >= MaxPending: requests.delete(0) # the oldest
  result = PairRequest(id: newToken(), appId: appId, clientName: clientName[0 ..< min(clientName.len, 64)],
                       ip: ip, code: newCode(), createdAt: now, state: psPending)
  requests.add result

proc pairPoll*(id: string, now = epochTime()): tuple[state: string, token: string] =
  ## "pending" | "denied" | "approved" with the token (handed out once, then the request is gone) | "unknown".
  expire(now)
  for index, request in requests:
    if request.id == id:
      result = ($request.state, request.token)
      if request.state != psPending: requests.delete(index)
      return
  ("unknown", "")

proc pairList*(now = epochTime()): JsonNode =
  expire(now)
  result = newJArray()
  for request in requests:
    if request.state == psPending:
      result.add %*{"code": request.code, "app_id": request.appId, "client_name": request.clientName, "ip": request.ip,
                    "age_s": int(now - request.createdAt)}

proc pairAnswer*(code: string, approve: bool, intervalMinutes = DefaultInterval, now = epochTime()): PairRequest =
  ## Allows (creates the token) or denies the pending request with that code; raises ValueError if there is none.
  expire(now)
  for request in requests.mitems:
    if request.code == code and request.state == psPending:
      if approve:
        request.token = createToken(request.appId, intervalMinutes)
        request.state = psApproved
      else: request.state = psDenied
      return request
  raise newException(ValueError, "no open pairing request with code " & code)
