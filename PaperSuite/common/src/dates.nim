## Calendar arithmetic without time zone state (pure, cheap enough to run per grid row).

func civilFromUnix*(unix: int64): tuple[year, month, day: int] =
  ## UTC date of a Unix time (Howard Hinnant's days-to-civil algorithm).
  let z = unix div 86400 + 719468
  let era = z div 146097
  let doe = z - era * 146097
  let yoe = (doe - doe div 1460 + doe div 36524 - doe div 146096) div 365
  let doy = doe - (365 * yoe + yoe div 4 - yoe div 100)
  let shiftedMonth = (5 * doy + 2) div 153
  result.day = int(doy - (153 * shiftedMonth + 2) div 5 + 1)
  result.month = int(if shiftedMonth < 10: shiftedMonth + 3 else: shiftedMonth - 9)
  result.year = int(yoe + era * 400) + (if result.month <= 2: 1 else: 0)
