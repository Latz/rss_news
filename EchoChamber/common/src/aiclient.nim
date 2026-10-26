## Talks to the AI providers. For now: "Test connection" = fetch the provider's model list on a helper thread
## (the UI thread never waits for the network), answer through `modelsChan` + ueModels.
import std/[json, algorithm, strutils, sequtils]
import feedcore/http
import ./[config, uitypes]
import platform

type
  ModelsResult* = object
    provider*: string
    ok*: bool
    msg*: string              ## shown under the button
    models*: seq[string]      ## sorted alphabetically, no duplicates
  TestArgs = object
    provider, url: string
    headers: seq[string]

var
  modelsChan*: Channel[ModelsResult]
  testThread: Thread[TestArgs]

modelsChan.open()

proc parseModels(body: string): seq[string] =
  ## OpenAI/Anthropic/Mistral: {"data":[{"id":..}]}, Ollama: {"models":[{"name":..}]}
  let j = parseJson(body)
  for (arr, field) in [("data", "id"), ("models", "name")]:
    if j.kind == JObject and j.hasKey(arr) and j[arr].kind == JArray:
      for message in j[arr]:
        if message.kind == JObject and message.hasKey(field) and message[field].kind == JString: result.add message[field].str
  result = result.deduplicate
  result.sort(proc (left, right: string): int = cmp(left.toLowerAscii, right.toLowerAscii))

proc runTest(args: TestArgs) {.thread.} =
  {.cast(gcsafe).}:
    var res = ModelsResult(provider: args.provider)
    try:
      let session = openSession()
      defer: closeSession(session)
      let response = httpRequest(session, "GET", args.url, 15000, extraHeaders = args.headers)
      if response.statusCode in 200 .. 299:
        res.models = parseModels(response.body)
        res.ok = true
        res.msg = "Connected, " & $res.models.len & " models"
      elif response.statusCode == 401 or response.statusCode == 403:
        res.msg = "Rejected (HTTP " & $response.statusCode & "), check the API token"
      else:
        res.msg = "Failed: HTTP " & $response.statusCode
    except CatchableError as e:
      res.msg = "Connection failed: " & e.msg
    modelsChan.send res
    postUi(ueModels)

proc startModelTest*(providerId, token: string) =
  ## One test at a time: the caller must `finishModelTest` the previous one first.
  let provider = aiProviders[providerIndex(providerId)]
  var headers: seq[string]
  if token.len > 0:
    headers.add (if provider.xApiKey: "x-api-key: " & token else: "Authorization: Bearer " & token)
  if provider.xApiKey: headers.add "anthropic-version: 2023-06-01"
  createThread(testThread, runTest, TestArgs(provider: providerId, url: provider.modelsUrl, headers: headers))

proc finishModelTest*(): ModelsResult =
  ## Called on ueModels: the thread has sent its result and is about to exit.
  result = modelsChan.recv()
  joinThread(testThread)

# ---- story titles --------------------------------------------------------------------------------------------
type
  TitleJob* = object
    key*: string              ## cluster id
    headlines*: seq[string]
  TitleResult* = object
    key*, title*, provider*, model*, err*: string
    inTokens*, outTokens*: int64
    ok*: bool                 ## a title (or, with `last`, the end of the run) arrived
    last*: bool               ## final message of a run; after a failure `ok` is false and `err` says why
  TitleArgs = object
    hwnd: int
    provider, model, token: string
    jobs: seq[TitleJob]

var
  titleChan*: Channel[TitleResult]
  titleThread: Thread[TitleArgs]

titleChan.open()

proc titlePrompt*(headlines: seq[string]): string =
  result = "These headlines from different publishers report on one news event:\n"
  for h in headlines: result.add "- " & h & "\n"
  result.add "\nWrite one short, neutral headline (at most 8 words) that names the event, in the same language as the " &
             "headlines. No quotes, no explanation. Answer with the headline only."

