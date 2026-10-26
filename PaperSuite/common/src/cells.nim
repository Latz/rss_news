## Text cells of a paper row, shared by the programs.

import std/strutils
import dates, types

func formatDate*(unix: int64): string =
  ## "2026-10-14" (UTC); "" for an unknown date.
  if unix <= 0: return ""
  let date = civilFromUnix(unix)
  $date.year & "-" & intToStr(date.month, 2) & "-" & intToStr(date.day, 2)

func idLabel*(paper: PaperItem): string =
  if paper.arxivId.len > 0: "arXiv:" & paper.arxivId
  elif paper.doi.len > 0: paper.doi
  else: ""

func surname(name: string): string =
  var n = name.strip
  let paren = n.find('(')                      # "Jane Smith (MIT)": the affiliation is not part of the name
  if paren > 0: n = n[0 ..< paren].strip
  let comma = n.find(',')
  if comma > 0: return n[0 ..< comma]          # "Smith, Jane"
  let space = n.rfind(' ')
  if space >= 0: n[space + 1 .. ^1] else: n

func shortAuthors*(authors: seq[string]): string =
  ## "Smith", "Smith, Lee", "Smith, Lee +3": surnames of the first two authors and the number left out.
  if authors.len == 0: return ""
  result = surname(authors[0])
  if authors.len >= 2: result.add ", " & surname(authors[1])
  if authors.len > 2: result.add " +" & $(authors.len - 2)

func pdfLabel*(paper: PaperItem): string =
  if paper.isPdfDownloaded: "PDF" elif paper.pdfUrl.len > 0: "pdf" else: ""

func firstCategory*(paper: PaperItem): string =
  let space = paper.category.find(' ')
  if space < 0: paper.category else: paper.category[0 ..< space]

func sourceUrl*(paper: PaperItem): string =
  ## The paper's page in a browser: arXiv abstract page, DOI resolver, HAL record page, else the PDF link ("" if none).
  if paper.arxivId.len > 0: return "https://arxiv.org/abs/" & paper.arxivId
  if paper.doi.len > 0: return "https://doi.org/" & paper.doi
  result = paper.pdfUrl                    # HAL: the PDF link is the record page + "/document"
  result.removeSuffix("/document")

