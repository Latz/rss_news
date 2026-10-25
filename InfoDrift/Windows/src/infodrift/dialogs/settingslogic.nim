## The rules behind the Settings dialog, free of any window: how the values edited there are brought into range.
## Tested in tests/test_config.nim.

import ../config

proc opacityToPercent*(opacity: float): int =
  ## Config opacity 0.1..1.0 -> whole percent for the slider, rounded, limited to 10..100.
  clamp(int(opacity * 100.0 + 0.5), 10, 100)

proc percentToOpacity*(percent: int): float =
  clamp(percent, 10, 100).float / 100.0

proc clampSettings*(cfg: var Config) =
  ## Keeps an empty or zero entry from breaking the ticker.
  cfg.refreshIntervalMinutes = max(1, cfg.refreshIntervalMinutes)
  cfg.scrollSpeedPxPerSec    = max(1, cfg.scrollSpeedPxPerSec)
  cfg.maxItemsPerFeed        = max(1, cfg.maxItemsPerFeed)
  cfg.minItemsPerFeed        = max(0, cfg.minItemsPerFeed)
  cfg.oldAfterDays           = max(0, cfg.oldAfterDays)
  cfg.oldAfterHours          = max(0, cfg.oldAfterHours)
  cfg.windowOpacity          = clamp(cfg.windowOpacity, 0.1, 1.0)
