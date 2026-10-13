import std/tables

type
  ColumnKind* = enum
    ckFeedGroup, ckSmartSearch, ckClusterStream, ckBookmarks

  SortMode* = enum
    smTime, smScore

  ColumnConfig* = object
    id*: string
    title*: string
    kind*: ColumnKind
    width*: float32
    sources*: seq[string]        ## feed URLs, or "#category" tags
    filterQuery*: string         ## see engine.parseQuery
    minImportanceScore*: int8    ## 1..10
    parentColumnId*: string      ## column-linking: this column follows parent's selection
    sortMode*: SortMode

  Article* = object
    id*: string
    title*: string
    teaser*: string
    url*: string
    publisher*: string
    domain*: string
    imageUrl*: string
    publishedAt*: int64
    importanceScore*: int8
    category*: string
    clusterId*: string
    sources*: seq[string]        ## other domains covering the same story
    readStatus*: bool
    bookmarked*: bool
    feedUrl*: string

  FeedCfg* = object
    url*: string
    name*: string
    category*: string

  ColumnView* = object          ## runtime-only, never persisted
    items*: seq[string]
    animX*: float32
    targetY*: float32
    selectedId*: string
    dirty*: bool

  NewsRiverState* = object
    canvasScrollX*: float32
    targetScrollX*: float32
    columns*: seq[ColumnConfig]
    feeds*: seq[FeedCfg]
    articles*: Table[string, Article]
    columnScrollY*: Table[string, float32]
    views*: Table[string, ColumnView]
    selectedArticleId*: string
