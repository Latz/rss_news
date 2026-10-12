## Thread-sichere Warteschlange zwischen UI- und Worker-Thread.
##
## `std/channels` gibt es in Nim 2.2 nicht mehr; die Queue besteht daher aus
## `Lock` + `Deque`. Instanzen liegen im Shared-Heap (`newSharedQueue`), damit
## beide Threads ueber einen Zeiger darauf zugreifen koennen.
import std/[locks, deques]

type
  SafeQueue*[T] = object
    lock: Lock
    items: Deque[T]

proc newSharedQueue*[T](): ptr SafeQueue[T] =
  ## Legt eine Queue im Shared-Heap an; mit `freeSharedQueue` freigeben.
  result = createShared(SafeQueue[T])
  initLock(result.lock)
  result.items = initDeque[T]()

proc freeSharedQueue*[T](q: ptr SafeQueue[T]) =
  deinitLock(q.lock)
  `=destroy`(q.items)
  freeShared(q)

proc push*[T](q: ptr SafeQueue[T], v: sink T) =
  ## Haengt ein Element hinten an.
  withLock q.lock:
    q.items.addLast v

proc tryPop*[T](q: ptr SafeQueue[T], v: var T): bool =
  ## Entnimmt das aelteste Element, falls vorhanden.
  withLock q.lock:
    if q.items.len > 0:
      v = q.items.popFirst()
      result = true
