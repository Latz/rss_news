## Text cells of a paper row, shared by the programs.

import std/strutils
import dates, types

func formatDate*(unix: int64): string =
  ## "2026-10-14" (UTC); "" for an unknown date.
  if unix <= 0: return ""
  let d = civilFromUnix(unix)
  $d.year & "-" & intToStr(d.month, 2) & "-" & intToStr(d.day, 2)

func idLabel*(p: PaperItem): string =
  if p.arxivId.len > 0: "arXiv:" & p.arxivId
  elif p.doi.len > 0: p.doi
  else: ""

func surname(name: string): string =
  var n = name.strip
  let paren = n.find('(')                      # "Jane Smith (MIT)": the affiliation is not part of the name
  if paren > 0: n = n[0 ..< paren].strip
  let comma = n.find(',')
  if comma > 0: return n[0 ..< comma]          # "Smith, Jane"
  let sp = n.rfind(' ')
  if sp >= 0: n[sp + 1 .. ^1] else: n

func shortAuthors*(authors: seq[string]): string =
  ## "Smith", "Smith, Lee", "Smith, Lee +3": surnames of the first two authors and the number left out.
  if authors.len == 0: return ""
  result = surname(authors[0])
  if authors.len >= 2: result.add ", " & surname(authors[1])
  if authors.len > 2: result.add " +" & $(authors.len - 2)

func pdfLabel*(p: PaperItem): string =
  if p.isPdfDownloaded: "PDF" elif p.pdfUrl.len > 0: "pdf" else: ""

func firstCategory*(p: PaperItem): string =
  let sp = p.category.find(' ')
  if sp < 0: p.category else: p.category[0 ..< sp]

func sourceUrl*(p: PaperItem): string =
  ## The paper's page in a browser: arXiv abstract page, DOI resolver, HAL record page, else the PDF link ("" if none).
  if p.arxivId.len > 0: return "https://arxiv.org/abs/" & p.arxivId
  if p.doi.len > 0: return "https://doi.org/" & p.doi
  result = p.pdfUrl                    # HAL: the PDF link is the record page + "/document"
  result.removeSuffix("/document")

