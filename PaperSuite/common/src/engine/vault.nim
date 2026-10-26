## Stage 4, first half: where a paper's PDF lives. `<vault>\<year>\<category>\<id>_<title-slug>.pdf`, e.g.
## `Documents\PaperVault\2026\cs.SE\2610.01234_incremental-static-analysis-with-region-inference.pdf`.
## Everything that goes into a path (feed-supplied category, id, title) is reduced to a safe character set, so a
## hostile feed cannot make the vault write outside its folder or produce an invalid Windows file name.
import std/[os, strutils]
import ../[dates, types]

const
  MaxSlug = 60
  ReservedNames = ["con", "prn", "aux", "nul", "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
                   "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9"]

func safePart*(text: string): string =
  ## Letters, digits, '.', '-', '_' only (everything else becomes '_'); no leading or trailing dots; never
  ## empty, never a reserved device name.
  for character in text:
    result.add (if character in {'a'..'z', 'A'..'Z', '0'..'9', '.', '-', '_'}: character else: '_')
  result = result.strip(chars = {'.'})
  if result.len == 0 or result.toLowerAscii in ReservedNames: result = "_" & result

func slug*(title: string, maxLen = MaxSlug): string =
  ## "Incremental Static Analysis: Regions!" -> "incremental-static-analysis-regions"
  var pendingDash = false
  for character in title.toLowerAscii:
    if character in {'a'..'z', '0'..'9'}:
      if pendingDash and result.len > 0: result.add '-'
      pendingDash = false
      result.add character
      if result.len >= maxLen: break
    else:
      pendingDash = true

func vaultRoot*(configured: string, home: string): string =
  ## The configured folder, else `<home>\Documents\PaperVault`.
  if configured.len > 0: configured else: home / "Documents" / "PaperVault"

func fileStem*(paper: PaperItem): string =
  let id =
    if paper.arxivId.len > 0: safePart(paper.arxivId)
    elif paper.doi.len > 0: safePart(paper.doi)
    else: "p" & $paper.id
  let slugged = slug(paper.title)
  if slugged.len > 0: id & "_" & slugged else: id

func vaultPath*(root: string, paper: PaperItem): string =
  ## Target file of `p`'s PDF. Year = publication year (UTC), category = the first one ("uncategorized" if none).
  let year = if paper.publishedAt > 0: $civilFromUnix(paper.publishedAt).year else: "unknown"
  let space = paper.category.find(' ')
  let cat = if space < 0: paper.category else: paper.category[0 ..< space]
  root / year / (if cat.len > 0: safePart(cat) else: "uncategorized") / (fileStem(paper) & ".pdf")
