## Where to look at a release: its page, and a diff against the previous one where the host has compare pages.
import std/strutils

func tagOf(link, marker: string): tuple[base, tag: string] =
  let i = link.find(marker)
  if i < 0: return
  result.base = link[0 ..< i]
  result.tag = link[i + marker.len .. ^1].split({'?', '#'})[0]

func diffUrl*(link, prevLink: string): string =
  ## GitHub (`/releases/tag/<tag>`) and GitLab (`/-/tags/<tag>`) get a compare URL against the previous release;
  ## everything else, and a first release, falls back to the release page itself.
  for (marker, cmp) in [("/releases/tag/", "/compare/"), ("/-/tags/", "/-/compare/")]:
    let cur = tagOf(link, marker)
    let prev = tagOf(prevLink, marker)
    if cur.tag.len > 0 and prev.tag.len > 0 and cur.base == prev.base:
      return cur.base & cmp & prev.tag & "..." & cur.tag
  link

func isWebUrl*(text: string): bool = text.startsWith("https://") or text.startsWith("http://")

func repoName*(feedUrl: string): string =
  ## "owner/repo" for GitHub release/tag feeds and GitLab tag feeds, "" for anything else. GitHub's feed titles
  ## carry only the repository name ("Release notes from terminal"), which is ambiguous across owners.
  for host in ["https://github.com/", "https://gitlab.com/"]:
    if not feedUrl.startsWith(host): continue
    let parts = feedUrl[host.len .. ^1].split('/')
    if parts.len >= 3 and parts[0].len > 0 and parts[1].len > 0:
      let tail = parts[2 .. ^1].join("/")
      if tail.startsWith("releases.atom") or tail.startsWith("tags.atom") or tail.startsWith("-/tags") or
          tail.startsWith("-/releases"):
        return parts[0] & "/" & parts[1]
