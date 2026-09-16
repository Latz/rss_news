import std/unittest
import midashigawa/fetcher/htmlsanitize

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
