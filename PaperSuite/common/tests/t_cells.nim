import std/unittest
import cells, types, windowing

suite "cells":
  test "sourceUrl":
    check sourceUrl(PaperItem(arxivId: "2601.01234", doi: "10.1/x")) == "https://arxiv.org/abs/2601.01234"
    check sourceUrl(PaperItem(doi: "10.1145/3600062")) == "https://doi.org/10.1145/3600062"
    check sourceUrl(PaperItem(pdfUrl: "https://hal.science/hal-05727825/document")) == "https://hal.science/hal-05727825"
    check sourceUrl(PaperItem()) == ""
  test "labels":
    check formatDate(0) == ""
    check shortAuthors(@["Jane Smith", "Lee, Bo", "X Y"]) == "Smith, Lee +1"
    check firstCategory(PaperItem(category: "cs.SE cs.PL")) == "cs.SE"
  test "windowing":
    check windowStart(0, 10, 300, 1000) == 0
    check windowCovers(0, 300, 1000, 100, 120, 20)
