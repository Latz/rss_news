## Hard-coded demo workspace used until M2 wires up real fetching/storage.
import std/[tables, times]
import types

const bodies = [
  "## Summary\n\nThis post walks through a **practical** approach and the trade-offs involved.\n\n- Keep modules small\n- Prefer `composition` over inheritance\n- Measure before optimising\n\n```nim\nproc greet(name: string): string =\n  result = \"hello, \" & name\n  echo result\n```\n\n> Premature optimisation is the root of all evil.\n\nRead the full discussion at the link above.\n",
  "## What changed\n\n- Fixed a crash when parsing empty feeds\n- Improved startup time by 18%\n- Deprecated `oldApi()` in favour of `newApi()`\n\n```diff\n- let x = oldApi(42)\n+ let x = newApi(42, strict = true)\n```\n\nSee the changelog for details.\n",
  "## Advisory\n\nA vulnerability was found in a widely used parsing library (score 7.5, HIGH).\n\n```sh\n$ pip install --upgrade example-lib==2.4.1\n```\n\nAffected versions: `< 2.4.1`. No workaround is available.\n",
]

proc addDemo*(state: var DevFeedState) =
  type Src = tuple[url, file, kind, folder: string]
  const srcs: array[5, Src] = [
    ("https://martinfowler.com/feed.atom", "martin-fowler.rss", "rss", "tech-blogs"),
    ("https://www.elektroelch.net/feed.xml", "elektroelch.rss", "rss", "tech-blogs"),
    ("https://cve.example.org/feed.xml", "cve-feed.xml", "xml", "security"),
    ("https://nim-lang.org/feed.xml", "nim-lang.atom", "atom", "releases"),
    ("https://vscodium.example.org/releases.atom", "vscodium.atom", "atom", "releases"),
  ]
  const titles = [
    "Refactoring in the age of LLMs", "Modular monoliths revisited", "Testing without mocks",
    "Your build is too slow", "Notes on API versioning", "Why I still write Makefiles",
    "Parsing RSS without a library", "Release 2.2.8", "Security release 2.2.6",
    "Fix: heap overflow in decoder", "Zero-day in image library", "Nightly build 1.99",
  ]
  const authors = ["M. Fowler", "L. Schroeer", "NVD", "Araq", "K. Mayer", "J. Doe"]
  let now = getTime().toUnix()
  state.config.rootFolder = FeedFolder(name: "WORKSPACE")
  var folders = initOrderedTable[string, FeedFolder]()
  var n = 0
  for source in srcs:
    state.feeds[source.url] = Feed(url: source.url, fileName: source.file, kind: source.kind)
    if source.folder notin folders: folders[source.folder] = FeedFolder(name: source.folder)
    folders[source.folder].feedUrls.add source.url
    for i in 0 ..< 7:
      let title = titles[(n * 5 + i * 3) mod titles.len]
      var article = Article(
        id: fnv7(source.url & $i), title: title, url: source.url & "/" & $i, feedUrl: source.url,
        publisher: source.file, author: authors[(n + i) mod authors.len],
        publishedAt: now - int64(i * 5400 + n * 1800 + 600),
        category: source.folder, readStatus: i > 2,
        itemType: (if source.folder == "releases": fitReleaseNote elif source.folder == "security": fitCVE else: fitArticle))
      article.teaser = title & " - demo article"
      article.contentMarkdown = "# " & title & "\n\n" & bodies[(n + i) mod bodies.len]
      state.articles[article.id] = article
    inc n
  for _, folder in folders: state.config.rootFolder.subfolders.add folder
