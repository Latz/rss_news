import std/strutils except escape
import std/xmltree
import mutants, runner

type Score* = object
  killed*, survived*, invalid*: int
  pct*: float  ## killed / (killed + survived); invalid mutants do not count

proc score*(os: seq[Outcome]): Score =
  for o in os:
    case o.v
    of vKilled, vTimeout: inc result.killed
    of vSurvived: inc result.survived
    of vInvalid: inc result.invalid
  let n = result.killed + result.survived
  result.pct = if n == 0: 100.0 else: 100.0 * result.killed.float / n.float

proc where*(m: Mutant): string = m.file & ":" & $m.line & ":" & $m.col

proc survivors*(os: seq[Outcome]): string =
  for o in os:
    if o.v == vSurvived:
      result.add o.m.where & "  `" & o.m.orig & "` -> `" & o.m.repl & "`   | " & o.m.ctx & "\n"

proc summary*(os: seq[Outcome]): string =
  let s = score(os)
  "mutants: " & $os.len & "  killed: " & $s.killed & "  survived: " & $s.survived &
    "  invalid (no compile): " & $s.invalid & "  score: " & s.pct.formatFloat(ffDecimal, 1) & " %"

proc html*(os: seq[Outcome]): string =
  result = "<!doctype html><meta charset=utf-8><title>nimmutate</title>" &
    "<style>body{font:14px sans-serif;margin:2em}td,th{padding:2px 10px;text-align:left}" &
    ".survived{background:#fdd}code{font-size:13px}</style><h1>nimmutate</h1><p>" &
    escape(summary(os)) & "</p><table><tr><th>Result<th>Where<th>Change<th>Line</tr>\n"
  for o in os:
    result.add "<tr class=" & $o.v & "><td>" & $o.v & "<td>" & escape(o.m.where) &
      "<td><code>" & escape(o.m.orig) & " &rarr; " & escape(o.m.repl) & "</code><td><code>" &
      escape(o.m.ctx) & "</code></tr>\n"
  result.add "</table>"
