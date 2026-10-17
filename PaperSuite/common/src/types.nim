## The records the four pipeline stages pass along, and the state of the paper grid.

type
  PaperItem* = object
    id*: int64
    doi*: string
    arxivId*: string
    title*: string
    authors*: seq[string]
    category*: string            ## space separated, primary first ("cs.SE cs.PL")
    publishedAt*: int64          ## Unix time
    abstractRaw*: string
    gistSummary*: seq[string]    ## up to 3 sentences: problem, method, result
    pdfUrl*: string
    localPdfPath*: string
    relevanceScore*: float32     ## 0 .. 100
    isPdfDownloaded*: bool
    watchNew*: bool              ## matches a watched topic and has not been looked at yet
    topics*: seq[string]         ## watched topics it matches (filled by loadDetail only)

  PaperGridState* = object
    totalItems*: int
    selectedRow*: int            ## index into the shown items, -1 = none
    scrollOffset*: int           ## index of the first visible row
    searchQuery*: string
    inspectorOpen*: bool
    abstractFull*: bool          ## inspector shows the full abstract instead of the 3-sentence gist
    searching*: bool             ## typing into the search box: letters go to `searchQuery`
    helpOpen*: bool              ## the key help covers the window; any key or click closes it
    activeFilterCategory*: string
    activeTopic*: string         ## "" = no topic filter, "*" = any watched topic, else a topic name
