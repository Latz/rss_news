import std/unittest
import classify

suite "classify":
  test "the spec example":
    let tags = classify("Nim v2.2.0 Released", "Fixes critical memory leak in asyncnet. Added new D2D bindings...")
    check tgSecurity in tags
    check tgFeature in tags
    check tgBugfix in tags
    check tgBreaking notin tags
    check primary(tags) == tgSecurity

  test "word boundaries":
    check classify("prefix handling", "").card == 0           # "fix" inside a word
    check classify("breaking news site", "").card == 1        # "breaking" matches, "news" does not add a feature
    check tgFeature notin classify("newsletter", "")
    check tgBugfix in classify("v1.0.1", "Fixed a crash on startup")
    check tgBugfix in classify("v1.0.1", "bugfixes")

  test "stems and phrases":
    check tgSecurity in classify("1.2.3", "Addresses CVE-2024-12345")
    check tgSecurity in classify("1.2.3", "Fixes a use-after-free")
    check tgBreaking in classify("2.0", "Drops support for Windows 7; the old API was removed")
    check tgBreaking in classify("2.0", "Deprecated the legacy flag")
    check tgSecurity notin classify("Release", "an unprivileged user")

  test "labels and masks":
    let tags = {tgBreaking, tgSecurity}
    check labels(tags) == "[SECURITY] [BREAKING]"
    check fromMask(toMask(tags)) == tags
    check fromMask(0).card == 0
    check labels({}) == ""

  test "stripHtml":
    check stripHtml("<p>Hello &amp; <b>world</b></p><ul><li>one</li><li>two</li></ul>") == "Hello & world\none\ntwo"
    check stripHtml("plain  text\n\n\n\nnext") == "plain text\nnext"
    check stripHtml("a < b") == "a"          # an unterminated tag swallows the rest, nothing crashes

  test "versionOf":
    check versionOf("Nim v2.2.0 Released") == "v2.2.0"
    check versionOf("Release 2024.10.1-rc1 (stable)") == "2024.10.1-rc1"
    check versionOf("Weekly update") == ""
    check versionOf("Windows 11") == ""
