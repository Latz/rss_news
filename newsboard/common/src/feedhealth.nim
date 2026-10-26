## Which enabled feeds look broken: disabled by the fetcher, several errors in a row, or silent for days. Pure, no UI.

import std/times

const
  MaxConsecutiveErrors* = 3
  SilentDays* = 7

type
  FeedHealth* = object
    name*: string
    enabled*, disabled*: bool
    errors*: int
    lastSuccess*: Time     # unset (0) = unknown: never counts as silent

proc unhealthyFeeds*(feeds: seq[FeedHealth], now: Time = getTime()): seq[string] =
  ## Names of the enabled feeds with a problem, in list order.
  for feed in feeds:
    if not feed.enabled: continue
    let silent = feed.lastSuccess.toUnix() > 0 and (now - feed.lastSuccess).inDays >= SilentDays
    if feed.disabled or feed.errors >= MaxConsecutiveErrors or silent: result.add(feed.name)
