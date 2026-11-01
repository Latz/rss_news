## The queue rules of the page and the picture loader (pickNext, mergeJob, dropUnwanted), without threads or network.
import std/sets
import unittest2
import textloader, imageloader

suite "page queue":
  test "lowest priority first, the oldest among equals; empty queue: -1":
    check pickNext(newSeq[textloader.Job]()) == -1
    let queue = @[textloader.Job(id: 1, priority: 0), textloader.Job(id: 2, priority: -10),
                  textloader.Job(id: 3, priority: -10), textloader.Job(id: 4, priority: 5)]
    check queue[pickNext(queue)].id == 2

  test "asked again: moves up, keeps one job; a non-droppable request makes it stay; page and head are separate":
    var queue: seq[textloader.Job]
    check queue.mergeJob(textloader.Job(id: 7, url: "u", priority: 0, droppable: true, head: true))
    check queue.mergeJob(textloader.Job(id: 7, url: "u", priority: 0))   # the full page is another job
    check not queue.mergeJob(textloader.Job(id: 7, priority: -10, droppable: false, head: true), onlyRaise = true)
    check queue.len == 2 and queue[0].priority == -10 and not queue[0].droppable
    check not queue.mergeJob(textloader.Job(id: 8, priority: 0), onlyRaise = true)   # onlyRaise never adds
    check queue.len == 2

  test "droppable jobs not wanted leave, the others stay":
    var queue = @[textloader.Job(id: 1, droppable: true), textloader.Job(id: 2, droppable: true),
                  textloader.Job(id: 3, droppable: false)]
    check queue.dropUnwanted(toHashSet([2'i64])) == @[1'i64]
    check queue.len == 2 and queue[0].id == 2 and queue[1].id == 3

suite "picture queue":
  test "lowest priority first, the oldest among equals":
    let queue = @[imageloader.Job(url: "a", priority: 3), imageloader.Job(url: "b", priority: 1),
                  imageloader.Job(url: "c", priority: 1)]
    check queue[pickNext(queue)].url == "b"

  test "asked again for another size: one job with both sizes, the better priority":
    var queue: seq[imageloader.Job]
    check queue.mergeJob("p", 4, thumb = true)
    check not queue.mergeJob("p", -10, thumb = false)
    check queue.len == 1 and queue[0].thumb and queue[0].full and queue[0].priority == -10
    check not queue.mergeJob("q", 0, thumb = true, onlyRaise = true) and queue.len == 1

  test "thumbnail-only jobs not wanted leave; reading-size jobs stay":
    var queue: seq[imageloader.Job]
    discard queue.mergeJob("t1", 1, thumb = true)
    discard queue.mergeJob("t2", 2, thumb = true)
    discard queue.mergeJob("f", 0, thumb = false)
    check queue.dropUnwanted(toHashSet(["t2"])) == @["t1"]
    check queue.len == 2
