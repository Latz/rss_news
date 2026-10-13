## Types crossing thread boundaries (all plain value objects, safe to send through a Channel).

type
  Dot* = object
    ## One article as the UI needs it: position on the matrix plus what a tooltip shows.
    id*, title*, url*, domain*, teaser*: string
    publishedAt*: int64
    x*, y*: float32            ## x: tone -1..1, y: fact density 0..1
    read*, bookmarked*: bool

  ClusterInfo* = object
    ## A group of articles about the same story.
    id*, name*: string
    memberIds*: seq[string]
    publishers*: int
    cx*, cy*: float32          ## mean tone / fact density of the members
    minX*, maxX*: float32      ## tone spread = how polarised the coverage is

  ReadRec* = object
    ## One entry of the reading log (kept even after the article itself is pruned).
    id*, domain*: string
    x*, y*: float32
    readAt*: int64

  HabitPublisher* = object
    domain*: string
    reads*, avail*: int

  Suggestion* = object
    id*, title*, domain*, url*, reason*: string
    x*, y*: float32

  HabitStats* = object
    ## What the reading log says about the reader's filter bubble.
    windowDays*, readCount*: int
    meanReadX*, meanReadY*, spreadX*, meanAllX*, meanAllY*: float32
    readHist*, allHist*: array[10, int]   ## tone bins of width 0.2 from -1 to 1
    publishers*: seq[HabitPublisher]      ## most read first
    diversity*: float32                   ## 0..1, normalised entropy of the publishers read
    storiesRead*, storiesCompared*: int   ## stories with a read article / of those, read from differing tones
    score*: int                           ## bubble index 0 (open) .. 100 (narrow); -1 = not enough data
    suggestions*: seq[Suggestion]

  UiMsgKind* = enum umPoints, umStatus, umClusters, umHabits
  UiMsg* = object              ## worker -> UI
    case kind*: UiMsgKind
    of umPoints:
      replace*: bool           ## true: replace the whole set (initial load), false: append/update
      points*: seq[Dot]
    of umStatus:
      text*: string
    of umClusters:
      clusters*: seq[ClusterInfo]
    of umHabits:
      habits*: HabitStats

  CmdKind* = enum ckRefresh, ckMarkRead, ckBookmark, ckApplyFeeds, ckApplyDaemon, ckQuit
  Cmd* = object                ## UI -> worker
    kind*: CmdKind
    id*: string
    flag*: bool
