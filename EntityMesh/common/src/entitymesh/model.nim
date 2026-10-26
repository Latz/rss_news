## Types shared by the extractor, the store, the worker thread and the UI. Plain value objects only
## (they cross the thread boundary through a Channel).
import std/math

type
  EntityType* = enum etOrg, etPerson, etLoc, etTech, etLaw, etAuthor   ## etAuthor: from the feed's byline (byline.nim)
  RelKind* = enum rkCo, rkCoop, rkAcq, rkCrit, rkWrote                 ## rkWrote: author -> what the article is about

  Mention* = object
    ## One entity found in one article.
    name*: string              ## canonical name
    alias*: string             ## the surface form as written
    kind*: EntityType
    sentence*: int             ## index of the sentence it was found in
    inTitle*: bool
    guess*: bool               ## nothing but the capital letters speaks for it

  Relation* = object
    ## One relation of one article. Directed unless kind == rkCo (then a < b by name).
    a*, b*: string             ## canonical names, a is the source
    kind*: RelKind
    weight*: float32

  Extracted* = object
    mentions*: seq[Mention]    ## one per distinct entity of the article
    relations*: seq[Relation]

  NodeInfo* = object
    id*: int64
    name*: string
    kind*: EntityType
    mentions*: int32
    firstSeen*, lastSeen*: int64
    heat*: float32             ## weight of the incident relations of the last 48 h (mention velocity)
    rise*: float32             ## heat against an average 48 h of the 14 days before (store.riseOf; 0 = too little)
    strength*: float32         ## sum of the effective weights of the incident edges at `asOf`
    rated*: bool               ## the AI has judged this entity (importance is then valid)
    importance*: float32       ## AI rating 0 .. 10 of how prominent the entity is in the news right now

  EdgeInfo* = object
    a*, b*: int32              ## node indices
    w*: float32                ## effective weight at Snapshot.asOf
    kind*: RelKind             ## dominant relation
    dir*: int8                 ## 0 undirected, 1 a -> b, 2 b -> a
    first*: int64              ## the date of the oldest article behind the edge (within HorizonDays): new since then

  MergeHint* = object
    ## Two entities that are probably one (hints.mergeHints): `drop` would be merged into `keep`.
    keep*, drop*: int64
    keepName*, dropName*: string
    reason*: string            ## "spelling", "surname" or "genitive"

  Snapshot* = object
    ## What the UI shows: the strongest nodes of the graph and the edges between them.
    asOf*: int64
    nodes*: seq[NodeInfo]
    edges*: seq[EdgeInfo]
    totalEntities*, totalEdges*, articles*: int
    pending*: bool             ## articles are still waiting for their analysis
    adjStart*, adjEdge*, adjOther*: seq[int32]   ## optional: the adjacency of the edges (see buildAdjacency), built by the worker so that the UI thread need not
    cluster*: seq[int32]       ## optional: per node its topic cluster (clustering.nim), -1 = none
    clusterKey*: seq[int64]    ## per cluster: entity id of its strongest member
    clusterTop*: seq[array[3, int32]]   ## per cluster: node indices of its three strongest members (-1 = none)
    merges*: seq[MergeHint]    ## probable duplicates among the nodes (worker: hints.mergeHints)
    blockedIds*: seq[int64]    ## entities the user said are none (left out of the snapshot) ...
    blockedNames*: seq[string] ## ... and their names (the search offers to show them again)

  Headline* = object
    title*, url*, domain*: string
    publishedAt*: int64
    teaser*: string            ## the feed's description (shown when the mouse rests on the headline)
    imageUrl*: string          ## the article's lead image ("" = none)

  WatchEvent* = object
    ## A typed relation (cooperation, acquisition, criticism) of a watched entity that came in after it was starred.
    row*: int64                ## rowid of the entity_edges row (newer = higher)
    a*, b*: int64              ## source -> target
    aName*, bName*: string
    kind*: RelKind
    title*, url*: string       ## the article it is from
    publishedAt*: int64

  UiMsgKind* = enum umSnapshot, umStatus, umDetail, umPath, umImage, umWatch
  UiMsg* = object              ## worker -> UI
    case kind*: UiMsgKind
    of umSnapshot: snap*: Snapshot
    of umStatus: text*: string
    of umDetail:
      entityId*: int64
      headlines*: seq[Headline]
      aliases*: seq[string]
      perDay*: seq[int32]                ## articles of the entity by age in days (0 = the last 24 h), for the timeline
      srcDomains*: seq[string]           ## the outlets that report on it most, most first ...
      srcCounts*: seq[int32]             ## ... and how many of its articles each has
      srcTotal*: int32                   ## all its articles (the rest of the bar is "others")
    of umPath:
      pathIds*: seq[int64]               ## the entities of the chain, as asked for
      hops*: seq[Headline]               ## per hop the newest article joining the two (title "" = none found)
      hopCount*: seq[int32]              ## per hop: how many articles join them
    of umImage:
      imageUrl*: string                  ## the image asked for (ckImage) ...
      imagePath*: string                 ## ... and the file it was saved to ("" = it could not be fetched)
    of umWatch:
      watched*: seq[int64]               ## the starred entities
      events*: seq[WatchEvent]           ## their newest typed relations, newest first
      seenRow*: int64                    ## events with a higher row have not been looked at yet

  EntRating* = object
    ## The AI's verdict on one entity. importance < 0: not judged (the model left it out); kind "" = type unchanged.
    id*: int64
    valid*: bool               ## a specific real-world named entity rather than an extraction artefact
    kind*: string
    importance*: float32
    reason*: string            ## why it is no entity (valid = false); "" otherwise

  RelRating* = object
    ## The AI's verdict on one pair (lo < hi by entity id). dir: 0 undirected, 1 lo -> hi, 2 hi -> lo.
    lo*, hi*: int64
    kind*: RelKind
    dir*: int8

  CmdKind* = enum ckRefresh, ckDetail, ckLimit, ckAiReload, ckFeedsReload, ckPath, ckImage, ckQuit,
                  ckWatch, ckWatchSeen, ckAuthors, ckMerge, ckMergeNo, ckBlock, ckSetType
  Cmd* = object                ## UI -> worker
    kind*: CmdKind
    entityId*: int64
    ids*: seq[int64]           ## ckPath: the entities of the chain, source first; ckMerge / ckMergeNo: keep, drop
    value*: int                ## ckLimit: how many nodes the snapshot may hold; ckWatch: 1 star, 0 unstar;
                               ## ckAuthors: 1 = the snapshot holds the authors; ckBlock: 1 hide, 0 show again;
                               ## ckSetType: ord(EntityType)
    url*: string               ## ckImage: the image to fetch

