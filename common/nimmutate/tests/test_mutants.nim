import std/[unittest, sequtils]
import nimmutate/mutants

proc origs(ms: seq[Mutant]): seq[string] = ms.mapIt(it.orig)

suite "scan":
  test "operators and keywords":
    let ms = scan("let x = a == b and not c")
    check ms.origs == @["==", "and", "not"]
    check ms[0].repl == "!="
    check (ms[0].line, ms[0].col) == (1, 12)

  test "strings, chars, comments, backticks are skipped":
    let src = "let s = \"a == b\" # x + y\nlet c = '+'\nlet r = r\"1 + \"\"2\"\nproc `+`(a: int) = discard\n#[ a - b\n #[ 1 ]# 0 ]#\n"
    check scan(src).len == 0

  test "triple quoted and doc comments":
    check scan("let s = \"\"\"a == b\n1 + 1\"\"\"\n## 1 + 1\n").len == 0

  test "line tracking after multi-line skips":
    let ms = scan("#[\n\n]#\nlet a = 1 + 2")
    check ms.mapIt(it.line).deduplicate == @[4]

  test "multi-char operators are not split":
    check scan("x += 1; y = a -> b; z = 1 .. 2; w = x<-1").mapIt(it.orig) == @["1", "1", "1"]  # only the literals

  test "numbers: only plain 0 and 1":
    check scan("let a = [10, 0x1, 1.5, 2'u8, 1_0, 1'i8]").len == 0
    check scan("let a = 0").origs == @["0"]

  test "nomutate and field access":
    check scan("let a = b + c # nomutate").len == 0
    check scan("let a = x.not").len == 0

  test "apply":
    let src = "if a < b: discard"
    let ms = scan(src)
    check ms.mapIt(apply(src, it)) == @["if a <= b: discard", "if a >= b: discard"]
    check apply("x and not y", scan("x and not y")[1]) == "x and  y"
