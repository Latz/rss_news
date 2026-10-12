import std/[json, strutils]
import unittest2
import ../src/echochamber/[aiclient, config]

suite "ai chat dialects":
  test "requests carry model, prompt and the right auth":
    for id in ["anthropic", "openai", "mistral", "ollama"]:
      let p = aiProviders[providerIndex(id)]
      let rq = buildChat(p, "m1", "TOKEN", titlePrompt(@["a", "b"]))
      check parseJson(rq.body)["model"].getStr == "m1"
      check "- a" in rq.body
      check ("TOKEN" in rq.headers.join) == (id != "ollama")
    check "x-api-key: TOKEN" in buildChat(aiProviders[providerIndex("anthropic")], "m", "TOKEN", "q").headers
    check "Authorization: Bearer TOKEN" in buildChat(aiProviders[providerIndex("mistral")], "m", "TOKEN", "q").headers
  test "answers are read with their token counts":
    let a = parseChat("anthropic", """{"content":[{"type":"text","text":"\"Gipfel in Rom\"\nmehr"}],"usage":{"input_tokens":50,"output_tokens":7}}""")
    check a.title == "Gipfel in Rom" and a.inTokens == 50 and a.outTokens == 7
    let o = parseChat("openai", """{"choices":[{"message":{"content":"Titel eins"}}],"usage":{"prompt_tokens":41,"completion_tokens":5}}""")
    check o.title == "Titel eins" and o.inTokens == 41 and o.outTokens == 5
    let m = parseChat("mistral", """{"choices":[{"message":{"content":"Titel zwei"}}],"usage":{"prompt_tokens":3,"completion_tokens":2}}""")
    check m.title == "Titel zwei" and m.inTokens == 3
    let l = parseChat("ollama", """{"message":{"content":"Titel drei"},"prompt_eval_count":30,"eval_count":9}""")
    check l.title == "Titel drei" and l.inTokens == 30 and l.outTokens == 9
    expect CatchableError: discard parseChat("openai", """{"error":"x"}""")