const
  HalfLifeDays* = 14.0
  Lambda* = ln(2.0) / (HalfLifeDays * 86400.0)   ## per second
  PruneTheta* = 0.08'f32                         ## edges whose effective weight falls below this are not drawn
  HorizonDays* = 120                             ## older relation rows cannot reach PruneTheta any more in practice

proc decay*(dtSeconds: float64): float32 =
  ## exp(-lambda * dt), the factor an edge weight has lost after dt seconds (dt < 0 counts as 0).
  float32(exp(-Lambda * max(0.0, dtSeconds)))

proc effectiveWeight*(wBase: float32, tEvent, tNow: int64): float32 =
  ## W_eff(t) = W_base * e^(-lambda (t_now - t_event))
  wBase * decay(float64(tNow - tEvent))

const
  typeNames*: array[EntityType, string] = ["ORG", "PERSON", "LOC", "TECH", "LAW", "AUTHOR"]
  relNames*: array[RelKind, string] = ["CO_OCCURRENCE", "COOPERATION", "ACQUISITION", "CRITICIZES", "WRITES_ABOUT"]

proc parseType*(text: string): EntityType =
  for entityType in EntityType:
    if typeNames[entityType] == text: return entityType
  etOrg

proc parseRel*(text: string): RelKind =
  for relation in RelKind:
    if relNames[relation] == text: return relation
  rkCo

proc buildAdjacency*(n: int, edges: seq[EdgeInfo]): tuple[start, edge, other: seq[int32]] =
  ## CSR adjacency: the edges of node i are edge[start[i] ..< start[i+1]], the node at their other end is in `other`.
  result.start = newSeq[int32](n + 1)
  for relationEdge in edges:
    inc result.start[relationEdge.a + 1]
    inc result.start[relationEdge.b + 1]
  for i in 0 ..< n: result.start[i + 1] += result.start[i]
  result.edge = newSeq[int32](edges.len * 2)
  result.other = newSeq[int32](edges.len * 2)
  var fill = result.start
  for ei, relationEdge in edges:
    result.edge[fill[relationEdge.a]] = int32(ei)
    result.other[fill[relationEdge.a]] = relationEdge.b
    inc fill[relationEdge.a]
    result.edge[fill[relationEdge.b]] = int32(ei)
    result.other[fill[relationEdge.b]] = relationEdge.a
    inc fill[relationEdge.b]
