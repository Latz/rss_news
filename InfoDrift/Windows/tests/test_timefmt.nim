import std/[unittest, times]
import infodrift/timefmt

suite "timefmt.parseDate":
  test "numeric zone offsets are applied":
    var time: Time
    check parseDate("Mon, 02 Jan 2006 15:04:05 +0100", time)
    check time.toUnix == 1136214245 - 3600
    check parseDate("2006-01-02T15:04:05-05:30", time)
    check time.toUnix == 1136214245 + 5 * 3600 + 1800
  test "fractional seconds and missing zone":
    var time: Time
    check parseDate("2006-01-02T15:04:05.123Z", time)
    check time.toUnix == 1136214245
    check parseDate("2006-01-02 15:04:05", time)
    check time.toUnix == 1136214245
  test "rejects garbage and unknown zones":
    var time = fromUnix(7)
    check not parseDate("tomorrow", time)
    check not parseDate("Mon, 02 Jan 2006 15:04:05 EST", time)
    check not parseDate("2006-13-02T15:04:05Z", time)
    check time.toUnix == 7

suite "timefmt.formatUtcIso":
  test "round trips through parseDate":
    var time: Time
    check parseDate(formatUtcIso(fromUnix(1136214245)), time)
    check time.toUnix == 1136214245
    check formatUtcIso(fromUnix(0)) == "1970-01-01T00:00:00Z"

suite "timefmt local":
  test "agree with std/times":
    let time = fromUnix(1700000000)
    check formatLocalClock(time) == time.local().format("HH:mm")
    check formatLocalDateTime(time) == time.local().format("yyyy-MM-dd HH:mm:ss")
