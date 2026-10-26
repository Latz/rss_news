import std/[json, strutils]
import unittest2
import ../src/[aiclient, config]

suite "ai chat dialects":
  test "requests carry model, prompt and the right auth":
    for id in ["anthropic", "openai", "mistral", "ollama"]:
      let provider = aiProviders[providerIndex(id)]
      let request = buildChat(provider, "m1", "TOKEN", titlePrompt(@["a", "b"]))
      check parseJson(request.body)["model"].getStr == "m1"
      check "- a" in request.body
      check ("TOKEN" in request.headers.join) == (id != "ollama")
    check "x-api-key: TOKEN" in buildChat(aiProviders[providerIndex("anthropic")], "m", "TOKEN", "q").headers
    check "Authorization: Bearer TOKEN" in buildChat(aiProviders[providerIndex("mistral")], "m", "TOKEN", "q").headers
  test "answers are read with their token counts":
    let anthropic = parseChat("anthropic", """{"content":[{"type":"text","text":"\"Gipfel in Rom\"\nmehr"}],"usage":{"input_tokens":50,"output_tokens":7}}""")
    check anthropic.title == "Gipfel in Rom" and anthropic.inTokens == 50 and anthropic.outTokens == 7
    let openai = parseChat("openai", """{"choices":[{"message":{"content":"Titel eins"}}],"usage":{"prompt_tokens":41,"completion_tokens":5}}""")
    check openai.title == "Titel eins" and openai.inTokens == 41 and openai.outTokens == 5
    let mistral = parseChat("mistral", """{"choices":[{"message":{"content":"Titel zwei"}}],"usage":{"prompt_tokens":3,"completion_tokens":2}}""")
    check mistral.title == "Titel zwei" and mistral.inTokens == 3
    let ollama = parseChat("ollama", """{"message":{"content":"Titel drei"},"prompt_eval_count":30,"eval_count":9}""")
    check ollama.title == "Titel drei" and ollama.inTokens == 30 and ollama.outTokens == 9
    expect CatchableError: discard parseChat("openai", """{"error":"x"}""")
