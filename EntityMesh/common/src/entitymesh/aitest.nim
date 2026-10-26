## "Test connection": one cheap authenticated GET (the provider's model list - no tokens are spent) that proves the
## endpoint is reachable, the key is accepted and, as a bonus, that the configured model exists.
import std/[strutils, json, monotimes, times, algorithm]
import feedcore/http
import config

proc apiError(body: string): string =
  ## The provider's own error text out of a JSON error body, shortened; "" when there is none.
  try:
    let root = parseJson(body)
    var message = root{"error"}{"message"}.getStr()
    if message.len == 0: message = root{"error"}.getStr()
    if message.len == 0: message = root{"message"}.getStr()
    if message.len == 0: message = root{"detail"}.getStr()
    result = message.splitLines()[0].strip()
    if result.len > 140: result = result[0 ..< 140] & "…"
  except CatchableError: discard

proc modelIds(provider, body: string): seq[string] =
  ## The usable chat models out of a model-list reply, sorted.
  try:
    let root = parseJson(body)
    if provider == "gemini":
      for message in root{"models"}:
        var ok = false
        for meth in message{"supportedGenerationMethods"}:
          if meth.getStr() == "generateContent": ok = true
        var name = message{"name"}.getStr()
        if name.startsWith("models/"): name = name[7 .. ^1]
        if ok and name.len > 0: result.add name
    else:
      for message in root{"data"}:
        let id = message{"id"}.getStr()
        if id.len == 0: continue
        var skip = false
        for bad in ["embed", "moderation", "whisper", "tts", "dall-e", "transcribe"]:
          if bad in id.toLowerAscii(): skip = true
        if not skip: result.add id
  except CatchableError: discard
  result.sort()

proc testConnection*(config: AiCfg): tuple[msg: string, models: seq[string]] =
  ## Blocking (up to ~10 s); run it off the UI thread. msg is a one-line verdict starting with "OK" or "Failed";
  ## models lists the provider's chat models when the connection works.
  if config.apiKey.len == 0: return ("Failed: no API key entered", @[])
  let base = config.endpoint.strip().strip(leading = false, chars = {'/'})
  if not (base.startsWith("https://") or base.startsWith("http://")):
    return ("Failed: the endpoint must start with https://", @[])
  var url: string
  var hdr: seq[string]
  case config.provider
  of "anthropic":
    url = (if base.endsWith("/v1"): base else: base & "/v1") & "/models?limit=1000"
    hdr = @["x-api-key: " & config.apiKey, "anthropic-version: 2023-06-01"]
  of "gemini":
    url = (if base.contains("/v1"): base else: base & "/v1beta") & "/models?pageSize=1000"
    hdr = @["x-goog-api-key: " & config.apiKey]
  else:                                            # openai, mistral (both: GET {base}/models with a bearer token)
    url = base & "/models"
    hdr = @["Authorization: Bearer " & config.apiKey]
  let started = getMonoTime()
  let session = openSession()
  if session == nil: return ("Failed: could not open an HTTP session", @[])
  defer: closeSession(session)
  try:
    let response = httpRequest(session, "GET", url, 10_000, extraHeaders = hdr)
    let milliseconds = (getMonoTime() - started).inMilliseconds
    case response.statusCode
    of 200:
      let models = modelIds(config.provider, response.body)
      let head = "OK: connected in " & $milliseconds & " ms, " & $models.len & " models"
      if config.model.len == 0: (head & " – pick one", models)
      elif config.model in models: (head & ", the selected one is available", models)
      else: (head & "; '" & config.model & "' is not among them", models)
    of 401, 403:
      let error = apiError(response.body)
      ("Failed: key rejected (HTTP " & $response.statusCode & ")" & (if error.len > 0: " – " & error else: ""), @[])
    of 404: ("Failed: HTTP 404 – check the endpoint", @[])
    else:
      let error = apiError(response.body)
      ("Failed: HTTP " & $response.statusCode & (if error.len > 0: " – " & error else: ""), @[])
  except CatchableError as error:
    ("Failed: " & error.msg, @[])
