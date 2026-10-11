import std/[tables, sets]

const
  XPerHour* = 420.0          ## world units per hour on the time axis
  HeroW* = 400'f32
  HeroH* = 240'f32
  CardW* = 320'f32
  CardH* = 208'f32
  RowH* = 270.0              ## vertical lane height used by the layout

type
  TermW* = tuple[t: uint32, w: float32]
  TermVec* = seq[TermW]

  Camera* = object
    x*, y*, zoom*, targetX*, targetY*, targetZoom*: float
    velX*, velY*: float              ## inertia, screen px / s
    anchorOn*: bool                  ## keep anchorW under anchorS while zooming
    anchorWx*, anchorWy*, anchorSx*, anchorSy*: float

  ArticleKind* = enum
    akStandard, akBreaking, akAnalysis, akRoundup, akSponsored

  Publisher* = object
    name*: string
    domain*: string
    feedUrl*: string

  Article* = object
    id*: string
    title*: string
    teaser*: string
    content*: string
    summary*: string             ## extractive one-sentence summary
    url*: string
    imageUrl*: string
    publishedAt*: int64
    publisher*: Publisher
    kind*: ArticleKind
    importanceScore*: float32
    category*: string
    clusterId*: string
    worldX*, worldY*: float64
    targetX*, targetY*: float64
    width*, height*: float32
    # runtime extras
    baseX*: float64              ## time-derived X
    velX*, velY*: float64
    feedRank*: float32           ## 0 (top of feed) .. 1
    likeBoost*: float32
    placed*, landed*, isHero*: bool
    vec*: TermVec

  Cluster* = object
    id*: string
    title*: string
    centroidX*, centroidY*: float64
    articles*: seq[string]
    category*: string
    importanceScore*: float32
    leadId*: string
    islandIdx*: int
    minX*, minY*, maxX*, maxY*: float64
    newestAt*: int64
    publishers*: seq[string]

  Island* = object
    label*: string
    colorIdx*: int
    clusters*: seq[string]
    articleCount*: int
    importance*: float32
    minX*, minY*, maxX*, maxY*: float64
    centerX*, centerY*: float64     ## importance-weighted centre (label anchor)
    newestAt*: int64

  CanvasState* = object
    camera*: Camera
    articles*: Table[string, Article]
    clusters*: Table[string, Cluster]
    islands*: seq[Island]
    selectedArticleId*: string
    hoveredArticleId*: string
    t0*: float                   ## epoch seconds that map to worldX = 0
    viewW*, viewH*: int
    dismissed*: HashSet[string]
    liked*: Table[uint32, float32]
    imgState*: Table[string, int8]   ## 0 none, 1 pending, 2 done, 3 failed
    physicsActive*: bool
    feedsTotal*, feedsDone*, feedsOk*: int
