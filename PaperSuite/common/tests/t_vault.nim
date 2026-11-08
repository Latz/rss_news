discard """
  disabled: "linux"   # needs winim / winsqlite3.dll
"""
import std/[strutils, unittest]
import appinfo
import types, engine/[vault, downloader]

setAppInfo(AppInfo(name: "PaperRadar", dataDirName: "PaperRadar", dbFileName: "paperradar.db",
                    daemonAppId: "paperradar", userAgent: "PaperRadar/0.1"))

suite "vault paths":
  test "layout year/category/id_slug.pdf":
    let paper = PaperItem(arxivId: "2410.01234", title: "Incremental Static Analysis: Regions!", category: "cs.SE cs.PL",
                      publishedAt: 1_800_000_000)
    check vaultPath("V", paper).replace('\\', '/') == "V/2027/cs.SE/2410.01234_incremental-static-analysis-regions.pdf"
  test "doi and fallback names":
    check fileStem(PaperItem(doi: "10.1145/3600062", title: "A B")) == "10.1145_3600062_a-b"
    check fileStem(PaperItem(id: 42, title: "")) == "p42"
    check fileStem(PaperItem(arxivId: "hep-th/9901001", title: "x")) == "hep-th_9901001_x"
  test "no category or date":
    let paper = PaperItem(arxivId: "2410.01234", title: "t")
    check vaultPath("V", paper).replace('\\', '/') == "V/unknown/uncategorized/2410.01234_t.pdf"
  test "hostile feed values stay inside the vault":
    let paper = PaperItem(arxivId: "..\\..\\evil", title: "../../x", category: "../../etc", publishedAt: 1_800_000_000)
    let path = vaultPath("V", paper).replace('\\', '/')
    check path.startsWith("V/2027/")
    check ".." notin path.split('/')
    check path.count('/') == 3
  test "reserved device names and dots":
    check safePart("con") == "_con"
    check safePart("NUL") == "_NUL"
    check safePart("...") == "_"
    check safePart("a b:c") == "a_b_c"
  test "slug":
    check slug("  Hello,   World!! ") == "hello-world"
    check slug("x".repeat(100)).len == 60
    check slug("???") == ""
  test "vault root":
    check vaultRoot("", "C:\\Users\\u").replace('\\', '/') == "C:/Users/u/Documents/PaperVault"
    check vaultRoot("D:\\Papers", "C:\\Users\\u") == "D:\\Papers"

suite "download checks":
  test "pdf magic":
    check isPdf("%PDF-1.7\n...")
    check isPdf("junk%PDF-1.4")
    check not isPdf("<html>" & " ".repeat(2000) & "%PDF-")
    check not isPdf("")
  test "urls":
    check isHttpUrl("https://arxiv.org/pdf/1") and isHttpUrl("http://x/y.pdf")
    check not isHttpUrl("file:///c:/x.pdf") and not isHttpUrl("ftp://x")