proc buildChat*(provider: AiProvider, model, token, prompt: string): tuple[url: string, headers: seq[string], body: string] =
  ## The request that asks `model` one question; each provider speaks its own dialect.
  let msgs = %*[{"role": "user", "content": prompt}]
  result.headers = @["Content-Type: application/json"]
  case provider.id
  of "anthropic":
    result.url = "https://api.anthropic.com/v1/messages"
    result.headers.add "x-api-key: " & token
    result.headers.add "anthropic-version: 2023-06-01"
    result.body = $(%*{"model": model, "max_tokens": 60, "messages": msgs})
  of "ollama":
    result.url = "http://localhost:11434/api/chat"
    result.body = $(%*{"model": model, "stream": false, "messages": msgs, "options": {"num_predict": 60}})
  of "openai":
    result.url = "https://api.openai.com/v1/chat/completions"
    result.headers.add "Authorization: Bearer " & token
    result.body = $(%*{"model": model, "max_completion_tokens": 300, "messages": msgs})   # room for reasoning models
  else:   # mistral
    result.url = "https://api.mistral.ai/v1/chat/completions"
    result.headers.add "Authorization: Bearer " & token
    result.body = $(%*{"model": model, "max_tokens": 60, "messages": msgs})

proc cleanTitle(text: string): string =
  ## First line, without quotation marks or markdown emphasis.
  let line = text.strip.splitLines()[0].multiReplace(("„", ""), ("“", ""), ("”", ""), ("«", ""), ("»", ""), ("\"", ""), ("**", ""))
  result = line.strip(chars = {' ', '*', '#', char(39)})
  if result.len > 100: result = result[0 ..< 100]

proc parseChat*(providerId, body: string): tuple[title: string, inTokens, outTokens: int64] =
  ## Raises on an answer that is not what the provider documents.
  let j = parseJson(body)
  case providerId
  of "anthropic":
    for content in j["content"]:
      if content{"type"}.getStr == "text": result.title = content["text"].getStr; break
    result.inTokens = j{"usage", "input_tokens"}.getBiggestInt(0)
    result.outTokens = j{"usage", "output_tokens"}.getBiggestInt(0)
  of "ollama":
    result.title = j["message"]["content"].getStr
    result.inTokens = j{"prompt_eval_count"}.getBiggestInt(0)
    result.outTokens = j{"eval_count"}.getBiggestInt(0)
  else:
    result.title = j["choices"][0]["message"]["content"].getStr
    result.inTokens = j{"usage", "prompt_tokens"}.getBiggestInt(0)
    result.outTokens = j{"usage", "completion_tokens"}.getBiggestInt(0)
  result.title = cleanTitle(result.title)

proc runTitles(args: TitleArgs) {.thread.} =
  {.cast(gcsafe).}:
    proc post(response: TitleResult) =
      titleChan.send response
      postUi(ueTitles)
    let provider = aiProviders[providerIndex(args.provider)]
    var failure = ""
    try:
      let session = openSession()
      defer: closeSession(session)
      for job in args.jobs:
        let request = buildChat(provider, args.model, args.token, titlePrompt(job.headlines))
        let response = httpRequest(session, "POST", request.url, 30000, extraHeaders = request.headers, reqBody = request.body)
        if response.statusCode notin 200 .. 299:
          failure = (if response.statusCode in [401, 403]: "Rejected (HTTP " & $response.statusCode & "), check the API token"
                     else: "HTTP " & $response.statusCode & " from " & provider.label)
          break
        let chat = parseChat(args.provider, response.body)
        if chat.title.len == 0: continue
        post TitleResult(key: job.key, title: chat.title, provider: args.provider, model: args.model,
                         inTokens: chat.inTokens, outTokens: chat.outTokens, ok: true)
    except CatchableError as e:
      failure = "Titles failed: " & e.msg
    post TitleResult(ok: failure.len == 0, err: failure, last: true)

proc startTitles*(providerId, model, token: string, jobs: seq[TitleJob]) =
  ## One run at a time: the caller waits for the `last` message and then calls `finishTitles`.
  createThread(titleThread, runTitles, TitleArgs(provider: providerId, model: model, token: token, jobs: jobs))

proc pollTitle*(): tuple[dataAvailable: bool, msg: TitleResult] =
  titleChan.tryRecv()

proc finishTitles*() = joinThread(titleThread)
