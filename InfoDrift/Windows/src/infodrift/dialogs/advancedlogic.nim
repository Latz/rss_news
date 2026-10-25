## The rules behind the Advanced dialog, free of any window: how its edited values are clamped into a Config and
## what an imported config file may change. Tested in tests/test_config.nim.

import ../config

proc clampAdvanced*(cfg: var Config) =
  ## Brings the values typed into the Advanced dialog into their valid ranges.
  cfg.parallelRequests = clamp(cfg.parallelRequests, 1, 16)
  cfg.feedTimeoutSec   = max(1, cfg.feedTimeoutSec)
  cfg.maxFps           = if cfg.maxFps <= 0: 0 else: clamp(cfg.maxFps, 10, 240)
  cfg.alertHoldSecs    = clamp(cfg.alertHoldSecs, 0, 60)

proc importKeepingGeometry*(current, imported: Config): Config =
  ## An imported file replaces the settings, but the window's place and size belong to this machine.
  result = imported
  result.windowX = current.windowX; result.windowY = current.windowY
  result.screenName = current.screenName; result.tickerWidth = current.tickerWidth
  result.debugWidth = current.debugWidth; result.debugHeight = current.debugHeight
