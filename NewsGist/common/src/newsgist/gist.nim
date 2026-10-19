## Slider -> displayed text: select by ratio, prune when extreme, keep order.
import ./[scorer, pruner]
export scorer.Analysis, scorer.analyze

type Piece* = object
  text*: string
  newPara*: bool      ## starts a new paragraph (or follows a dropped gap)

func compress*(a: Analysis, ratio: float): seq[Piece] =
  let prune = ratio <= PruneThreshold
  for i in a.select(ratio):
    let s = a.sentence(i)
    result.add Piece(text: if prune: pruneSentence(s) else: s,
                     newPara: a.paraBreak[i])

func render*(a: Analysis, ratio: float): string =
  for p in compress(a, ratio):
    if result.len > 0: result.add(if p.newPara: "\n\n" else: " ")
    result.add p.text
