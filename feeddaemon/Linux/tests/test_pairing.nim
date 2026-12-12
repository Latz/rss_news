discard """
  matrix: "-d:debug; -d:release"
"""
## Unit tests of pairing.nim: a request stays pending until answered, the token is handed out exactly
## once, denied and expired requests end, one request per (ip, app). Run from the project directory:
##   nim c -r tests/test_pairing.nim
import unittest2
import std/[os, json]
import feeddaemon/[registry, pairing]

let dir = getTempDir() / ("feeddaemon_pair_" & $getCurrentProcessId())
removeDir(dir)
putEnv("FEEDDAEMON_DATA", dir)   # createToken writes registry.json here

suite "pairing":
  test "allow: pending until answered, token handed out once and valid":
    let request = pairRequest("newsboard", "laptop", "192.168.0.27", now = 1000.0)
    check request.code.len == 4
    check pairPoll(request.id, now = 1001.0).state == "pending"
    check pairList(now = 1001.0).len == 1
    discard pairAnswer(request.code, approve = true, now = 1002.0)
    let collected = pairPoll(request.id, now = 1003.0)
    check collected.state == "approved"
    check appForToken(collected.token) == "newsboard"
    check pairPoll(request.id, now = 1004.0).state == "unknown"   # only once

  test "deny ends the request without a token":
    let request = pairRequest("feedmatrix", "", "192.168.0.28", now = 2000.0)
    discard pairAnswer(request.code, approve = false, now = 2001.0)
    check pairPoll(request.id, now = 2002.0) == ("denied", "")
    check pairPoll(request.id, now = 2003.0).state == "unknown"

  test "expires after the TTL, cannot be allowed then":
    let request = pairRequest("mycel", "", "192.168.0.29", now = 3000.0)
    expect ValueError: discard pairAnswer(request.code, approve = true, now = 3000.0 + PairTtlS + 1)
    check pairPoll(request.id, now = 3000.0 + PairTtlS + 1).state == "unknown"

  test "a repeated request from the same ip and app replaces the old one":
    let first = pairRequest("newsboard", "", "192.168.0.30", now = 4000.0)
    let second = pairRequest("newsboard", "", "192.168.0.30", now = 4001.0)
    check pairPoll(first.id, now = 4002.0).state == "unknown"
    check pairPoll(second.id, now = 4002.0).state == "pending"

  test "invalid app ids are refused":
    expect ValueError: discard pairRequest("Bad App", "", "192.168.0.31")

removeDir(dir)
