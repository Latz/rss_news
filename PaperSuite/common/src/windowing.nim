## Row-window arithmetic shared by the programs: which slice of a long list is held in memory.

func windowCovers*(base, len, total, first, last, margin: int): bool =
  ## Does the loaded window [base, base+len) of `total` rows hold the rows [first, last) with `margin` rows to
  ## spare on each side? (A side that touches the start or end of the list needs no spare rows.)
  let left = base == 0 or first - margin >= base
  let right = base + len >= total or last + margin <= base + len
  left and right

func windowStart*(first, visible, size, total: int): int =
  ## Where a window of `size` rows starts so that the visible rows [first, first+visible) sit in its middle.
  clamp(first - (size - visible) div 2, 0, max(0, total - size))
