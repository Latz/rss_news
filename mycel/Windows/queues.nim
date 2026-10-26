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

proc freeSharedQueue*[T](queue: ptr SafeQueue[T]) =
  deinitLock(queue.lock)
  `=destroy`(queue.items)
  freeShared(queue)

proc push*[T](queue: ptr SafeQueue[T], value: sink T) =
  ## Haengt ein Element hinten an.
  withLock queue.lock:
    queue.items.addLast value

proc tryPop*[T](queue: ptr SafeQueue[T], value: var T): bool =
  ## Entnimmt das aelteste Element, falls vorhanden.
  withLock queue.lock:
    if queue.items.len > 0:
      value = queue.items.popFirst()
      result = true
