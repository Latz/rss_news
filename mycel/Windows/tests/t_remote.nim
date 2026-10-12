## Externer Daemon: ohne Server heisst ein Transportfehler "daemon not reachable" (der Link faellt dann auf den
## eigenen Abruf zurueck); die Konfiguration fuer den externen Daemon wird gelesen und geschrieben.
import std/[json, os]
import unittest2
import daemonclient
import ../[config, remotedaemon]

suite "Externer feeddaemon":
  test "Kein Server: daemon not reachable":
    let r = remoteCall("http://127.0.0.1:1", "tok", false, %*{"action": "ping"})
    check not r.isOk
    check r.errorText == NotReachable

  test "Config: Remote-Felder round-trippen":
    let path = getTempDir() / ("myzel_cfg_" & $getCurrentProcessId() & ".json")
    var c = defaultConfig()
    check c.feedDaemon == "auto" and c.daemonUrl == "" and not c.daemonInsecure
    c.feedDaemon = "remote"
    c.daemonUrl = "https://feeds.example:8443"
    c.daemonToken = "geheim"
    c.daemonInsecure = true
    saveConfigTo(c, path)
    let d = loadConfigFrom(path)
    check d.feedDaemon == "remote" and d.daemonUrl == c.daemonUrl and d.daemonToken == "geheim" and d.daemonInsecure
    removeFile(path)
