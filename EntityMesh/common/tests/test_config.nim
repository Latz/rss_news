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
    let settings = loadSettings()
    check settings.glass and settings.glassAlpha < 0
    check settings.refreshMinutes == 15 and settings.maxAgeDays == 30 and settings.useDaemon
    check fileExists(dir / "settings.json")

  test "an external feeddaemon (feedDaemon remote)":
    reset()
    writeFile(dir / "settings.json", """{"feedDaemon": "remote", "daemonUrl": "192.168.0.26:8766/rpc/", "daemonToken": " AbC ",
      "daemonInsecure": true}""")
    var settings = loadSettings()
    check settings.daemonRemote and settings.useDaemon and settings.daemonInsecure
    check settings.daemonUrl == "http://192.168.0.26:8766" and settings.daemonToken == "AbC"
    writeFile(dir / "settings.json", """{"feedDaemon": "remote"}""")              # no address: the local way
    check not loadSettings().daemonRemote
    writeFile(dir / "settings.json", """{"feedDaemon": "auto", "daemonUrl": "http://x:1"}""")   # only "remote" uses it
    check not loadSettings().daemonRemote

  test "glass keys round-trip and leave the other keys alone":
    reset()
    writeFile(dir / "settings.json", """{"refreshMinutes": 5, "maxAgeDays": 10, "feedDaemon": "never"}""")
    saveGlass(false, 0.5)
    let raw = parseJson(readFile(dir / "settings.json"))
    check raw["feedDaemon"].getStr == "never" and raw["refreshMinutes"].getInt == 5
    let settings = loadSettings()
    check not settings.glass and abs(settings.glassAlpha - 0.5) < 1e-9
    check not settings.useDaemon and settings.refreshMinutes == 5

  test "seenUntil round-trips and leaves the other keys alone":
    reset()
    check loadSettings().seenUntil == 0
    saveTheme(2)
    saveSeenUntil(1_800_000_000)
    let settings = loadSettings()
    check settings.seenUntil == 1_800_000_000 and settings.theme == 2

  test "the view (types, relations, list order) round-trips; without it the defaults apply":
    reset()
    check not loadSettings().viewSaved
    saveView(@["ORG", "AUTHOR"], @["COOPERATION"], true)
    saveSeenUntil(5)
    let settings = loadSettings()
    check settings.viewSaved and settings.types == @["ORG", "AUTHOR"] and settings.rels == @["COOPERATION"] and settings.listRise
    check settings.seenUntil == 5
    saveView(@[], @[], false)
    let emptySettings = loadSettings()
    check emptySettings.viewSaved and emptySettings.types.len == 0 and not emptySettings.listRise   # everything switched off is a choice, too

  test "out-of-range or odd values are clamped / ignored":
    reset()
    saveGlass(true, 7.0)
    check loadSettings().glassAlpha == 1.0
    saveGlass(true, 0.01)
    check loadSettings().glassAlpha == 0.25
    writeFile(dir / "settings.json", "not json")
    let settings = loadSettings()
    check settings.glass and settings.glassAlpha < 0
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
    let ai = loadAi()
    check ai.model == "b-small" and ai.apiKey == "k" and ai.enabled
    removeDir(dir)
