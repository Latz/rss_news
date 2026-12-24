## parseXmlFast must give the tree the stdlib parser gives, or nil (then the stdlib parser decides).

import unittest2
import std/[xmltree, xmlparser, strutils]
import feedcore/[fastxml, feedbody]

proc same(doc: string) =
  let fast = parseXmlFast(doc)
  let std = parseXml(doc)
  check fast != nil
  if fast != nil:
    check $fast == $std
    check fast.innerText == std.innerText

suite "fastxml equals the stdlib parser":
  test "plain elements, nesting, empty elements":
    same "<a><b>x</b><c/><d></d><e />text</a>"
  test "prolog, comments, PIs, doctype":
    same "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!-- c --><!DOCTYPE rss [<!ENTITY x \"y\">]>\n<?xml-stylesheet href=\"a\"?><rss><x/></rss>"
  test "entities: predefined, numeric, hex, unknown":
    same "<a>1 &lt; 2 &amp;&amp; 3 &gt; 2 &quot;q&quot; &apos;a&apos; &#65;&#x42;&#x20AC; &nbsp; &copy;x</a>"
  test "white space between and inside nodes":
    same "<a>\n  <b>  x  y  </b>\n  <c>z</c> \n</a>\n"
    same "<a><!-- c -->   <b/>  &amp;  <![CDATA[ x ]]>  </a>"
  test "CDATA":
    same "<a><![CDATA[<p>1 & 2</p>]]><b><![CDATA[]]></b></a>"
  test "CRLF and lone CR become LF":
    same "<a>x\r\ny\rz\r\n<![CDATA[p\r\nq]]><!-- c\r\nd --></a>"
  test "attributes":
    same "<a x=\"1\" y='2' z=\"a  b\tc\nd\" w=\" lead\" v=\"trail \" u=\"&amp;&lt;&#65;\" t=\"\" s=\"it's\" r='say \"hi\"'/>"
    same "<a href=\"x\">t</a>"
    same "<a x = \"1\"\n   y\t=\t'2' >t</a>"
  test "a slash in an attribute value keeps the spaces around it":   # fixed values: the stdlib up to Nim 2.4.0 moved the space behind the slash
    let fast = parseXmlFast("<a term=\"Theory / Ideas\" t2=\"a /b\" t3=\"a/ b\" t4=\"/ x /\" t5=\" a  /&amp; / \"/>")
    check fast != nil
    check fast.attr("term") == "Theory / Ideas"
    check fast.attr("t2") == "a /b"
    check fast.attr("t3") == "a/ b"
    check fast.attr("t4") == "/ x /"
    check fast.attr("t5") == " a /& /"
  test "attributes without white space between them":
    same "<a b=\"1\"c=\"2\">x</a>"
  test "names with namespaces, dots, dashes, non-ASCII":
    same "<rdf:RDF xmlns:rdf=\"u\"><dc:creator>x</dc:creator><a.b-c_d>1</a.b-c_d><ä>x</ä></rdf:RDF>"
  test "text node merging does not change the visible text":
    let fast = parseXmlFast("<a>x &amp; y &#65; z</a>")
    check fast != nil
    check fast.innerText == "x & y A z"
  test "escaped markup stays text":
    same "<a>&lt;p&gt;Hello &amp;amp; bye&lt;/p&gt;</a>"
  test "root only / trailing content after the root is ignored like the stdlib does":
    same "<a/>"
    same "<a>x</a>\n<!-- end -->\n"

suite "fastxml hands the rest to the stdlib parser":
  test "malformed documents give nil":
    for doc in ["", "   ", "x", "<a>", "<a><b></a>", "<a></b>", "<a>x</a", "<a b=1>x</a>", "<a b=\"1>x</a>",
                "<a>x & y</a>", "<a>x &", "<a>&#;</a>", "<a b>x</a>", "<a><![CDATA[x</a>", "<a><!-- x</a>",
                "<a>\0</a>", "<a>x</a>\0", "</a>", "<1>x</1>", "<?xml?>"]:
      check parseXmlFast(doc) == nil
  test "very deep nesting gives nil instead of overflowing the stack":
    check parseXmlFast("<a>".repeat(5000) & "</a>".repeat(5000)) == nil

suite "character numbers beyond Unicode":
  test "a huge &#...; does not end the program":   # a Defect here is not caught by parseFeedBody
    for number in ["&#xFFFFFFFF;", "&#x80000000;", "&#99999999999999999999999;"]:
      check parseXmlFast("<a>" & number & "</a>") == nil
      check parseXmlFast("<a b=\"" & number & "\"/>") == nil
      discard parseFeedBody("<rss><channel><title>t</title><link>l</link><item><title>x " & number & "</title><link>https://e.example/1</link></item></channel></rss>", 10, 0)

suite "parseFeedBody bounds the nesting before the stdlib parser":
  const Feed = "<rss><channel><title>T</title><link>http://x/</link><item><title>Eins</title><link>http://x/1</link></item>$1</channel></rss>"
  test "nesting beyond 400 levels is rejected, not parsed recursively":
    for depth in [401, 5000, 100000]:
      let r = parseFeedBody(Feed % ["<a>".repeat(depth) & "</a>".repeat(depth)], 10, 0)
      check not r.ok
      check r.error == "invalid XML: nested too deeply"
  test "unclosed and self-closing elements count correctly":
    check parseFeedBody(Feed % ["<a>".repeat(100000)], 10, 0).error == "invalid XML: nested too deeply"
    check parseFeedBody(Feed % ["<a/>".repeat(100000)], 10, 0).ok
    check parseFeedBody(Feed % ["<a b=\"1\"/>".repeat(100000)], 10, 0).ok
    check parseFeedBody(Feed % ["<a></a>".repeat(100000)], 10, 0).ok
  test "a normal feed is not affected":
    let r = parseFeedBody(Feed % [""], 10, 0)
    check r.ok
    check r.items.len == 1
