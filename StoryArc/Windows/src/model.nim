## Core data types shared by the clustering engine, store and renderer.

type
  Article* = object
    ts*: int64            ## unix seconds
    feed*: int16
    title*, link*, snippet*: string
    terms*: seq[int32]    ## sorted unique term ids
    wsum*: float32        ## sum of term weights (idf) for informative terms
    story*: int32
    parent*: int32        ## index of the causal predecessor, -1 for a story root
    sim*: float32         ## similarity to parent
    novelty*: float32     ## share of new information relative to the story so far
    sub*: int16           ## branch row inside the story
    turning*: bool        ## narrative turning point

  Story* = object
    arts*: seq[int32]     ## article indices, chronological
    first*, last*: int64
    rows*: int16          ## number of branch rows
    # layout/animation state (owned by the UI)
    expand*: float32
    top*, h*: float32
