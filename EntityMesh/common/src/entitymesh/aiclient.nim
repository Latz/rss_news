## One blocking chat-completion round trip to the configured provider: system prompt + user text in, the model's text
## out. Anthropic (Messages API), Gemini (generateContent) and the OpenAI-style /chat/completions of OpenAI, Mistral and
## compatible servers. Run it off the UI thread.
import std/[strutils, json]
import feedcore/[http, httptypes]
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
    var message = root{"error"}{"message"}.getStr()
    if message.len == 0: message = root{"error"}.getStr()
    if message.len == 0: message = root{"message"}.getStr()
    result = message.splitLines()[0].strip()
    if result.len > 160: result = result[0 ..< 160] & "…"
  except CatchableError: discard

proc extractJson*(text: string): JsonNode =
  ## The first JSON object in a model reply (which may be wrapped in prose or a code fence).
  let first = text.find('{')
  let last = text.rfind('}')
  if first < 0 or last <= first: raise newException(AiError, "the reply holds no JSON")
  try: result = parseJson(text[first .. last])
  except CatchableError: raise newException(AiError, "the reply is not valid JSON")

proc complete*(config: AiCfg, system, user: string): string =
  let base = config.endpoint.strip().strip(leading = false, chars = {'/'})
  var url: string
  var hdr = @["Content-Type: application/json"]
  var body: JsonNode
  case config.provider
  of "anthropic":
    url = (if base.endsWith("/v1"): base else: base & "/v1") & "/messages"
    hdr.add ["x-api-key: " & config.apiKey, "anthropic-version: 2023-06-01"]
    body = %*{"model": config.model, "max_tokens": MaxOutputTokens, "temperature": 0, "system": system,
              "messages": [{"role": "user", "content": user}]}
  of "gemini":
    url = (if base.contains("/v1"): base else: base & "/v1beta") & "/models/" & config.model & ":generateContent"
    hdr.add "x-goog-api-key: " & config.apiKey
    body = %*{"systemInstruction": {"parts": [{"text": system}]},
              "contents": [{"role": "user", "parts": [{"text": user}]}],
              "generationConfig": {"temperature": 0, "responseMimeType": "application/json"}}
  else:                                            # openai, mistral
    url = base & "/chat/completions"
    hdr.add "Authorization: Bearer " & config.apiKey
    body = %*{"model": config.model, "temperature": 0,
              "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}]}
  let session = openSession()
  if session == nil: raise newException(AiError, "could not open an HTTP session")
  defer: closeSession(session)
  var response: HttpResponse
  try: response = httpRequest(session, "POST", url, RequestTimeoutMs, extraHeaders = hdr, reqBody = $body)
  except CatchableError as e: raise newException(AiError, e.msg)
  if response.statusCode != 200:
    let message = apiMessage(response.body)
    raise newException(AiError, "HTTP " & $response.statusCode & (if message.len > 0: " – " & message else: ""))
  try:
    let root = parseJson(response.body)
    lastUsage = AiUsage()
    case config.provider
    of "anthropic":
      for part in root["content"]:
        if part{"type"}.getStr() == "text": result.add part{"text"}.getStr()
      lastUsage = AiUsage(inTok: root{"usage"}{"input_tokens"}.getInt(), outTok: root{"usage"}{"output_tokens"}.getInt())
    of "gemini":
      for part in root["candidates"][0]["content"]["parts"]: result.add part{"text"}.getStr()
      let usage = root{"usageMetadata"}                # thinking tokens are billed as output
      lastUsage = AiUsage(inTok: usage{"promptTokenCount"}.getInt(),
                          outTok: usage{"candidatesTokenCount"}.getInt() + usage{"thoughtsTokenCount"}.getInt())
    else:
      result = root["choices"][0]["message"]["content"].getStr()
      lastUsage = AiUsage(inTok: root{"usage"}{"prompt_tokens"}.getInt(), outTok: root{"usage"}{"completion_tokens"}.getInt())
  except CatchableError: raise newException(AiError, "unexpected reply format")
  if result.len == 0: raise newException(AiError, "empty reply")
