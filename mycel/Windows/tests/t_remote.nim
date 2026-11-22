## Externer Daemon: ohne Server heisst ein Transportfehler "daemon not reachable" (der Link faellt dann auf den
## eigenen Abruf zurueck); die Konfiguration fuer den externen Daemon wird gelesen und geschrieben.
import std/[json, os]
import unittest2
import daemonclient
import ../config
import feedremote

suite "Externer feeddaemon":
  test "Kein Server: daemon not reachable":
    let reply = remoteCall("http://127.0.0.1:1", "tok", false, %*{"action": "ping"})
    check not reply.isOk
    check reply.errorText == NotReachable

  test "Config: Remote-Felder round-trippen":
    let path = getTempDir() / ("myzel_cfg_" & $getCurrentProcessId() & ".json")
    var config = defaultConfig()
    check config.feedDaemon == "auto" and config.daemonUrl == "" and not config.daemonInsecure
    config.feedDaemon = "remote"
    config.daemonUrl = "https://feeds.example:8443"
    config.daemonToken = "geheim"
    config.daemonInsecure = true
    saveConfigTo(config, path)
    let loaded = loadConfigFrom(path)
    check loaded.feedDaemon == "remote" and loaded.daemonUrl == config.daemonUrl and loaded.daemonToken == "geheim" and loaded.daemonInsecure
    removeFile(path)
