## Slider -> displayed text: select by ratio, prune when extreme, keep order.
import ./[scorer, pruner]
export scorer.Analysis, scorer.analyze

type Piece* = object
  text*: string
  newPara*: bool      ## starts a new paragraph (or follows a dropped gap)

func compress*(analysis: Analysis, ratio: float): seq[Piece] =
  let prune = ratio <= PruneThreshold
  for i in analysis.select(ratio):
    let sentence = analysis.sentence(i)
    result.add Piece(text: if prune: pruneSentence(sentence) else: sentence,
                     newPara: analysis.paraBreak[i])

func render*(analysis: Analysis, ratio: float): string =
  for piece in compress(analysis, ratio):
    if result.len > 0: result.add(if piece.newPara: "\n\n" else: " ")
    result.add piece.text
