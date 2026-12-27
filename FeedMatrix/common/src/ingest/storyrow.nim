## FeedItem -> the values of its story row: key, title, time, text, checked addresses. Knows nothing of the database.
##
## Input:  a fetched FeedItem, the address of its feed, the current time for undated items.
## Output: the values as a StoryValues; nothing is stored.
import std/[times, strutils]
import feedcore/[types, identity]

type StoryValues* = object
  key*, title*, author*, url*, html*, text*, picture*, thumb*: string
  published*: int64   ## unix seconds

proc storyValues*(src: FeedItem, feedUrl: string, now: Time): StoryValues =
  ## What the store keeps of a feed item.
  ## Input:  src: the item; feedUrl: the feed's address; now: time for an item without a date
  ## Output: the values of the story's row
  var item = src
  item.feedUrl = feedUrl                 # the key is namespaced by feed
  # shortcut: undated items count as "now"; they never age before they are read, when ordering matters upgrade to a first_seen column
  let stamp = if item.publishedTime.toUnix() > 0: item.publishedTime else: now
  StoryValues(
    key: itemKey(item),
    # an item without a title is named by its date: published, else fetched
    title: if item.title.strip().len > 0: item.title else: stamp.local.format("yyyy-MM-dd HH:mm"),
    author: item.author,
    url: httpLinkOnly(item.link),
    published: stamp.toUnix(),
    html: item.html,
    text: if item.body.len > 0: item.body else: item.summary,
    picture: httpLinkOnly(item.imageUrl),
    thumb: httpLinkOnly(item.thumbUrl))
