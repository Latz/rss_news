"""Copies the user manuals from branch main into the GitHub wiki. The wiki pages listed here are overwritten.

python tools/wiki_sync.py            update the wiki
python tools/wiki_sync.py --out DIR  only write the pages to DIR
python tools/wiki_sync.py --selftest
"""
import posixpath
import re
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = "https://github.com/Latz/rss_news"
ROOT = Path(__file__).resolve().parent.parent
PAGES = {  # page: (source, language)
    "FeedDaemon": ("feeddaemon/NUTZERHANDBUCH.md", "Deutsch"),
    "FeedMatrix": ("FeedMatrix/Windows/BENUTZERHANDBUCH.md", "Deutsch"),
    "InfoDrift": ("InfoDrift/Windows/MANUAL.md", "English"),
    "MidashiGawa": ("MidashiGawa/Windows/MANUAL.md", "English"),
    "Newsboard-Deutsch": ("newsboard/common/Anleitung.md", "Deutsch"),
    "Newsboard-English": ("newsboard/common/Manual.md", "English"),
    "SignalGrid": ("SignalGrid/USERMANUAL.md", "Deutsch"),
}
# shortcut: also matches links inside code blocks, and no titles or spaces in targets; extend when a manual needs it
LINK = re.compile(r"(!?)\[([^\]]*)\]\(([^)\s]+)\)")


def git(*args, cwd=ROOT):
    return subprocess.run(["git", *args], cwd=cwd, check=True, stdout=subprocess.PIPE).stdout


def convert(text, page, source):
    """Returns the page text and its images as {path in the wiki: path in the repo}."""
    images = {}

    def fix(match):
        bang, label, target = match.groups()
        if target.startswith("#") or re.match(r"[a-z]+:", target, re.I):
            return match[0]
        path = posixpath.normpath(posixpath.join(posixpath.dirname(source), target))
        if bang:
            target = f"images/{page}/{posixpath.basename(path)}"
            images[target] = path
        else:
            target = f"{REPO}/blob/main/{path}"
        return f"{bang}[{label}]({target})"

    return LINK.sub(fix, text), images


def write_pages(out):
    home = ["# rss_news", "", "Anleitungen / User manuals", ""]
    for page, (source, language) in PAGES.items():
        text, images = convert(git("show", f"main:{source}").decode("utf-8"), page, source)
        (out / f"{page}.md").write_bytes(text.encode("utf-8"))
        for target, path in images.items():
            (out / target).parent.mkdir(parents=True, exist_ok=True)
            (out / target).write_bytes(git("show", f"main:{path}"))
        home.append(f"- [{page.replace('-', ' ')}]({page}) ({language})")
    home += ["", f"Kopie aus dem [Repository]({REPO}), bitte dort ändern. / Copied from the repository, please edit there.", ""]
    (out / "Home.md").write_bytes("\n".join(home).encode("utf-8"))


def selftest():
    text, images = convert("![a](docs/x.png) [b](../README.md#c) [d](#ü) [e](https://f.de)", "P", "A/B/M.md")
    assert text == f"![a](images/P/x.png) [b]({REPO}/blob/main/A/README.md#c) [d](#ü) [e](https://f.de)", text
    assert images == {"images/P/x.png": "A/B/docs/x.png"}, images
    print("ok")


def main(args):
    if args == ["--selftest"]:
        selftest()
    elif len(args) == 2 and args[0] == "--out":
        out = Path(args[1])
        out.mkdir(parents=True, exist_ok=True)
        write_pages(out)
    elif args:
        sys.exit(__doc__)
    else:
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
            git("clone", "-q", f"{REPO}.wiki.git", tmp)
            write_pages(Path(tmp))
            git("add", "-A", cwd=tmp)
            if not git("status", "--porcelain", cwd=tmp):
                print("keine Änderungen")
                return
            git("commit", "-q", "-m", "Update manuals from the repository", cwd=tmp)
            git("push", "-q", cwd=tmp)
            print(f"aktualisiert: {REPO}/wiki")


main(sys.argv[1:])
