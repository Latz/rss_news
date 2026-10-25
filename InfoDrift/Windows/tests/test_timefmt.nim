import std/[unittest, times]
import infodrift/timefmt

suite "timefmt.parseDate":
  test "numeric zone offsets are applied":
    var t: Time
    check parseDate("Mon, 02 Jan 2006 15:04:05 +0100", t)
    check t.toUnix == 1136214245 - 3600
    check parseDate("2006-01-02T15:04:05-05:30", t)
    check t.toUnix == 1136214245 + 5 * 3600 + 1800
  test "fractional seconds and missing zone":
    var t: Time
    check parseDate("2006-01-02T15:04:05.123Z", t)
    check t.toUnix == 1136214245
    check parseDate("2006-01-02 15:04:05", t)
    check t.toUnix == 1136214245
  test "rejects garbage and unknown zones":
    var t = fromUnix(7)
    check not parseDate("tomorrow", t)
    check not parseDate("Mon, 02 Jan 2006 15:04:05 EST", t)
    check not parseDate("2006-13-02T15:04:05Z", t)
    check t.toUnix == 7

suite "timefmt.formatUtcIso":
  test "round trips through parseDate":
    var t: Time
    check parseDate(formatUtcIso(fromUnix(1136214245)), t)
    check t.toUnix == 1136214245
    check formatUtcIso(fromUnix(0)) == "1970-01-01T00:00:00Z"

suite "timefmt local":
  test "agree with std/times":
    let t = fromUnix(1700000000)
    check formatLocalClock(t) == t.local().format("HH:mm")
    check formatLocalDateTime(t) == t.local().format("yyyy-MM-dd HH:mm:ss")
