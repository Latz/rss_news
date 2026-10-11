## One blocking chat-completion round trip to the configured provider: system prompt + user text in, the model's text
## out. Anthropic (Messages API), Gemini (generateContent) and the OpenAI-style /chat/completions of OpenAI, Mistral and
## compatible servers. Run it off the UI thread.
import std/[strutils, json]
import winhttp_backend, feedcore/httptypes
import config

type
  AiError* = object of CatchableError
  AiUsage* = object
    inTok*, outTok*: int

var lastUsage*: AiUsage          ## tokens of the most recent successful complete() (only the worker thread calls it)

const
  RequestTimeoutMs = 90_000
  MaxOutputTokens = 4096

proc apiMessage(body: string): string =
  try:
    let root = parseJson(body)
    var m = root{"error"}{"message"}.getStr()
    if m.len == 0: m = root{"error"}.getStr()
    if m.len == 0: m = root{"message"}.getStr()
    result = m.splitLines()[0].strip()
    if result.len > 160: result = result[0 ..< 160] & "…"
  except CatchableError: discard

proc extractJson*(text: string): JsonNode =
  ## The first JSON object in a model reply (which may be wrapped in prose or a code fence).
  let a = text.find('{')
  let b = text.rfind('}')
  if a < 0 or b <= a: raise newException(AiError, "the reply holds no JSON")
  try: result = parseJson(text[a .. b])
  except CatchableError: raise newException(AiError, "the reply is not valid JSON")

proc complete*(c: AiCfg, system, user: string): string =
  let base = c.endpoint.strip().strip(leading = false, chars = {'/'})
  var url: string
  var hdr = @["Content-Type: application/json"]
  var body: JsonNode
  case c.provider
  of "anthropic":
    url = (if base.endsWith("/v1"): base else: base & "/v1") & "/messages"
    hdr.add ["x-api-key: " & c.apiKey, "anthropic-version: 2023-06-01"]
    body = %*{"model": c.model, "max_tokens": MaxOutputTokens, "temperature": 0, "system": system,
              "messages": [{"role": "user", "content": user}]}
  of "gemini":
    url = (if base.contains("/v1"): base else: base & "/v1beta") & "/models/" & c.model & ":generateContent"
    hdr.add "x-goog-api-key: " & c.apiKey
    body = %*{"systemInstruction": {"parts": [{"text": system}]},
              "contents": [{"role": "user", "parts": [{"text": user}]}],
              "generationConfig": {"temperature": 0, "responseMimeType": "application/json"}}
  else:                                            # openai, mistral
    url = base & "/chat/completions"
    hdr.add "Authorization: Bearer " & c.apiKey
    body = %*{"model": c.model, "temperature": 0,
              "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}]}
  let session = openSession()
  if session == nil: raise newException(AiError, "could not open an HTTP session")
  defer: closeSession(session)
  var r: HttpResponse
  try: r = httpRequest(session, "POST", url, RequestTimeoutMs, extraHeaders = hdr, reqBody = $body)
  except CatchableError as e: raise newException(AiError, e.msg)
  if r.statusCode != 200:
    let m = apiMessage(r.body)
    raise newException(AiError, "HTTP " & $r.statusCode & (if m.len > 0: " – " & m else: ""))
  try:
    let root = parseJson(r.body)
    lastUsage = AiUsage()
    case c.provider
    of "anthropic":
      for part in root["content"]:
        if part{"type"}.getStr() == "text": result.add part{"text"}.getStr()
      lastUsage = AiUsage(inTok: root{"usage"}{"input_tokens"}.getInt(), outTok: root{"usage"}{"output_tokens"}.getInt())
    of "gemini":
      for part in root["candidates"][0]["content"]["parts"]: result.add part{"text"}.getStr()
      let u = root{"usageMetadata"}                # thinking tokens are billed as output
      lastUsage = AiUsage(inTok: u{"promptTokenCount"}.getInt(),
                          outTok: u{"candidatesTokenCount"}.getInt() + u{"thoughtsTokenCount"}.getInt())
    else:
      result = root["choices"][0]["message"]["content"].getStr()
      lastUsage = AiUsage(inTok: root{"usage"}{"prompt_tokens"}.getInt(), outTok: root{"usage"}{"completion_tokens"}.getInt())
  except CatchableError: raise newException(AiError, "unexpected reply format")
  if result.len == 0: raise newException(AiError, "empty reply")
