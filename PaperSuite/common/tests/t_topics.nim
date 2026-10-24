import std/[strutils, unittest]
from std/unicode import validateUtf8
import topics

suite "word prefixes":
  test "a prefix of a word matches, the middle of a word does not":
    check hasWordPrefix("fuzzing the compiler", "fuzz")
    check hasWordPrefix("a-fuzzer", "fuzz")                 # a hyphen starts a new word
    check not hasWordPrefix("diffuzz", "fuzz")
    check not hasWordPrefix("", "fuzz")
    check not hasWordPrefix("fuzz", "")
  test "a later occurrence counts when the first is inside a word":
    check hasWordPrefix("diffuzz and fuzzing", "fuzz")
  test "umlauts are word characters":
    check hasWordPrefix("speichersicherheit für systeme", "speicher")
    check not hasWordPrefix("ärgerlich", "rger")

suite "terms":
  test "every word must occur, in any order":
    check termMatches("safety of memory", "memory safety")
    check not termMatches("memory only", "memory safety")
  test "case and umlauts":
    check termMatches("über die speichersicherheit", "ÜBER Speicher")
    check not termMatches("anything", "   ")

suite "topics":
  let tps = [Topic(name: "Memory safety", terms: @["memory safety", "use-after-free"], category: ""),
             Topic(name: "Fuzzing SE", terms: @["fuzz"], category: "cs.SE")]
  test "any term, title or abstract":
    check matchTopics(tps, "A paper", "We prevent use-after-free bugs.", "cs.CR") == @["Memory safety"]
    check matchTopics(tps, "Memory Safety in Rust", "", "cs.PL") == @["Memory safety"]
    check matchTopics(tps, "Nothing", "to see", "cs.PL").len == 0
  test "category is a token match":
    check matchTopics(tps, "Fuzzing compilers", "", "cs.PL cs.SE") == @["Fuzzing SE"]
    check matchTopics(tps, "Fuzzing compilers", "", "cs.SEX").len == 0
    check matchTopics(tps, "Fuzzing compilers", "", "").len == 0
  test "both topics at once, no topics, no text":
    check matchTopics(tps, "Fuzzing memory safety", "", "cs.SE") == @["Memory safety", "Fuzzing SE"]
    check matchTopics(newSeq[Topic](), "x", "y", "z").len == 0
    check matchTopics(tps, "", "", "cs.SE").len == 0

suite "names":
  test "whitespace and length":
    check cleanTopicName("  memory   safety ") == "memory safety"
    check cleanTopicName("x".repeat(60)).len == 40
  test "does not cut inside an umlaut":
    let n = cleanTopicName("a" & "ü".repeat(30))
    check n.len <= 40
    check validateUtf8(n) == -1

suite "typed terms":
  test "one per line or by comma, cleaned, repeats dropped":
    check parseTerms("fuzz, Fuzz\n  symbolic   execution \r\n\n,") == @["fuzz", "symbolic execution"]
    check parseTerms("Größe\ngröße") == @["Größe"]
    check parseTerms("").len == 0
  test "long terms are cut at a character boundary":
    let t = parseTerms("ü".repeat(80))
    check t.len == 1 and t[0].len <= MaxTermLen and validateUtf8(t[0]) == -1
