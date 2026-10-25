import unittest2
import std/strutils
import feedcore/htmlsanitize

suite "htmlsanitize.sanitizeToPlainText":
  test "plain text passes through unchanged":
    check sanitizeToPlainText("hello world") == "hello world"

  test "a script tag and its body are dropped entirely":
    check sanitizeToPlainText("Hello <script>alert(1)</script> world") == "Hello world"

  test "a style tag and its body are dropped entirely":
    check sanitizeToPlainText("Hello <style>.x{color:red}</style> world") == "Hello world"

  test "an iframe tag is stripped (but any surrounding text is kept)":
    check sanitizeToPlainText("before <iframe src=\"evil\"></iframe> after") == "before after"

  test "inline event-handler attributes vanish along with their tag":
    check sanitizeToPlainText("<a href=\"x\" onclick=\"evil()\">click</a>") == "click"

  test "a tracking-pixel img tag is stripped, leaving no artifact":
    check sanitizeToPlainText("Hello<img src=\"https://track.example/p.gif\" width=\"1\" height=\"1\"> world") == "Hello world"

  test "nested tags are stripped and their text concatenated":
    check sanitizeToPlainText("<p>Hi <b>there</b></p>") == "Hi there"

  test "an HTML comment is dropped entirely":
    check sanitizeToPlainText("before <!-- comment --> after") == "before after"

  test "common entities are decoded":
    check sanitizeToPlainText("Tom &amp; Jerry") == "Tom & Jerry"
    check sanitizeToPlainText("&lt;tag&gt;") == "<tag>"
    check sanitizeToPlainText("&quot;quoted&quot;") == "\"quoted\""
    check sanitizeToPlainText("&nbsp;spaced") == "spaced" # collapses into the trim

  test "numeric entities are decoded":
    check sanitizeToPlainText("&#39;single&#39;") == "'single'"
    check sanitizeToPlainText("&#x27;hex&#x27;") == "'hex'"

  test "a numeric entity whose codepoint is out of Unicode range doesn't crash":
    # Regression guard: an out-of-range decimal/hex numeric entity used to
    # raise a RangeDefect (uncatchable, crashes the whole process) when
    # converting the parsed codepoint to a Rune. If that regresses, this
    # test process itself crashes rather than failing normally.
    check sanitizeToPlainText("before &#9999999999; after") == "before &#9999999999; after"
    check sanitizeToPlainText("before &#x1FFFFFFFF; after") == "before &#x1FFFFFFFF; after"

  test "a negative-looking numeric entity doesn't crash":
    check sanitizeToPlainText("weird &#-5; entity") == "weird &#-5; entity"

  test "a surrogate-half numeric entity doesn't crash and is left as literal text":
    check sanitizeToPlainText("surrogate &#xD800; here") == "surrogate &#xD800; here"

  test "whitespace (including from stripped block tags) collapses to single spaces":
    check sanitizeToPlainText("a\n\n<p>b</p>\t\tc") == "a b c"

  test "an unterminated tag is treated as literal text, not silently dropped":
    check sanitizeToPlainText("before <broken and no close") == "before <broken and no close"

  test "an unterminated script tag drops the rest of the input rather than guessing":
    check sanitizeToPlainText("keep <script>var x = 1;") == "keep"

  test "empty input yields empty output":
    check sanitizeToPlainText("") == ""

  test "input with only whitespace collapses to empty":
    check sanitizeToPlainText("   \n\t  ") == ""

  test "no-break spaces at either end are trimmed like plain ones":
    check sanitizeToPlainText("&nbsp;\xC2\xA0 text \xC2\xA0") == "text"

suite "htmlsanitize.sanitizeToPlainText with maxBytes":
  proc cutFull(raw: string, maxBytes: int): string = cutUtf8(sanitizeToPlainText(raw), maxBytes)

  test "the bounded result equals cutting the full result":
    var raw = ""
    for i in 0 ..< 400:
      raw.add "<p>Para " & $i & " &amp; more&nbsp;text   with\n\nspaces &#x263A; caf\xC3\xA9</p>"
      if i mod 7 == 0: raw.add "<script>var x = '<p>';</script><!-- note -->"
    for maxBytes in [1, 50, 333, 1200, 5000, 100_000]:
      check sanitizeToPlainText(raw, maxBytes) == cutFull(raw, maxBytes)

  test "a head that collapses to little text falls back to the whole input":
    let raw = "<p>" & repeat("&nbsp; \n", 3000) & "</p><p>" & repeat("word ", 500) & "</p>"
    check sanitizeToPlainText(raw, 1200) == cutFull(raw, 1200)
    check sanitizeToPlainText(raw, 1200).len > 1000

  test "an entity cut by the head boundary does not change the result":
    for pad in 4790 .. 4800:
      let raw = repeat("x", pad) & "&amp;&eacute;" & repeat("<b>y</b>", 400)
      check sanitizeToPlainText(raw, 1200) == cutFull(raw, 1200)

  test "short input is handled whole":
    check sanitizeToPlainText("<p>Hi <b>there</b></p>", 1200) == "Hi there"
    check sanitizeToPlainText("", 1200) == ""

