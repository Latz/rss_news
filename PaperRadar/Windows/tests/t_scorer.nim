import std/[strutils, unittest]
import types, engine/scorer

const now = 1_800_000_000'i64

func paper(title, abs, cat: string, ageDays = 1, authors: seq[string] = @[], pdf = "https://x/y.pdf"): PaperItem =
  PaperItem(title: title, abstractRaw: abs, category: cat, authors: authors, pdfUrl: pdf,
            publishedAt: now - ageDays * 86400)

let cfg = defaultScoreConfig()

suite "countTerm":
  test "whole words, plural s accepted":
    check countTerm("a compiler, two compilers and compilers.", "compiler") == 3
    check countTerm("precompiler", "compiler") == 0
    check countTerm("rusty", "rust") == 0
    check countTerm("static analysis of code", "static analysis") == 1
    check countTerm("anything", "") == 0

suite "scorePaper":
  test "relevant beats irrelevant":
    let good = paper("A fuzzing compiler", "static analysis of memory safety in Rust", "cs.SE cs.PL")
    let bad = paper("Galaxy rotation", "We observe galaxies.", "astro-ph.GA")
    check scorePaper(cfg, good, now) > 60
    check scorePaper(cfg, bad, now) < 25
    check scorePaper(cfg, good, now) > scorePaper(cfg, bad, now)
  test "title hit counts more than an abstract hit":
    check scorePaper(cfg, paper("fuzzing", "", "x"), now) > scorePaper(cfg, paper("t", "fuzzing", "x"), now)
  test "bounded to 0 .. 100":
    var spam = paper("compiler fuzzing rust", "compiler ".repeat(500), "cs.SE")
    check scorePaper(cfg, spam, now) <= 100
    check scorePaper(cfg, paper("quantum", "quantum", "x", ageDays = 4000, pdf = ""), now) >= 0
  test "recency decays":
    check scorePaper(cfg, paper("t", "a", "cs.SE", 1), now) > scorePaper(cfg, paper("t", "a", "cs.SE", 120), now)
  test "primary category counts fully, later ones half, wildcard covers the archive":
    check scorePaper(cfg, paper("t", "a", "cs.SE"), now) > scorePaper(cfg, paper("t", "a", "cs.LG cs.SE"), now)
    check scorePaper(cfg, paper("t", "a", "cs.LG"), now) > scorePaper(cfg, paper("t", "a", "math.CO"), now)
  test "institutions and pdf":
    check scorePaper(cfg, paper("t", "a", "x", authors = @["A B (MIT)"]), now) > scorePaper(cfg, paper("t", "a", "x"), now)
    check scorePaper(cfg, paper("t", "a", "x"), now) > scorePaper(cfg, paper("t", "a", "x", pdf = ""), now)
  test "vault threshold":
    check cfg.shouldVault(50) and not cfg.shouldVault(49.9)

suite "german":
  test "compound words need the stem marker":
    check countTerm("die softwarearchitektur und softwarearchitekturen", "~softwarearchitektur") == 2
    check countTerm("typsysteme fuer rust", "~typsystem") == 1
    check countTerm("speichersicherheit", "speichersicherheit") == 1
    check countTerm("anything", "~") == 0
  test "a german paper on a relevant topic outscores an irrelevant one":
    let good = paper("Statische Analyse zur Speichersicherheit in Compilern", "Wir untersuchen Typsysteme und die Softwareentwicklung.", "hal.de")
    let bad = paper("Die rumänische Aufklärung", "Eine Studie über Literatur und Geschichte.", "hal.de")
    check scorePaper(cfg, good, now) > scorePaper(cfg, bad, now) + 25
  test "german institutions":
    check scorePaper(cfg, paper("t", "a", "x", authors = @["A B (Fraunhofer IESE)"]), now) > scorePaper(cfg, paper("t", "a", "x"), now)
