type
  PriorityLevel* = enum
    plLow, plNormal, plHigh, plBreaking

  HeadlineItem* = object
    id*: string
    title*: string
    summary*: string
    url*: string
    publisher*: string
    pubTime*: int64
    priority*: PriorityLevel
    effectiveScore*: float32
    impressionCount*: int       # How many times displayed
    lastShownTimestamp*: int64
    publishers*: seq[string]    # all sources that carried this story (cluster)

  WidgetState* = object
    headlines*: seq[HeadlineItem]
    currentIndex*: int
    isHovered*: bool
    isPinnedTop*: bool
    rotationIntervalSec*: int   # Default: 30s

  FeedSource* = object
    name*: string
    url*: string