suite "htmlsanitize.findChar":
  test "finds the first match at every offset, in the 8-byte steps and in the tail":
    for size in 0 .. 20:
      for at in 0 ..< size:
        var text = repeat("x", size)
        text[at] = '<'
        if at + 3 < size: text[at + 3] = '<'
        check text.findChar('<') == at
        check text.findChar('<', at) == at
        check text.findChar('<', at + 1) == (if at + 3 < size: at + 3 else: -1)
        check text.find('<') == text.findChar('<')

  test "no match, empty text, a start past the end or below zero":
    check "abcdefghijklmnop".findChar('z') == -1
    check "".findChar('a') == -1
    check "abc".findChar('a', 5) == -1
    check "abc".findChar('a', -2) == 0
    check "\xFF\x80\x00a".findChar('\x00') == 2
    check "\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\x80".findChar('\x80') == 8

suite "htmlsanitize case-insensitive search":
  test "findLower and continuesWithLower ignore ASCII case of the text":
    check "ab<IMG src=x>".findLower("<img") == 2
    check "ab<ImG<img".findLower("<img", 3) == 6
    check "<IMG".findLower("<imgx") == -1
    check "".findLower("a") == -1
    check "Doctype".continuesWithLower("doctype", 0)
    check not "Doc".continuesWithLower("doctype", 0)
    check not "abc".continuesWithLower("b", -1)

  test "firstImageSrc and the head scans read upper-case markup":
    check firstImageSrc("<P><IMG SRC=\"https://a.example/x.jpg\"></P>") == "https://a.example/x.jpg"
    check findFeedLink("<HEAD><LINK REL=\"alternate\" TYPE=\"application/rss+xml\" HREF=\"/feed\"></HEAD>") == "/feed"
    check findPageImage("<HEAD><META PROPERTY=\"og:image\" CONTENT=\"https://a.example/i.png\"></HEAD>",
                        "https://a.example/") == "https://a.example/i.png"

suite "htmlsanitize fast paths":
  test "white space collapsing: runs, ends, long words, control bytes":
    check sanitizeToPlainText("  a   b\t\n c  ") == "a b c"
    check sanitizeToPlainText("abcdefghijklmnopqrstuvwxyz  abcdefghijklmnop \n\n x") == "abcdefghijklmnopqrstuvwxyz abcdefghijklmnop x"
    check sanitizeToPlainText("abcdefgh") == "abcdefgh"
    check sanitizeToPlainText("abcdefgh ") == "abcdefgh"
    check sanitizeToPlainText("a\x01 \x01b") == "a\x01 \x01b"
    check sanitizeToPlainText("   ") == ""
    check sanitizeToPlainText("") == ""
    check sanitizeToPlainText("\xE2\x80\x83a\xE2\x80\x83") == "a"
  test "all block tags separate words, in any case, inline tags do not":
    for tag in ["br", "p", "div", "li", "ul", "ol", "tr", "td", "th", "table", "h1", "h6", "blockquote", "hr",
                "section", "article", "pre", "figure", "figcaption", "header", "footer", "dd", "dt", "dl"]:
      check sanitizeToPlainText("a<" & tag & ">b") == "a b"
      check sanitizeToPlainText("a<" & tag.toUpperAscii() & ">b") == "a b"
    for tag in ["b", "i", "span", "a", "em", "strong", "blockquotes", "figcaptions", "tabl", "p1"]:
      check sanitizeToPlainText("a<" & tag & ">b") == "ab"
  test "a long run of text is cut like the whole text would be":
    let long = "word ".repeat(5000)
    check sanitizeToPlainText(long, 100) == cutUtf8(sanitizeToPlainText(long), 100)
    let tagged = "<p>" & "w &amp; v ".repeat(3000) & "</p>"
    check sanitizeToPlainText(tagged, 200) == cutUtf8(sanitizeToPlainText(tagged), 200)

suite "htmlsanitize invalid UTF-8":
  test "stray bytes at either end do not raise (unicode.strip did)":
    check sanitizeToPlainText("a b\xFF") == "a b\xFF"
    check sanitizeToPlainText("\xFFa b") == "\xFFa b"
    check sanitizeToPlainText("\xE2\x80") == "\xE2\x80"
    check sanitizeToPlainText("x \xC2") == "x \xC2"
    check sanitizeToPlainText("<p>\xFF</p>") == "\xFF"
    check sanitizeToPlainText("\x80\x80\x80") == "\x80\x80\x80"
  test "Unicode spaces at the ends still go, in any mix with ASCII ones":
    check sanitizeToPlainText("\xC2\xA0 a \xE2\x80\x83\xC2\xA0") == "a"
    check sanitizeToPlainText("a \xC2\xA0") == "a"
    check sanitizeToPlainText("\xE3\x80\x80\xE1\x9A\x80a\xE2\x81\x9F") == "a"
    check sanitizeToPlainText("\xC2\xA0\xE2\x80\x8B") == "\xE2\x80\x8B"   # U+200B is no space
