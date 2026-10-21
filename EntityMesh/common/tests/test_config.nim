import std/[os, json]
import unittest2
import entitymesh/config

let dir = getTempDir() / "entitymesh_test_config"
putEnv("ENTITYMESH_DATA", dir)
putEnv("ENTITYMESH_FEEDDAEMON", "")

proc reset() =
  removeDir(dir)
  createDir(dir)

suite "settings":
  test "defaults when there is no file; the first load writes one":
    reset()
    let s = loadSettings()
    check s.glass and s.glassAlpha < 0
    check s.refreshMinutes == 15 and s.maxAgeDays == 30 and s.useDaemon
    check fileExists(dir / "settings.json")

  test "glass keys round-trip and leave the other keys alone":
    reset()
    writeFile(dir / "settings.json", """{"refreshMinutes": 5, "maxAgeDays": 10, "feedDaemon": "never"}""")
    saveGlass(false, 0.5)
    let raw = parseJson(readFile(dir / "settings.json"))
    check raw["feedDaemon"].getStr == "never" and raw["refreshMinutes"].getInt == 5
    let s = loadSettings()
    check not s.glass and abs(s.glassAlpha - 0.5) < 1e-9
    check not s.useDaemon and s.refreshMinutes == 5

  test "seenUntil round-trips and leaves the other keys alone":
    reset()
    check loadSettings().seenUntil == 0
    saveTheme(2)
    saveSeenUntil(1_800_000_000)
    let s = loadSettings()
    check s.seenUntil == 1_800_000_000 and s.theme == 2

  test "the view (types, relations, list order) round-trips; without it the defaults apply":
    reset()
    check not loadSettings().viewSaved
    saveView(@["ORG", "AUTHOR"], @["COOPERATION"], true)
    saveSeenUntil(5)
    let s = loadSettings()
    check s.viewSaved and s.types == @["ORG", "AUTHOR"] and s.rels == @["COOPERATION"] and s.listRise
    check s.seenUntil == 5
    saveView(@[], @[], false)
    let e = loadSettings()
    check e.viewSaved and e.types.len == 0 and not e.listRise   # everything switched off is a choice, too

  test "out-of-range or odd values are clamped / ignored":
    reset()
    saveGlass(true, 7.0)
    check loadSettings().glassAlpha == 1.0
    saveGlass(true, 0.01)
    check loadSettings().glassAlpha == 0.25
    writeFile(dir / "settings.json", "not json")
    let s = loadSettings()
    check s.glass and s.glassAlpha < 0
    writeFile(dir / "settings.json", """{"glassAlpha": -3, "glass": "yes"}""")
    check loadSettings().glassAlpha < 0
  removeDir(dir)

suite "ai models":
  test "the model list is remembered per provider and leaves the other keys alone":
    let dir = getTempDir() / "em_ai_models_test"
    removeDir(dir)
    putEnv("ENTITYMESH_DATA", dir)
    saveAiModels("mistral", @["a-large", "b-small"])
    saveAi(AiCfg(enabled: true, provider: "mistral", endpoint: "https://x", model: "b-small", apiKey: "k"))
    check loadAiModels("mistral") == @["a-large", "b-small"]
    check loadAiModels("gemini").len == 0
    let c = loadAi()
    check c.model == "b-small" and c.apiKey == "k" and c.enabled
    removeDir(dir)
