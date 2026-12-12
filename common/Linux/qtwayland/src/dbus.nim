## A small session-bus client on systemd's sd-bus (libsystemd.so.0, loaded at run time: no headers or -dev package
## needed). FeedMatrix uses it for its own name and object (single instance, KWin's answers), the xdg-desktop-portal
## settings (light / dark, accent colour), the taskbar entry (com.canonical.Unity.LauncherEntry) and KWin scripting.
## Everything runs on the UI thread: the connection's fd is watched by Qt, `busProcess` dispatches what arrived.
## Incoming calls and signals are only recorded by the C callbacks and handed out by `busTake`, so no handler ever
## makes a call from inside sd-bus's dispatch.
import std/strutils

const Lib = "libsystemd.so.0"

type
  Bus = ptr object
  Message* = ptr object
  Slot = ptr object
  BusError {.bycopy.} = object
    name, message: cstring
    needFree: cint
  Handler = proc (m: Message, userdata: pointer, err: ptr BusError): cint {.cdecl.}

{.push dynlib: Lib, cdecl.}
proc sd_bus_open_user(bus: ptr Bus): cint {.importc.}
proc sd_bus_get_fd(bus: Bus): cint {.importc.}
proc sd_bus_process(bus: Bus, m: ptr Message): cint {.importc.}
proc sd_bus_wait(bus: Bus, usec: uint64): cint {.importc.}
proc sd_bus_flush(bus: Bus): cint {.importc.}
proc sd_bus_flush_close_unref(bus: Bus): Bus {.importc.}
proc sd_bus_request_name(bus: Bus, name: cstring, flags: uint64): cint {.importc.}
proc sd_bus_add_object(bus: Bus, slot: ptr Slot, path: cstring, cb: Handler, userdata: pointer): cint {.importc.}
proc sd_bus_match_signal(bus: Bus, slot: ptr Slot, sender, path, iface, member: cstring, cb: Handler,
                         userdata: pointer): cint {.importc.}
proc sd_bus_message_new_method_call(bus: Bus, m: ptr Message, dest, path, iface, member: cstring): cint {.importc.}
proc sd_bus_message_new_signal(bus: Bus, m: ptr Message, path, iface, member: cstring): cint {.importc.}
proc sd_bus_message_new_method_return(call: Message, m: ptr Message): cint {.importc.}
proc sd_bus_message_append_basic(m: Message, kind: char, p: pointer): cint {.importc.}
proc sd_bus_message_open_container(m: Message, kind: char, contents: cstring): cint {.importc.}
proc sd_bus_message_close_container(m: Message): cint {.importc.}
proc sd_bus_message_enter_container(m: Message, kind: char, contents: cstring): cint {.importc.}
proc sd_bus_message_exit_container(m: Message): cint {.importc.}
proc sd_bus_message_read_basic(m: Message, kind: char, p: pointer): cint {.importc.}
proc sd_bus_message_peek_type(m: Message, kind: ptr char, contents: ptr cstring): cint {.importc.}
proc sd_bus_message_skip(m: Message, types: cstring): cint {.importc.}
proc sd_bus_message_get_member(m: Message): cstring {.importc.}
proc sd_bus_message_get_interface(m: Message): cstring {.importc.}
proc sd_bus_message_get_type(m: Message, kind: ptr uint8): cint {.importc.}
proc sd_bus_message_unref(m: Message): Message {.importc.}
proc sd_bus_call(bus: Bus, m: Message, usec: uint64, err: ptr BusError, reply: ptr Message): cint {.importc.}
proc sd_bus_send(bus: Bus, m: Message, cookie: ptr uint64): cint {.importc.}
proc sd_bus_error_free(err: ptr BusError) {.importc.}
{.pop.}

const MessageMethodCall = 1'u8

type
  Incoming* = object
    ## A call to our object or a signal we subscribed to, as recorded during busProcess.
    signal*: bool
    iface*, member*: string
    strings*: seq[string]      ## the string arguments (also those inside arrays) in order
    numbers*: seq[float]       ## the numeric arguments (also inside variants / structs) in order

var
  bus: Bus
  inbox: seq[Incoming]

# ---------------------------------------------------------------- reading arguments
proc readValues(m: Message, into: var Incoming, depth = 0) =
  ## Walks the rest of the message: strings and numbers are collected, containers entered.
  if depth > 8: return
  while true:
    var kind: char
    var contents: cstring
    if sd_bus_message_peek_type(m, addr kind, addr contents) <= 0: return
    case kind
    of 's', 'o', 'g':
      var s: cstring
      if sd_bus_message_read_basic(m, kind, addr s) < 0: return
      into.strings.add $s
    of 'b':
      var b: cint
      if sd_bus_message_read_basic(m, kind, addr b) < 0: return
      into.numbers.add float(b)
    of 'y':
      var v: uint8
      if sd_bus_message_read_basic(m, kind, addr v) < 0: return
      into.numbers.add float(v)
    of 'n', 'q':
      var v: int16
      if sd_bus_message_read_basic(m, kind, addr v) < 0: return
      into.numbers.add(if kind == 'q': float(cast[uint16](v)) else: float(v))
    of 'i', 'u':
      var v: int32
      if sd_bus_message_read_basic(m, kind, addr v) < 0: return
      into.numbers.add(if kind == 'u': float(cast[uint32](v)) else: float(v))
    of 'x', 't':
      var v: int64
      if sd_bus_message_read_basic(m, kind, addr v) < 0: return
      into.numbers.add float(v)
    of 'd':
      var v: float64
      if sd_bus_message_read_basic(m, kind, addr v) < 0: return
      into.numbers.add v
    of 'a', 'v', 'r', 'e':
      if sd_bus_message_enter_container(m, kind, contents) < 0: return
      readValues(m, into, depth + 1)
      if sd_bus_message_exit_container(m) < 0: return
    else:
      if sd_bus_message_skip(m, nil) < 0: return

proc record(m: Message, signal: bool) =
  var incoming = Incoming(signal: signal)
  let iface = sd_bus_message_get_interface(m)
  let member = sd_bus_message_get_member(m)
  if iface != nil: incoming.iface = $iface
  if member != nil: incoming.member = $member
  readValues(m, incoming)
  inbox.add incoming

proc onObject(m: Message, userdata: pointer, err: ptr BusError): cint {.cdecl.} =
  ## Every method call to our object path: recorded, answered at once with an empty return.
  discard userdata; discard err
  var kind: uint8
  if sd_bus_message_get_type(m, addr kind) < 0 or kind != MessageMethodCall: return 0
  record(m, signal = false)
  var reply: Message
  if sd_bus_message_new_method_return(m, addr reply) >= 0:
    discard sd_bus_send(bus, reply, nil)
    discard sd_bus_message_unref(reply)
  1

proc onSignal(m: Message, userdata: pointer, err: ptr BusError): cint {.cdecl.} =
  discard userdata; discard err
  record(m, signal = true)
  0

# ---------------------------------------------------------------- connection
proc busOpen*(): bool =
  ## Connects to the session bus; false without one (or without libsystemd).
  if bus != nil: return true
  try:
    result = sd_bus_open_user(addr bus) >= 0
  except LibraryError:
    result = false
  if not result: bus = nil

proc busReady*(): bool = bus != nil
proc busFd*(): int = (if bus == nil: -1 else: int(sd_bus_get_fd(bus)))

proc busClose*() =
  if bus != nil:
    discard sd_bus_flush_close_unref(bus)
    bus = nil

proc busProcess*() =
  ## Dispatches everything that has arrived (the fd became readable); the results wait in busTake.
  if bus == nil: return
  for _ in 0 ..< 1000:
    if sd_bus_process(bus, nil) <= 0: break

proc busTake*(): seq[Incoming] =
  ## What busProcess recorded since the last call.
  result = move inbox
  inbox = @[]

proc busWaitFor*(milliseconds: int, done: proc (): bool) =
  ## Processes the bus until `done()` or the time is up (e.g. KWin's answer before quitting).
  if bus == nil: return
  var left = milliseconds
  while left > 0 and not done():
    discard sd_bus_wait(bus, 50_000)
    busProcess()
    left -= 50

proc ownName*(name: string): int =
  ## 0 = the name is ours now, < 0 = taken by another process (-17 = EEXIST) or no bus.
  if bus == nil: return -1
  let r = sd_bus_request_name(bus, name.cstring, 0)
  if r >= 0: 0 else: int(r)

proc serveObject*(path: string): bool =
  ## Method calls to `path` are answered (empty return) and recorded for busTake.
  bus != nil and sd_bus_add_object(bus, nil, path.cstring, onObject, nil) >= 0

proc watchSignal*(sender, path, iface, member: string): bool =
  ## Signals matching the arguments ("" = any) are recorded for busTake.
  template opt(s: string): cstring = (if s.len == 0: nil else: s.cstring)
  bus != nil and sd_bus_match_signal(bus, nil, opt(sender), opt(path), opt(iface), opt(member), onSignal, nil) >= 0

# ---------------------------------------------------------------- building messages
type Arg* = object
  ## One argument of an outgoing message.
  case kind*: char
  of 's': s*: string
  of 'i': i*: int32
  of 'b': b*: bool
  of 'd': d*: float64
  of 'x': x*: int64
  of 'A': items*: seq[string]          ## an array of strings ("as")
  of 'D': entries*: seq[(string, Arg)] ## a dictionary of variants ("a{sv}"); values are basic args
  else: discard

proc str*(s: string): Arg = Arg(kind: 's', s: s)
proc int32Arg*(i: int32): Arg = Arg(kind: 'i', i: i)
proc boolArg*(b: bool): Arg = Arg(kind: 'b', b: b)
proc doubleArg*(d: float64): Arg = Arg(kind: 'd', d: d)
proc int64Arg*(x: int64): Arg = Arg(kind: 'x', x: x)
proc strings*(items: seq[string]): Arg = Arg(kind: 'A', items: items)
proc dict*(entries: seq[(string, Arg)]): Arg = Arg(kind: 'D', entries: entries)

proc append(m: Message, arg: Arg): bool =
  case arg.kind
  of 's': sd_bus_message_append_basic(m, 's', arg.s.cstring) >= 0
  of 'i':
    var v = arg.i
    sd_bus_message_append_basic(m, 'i', addr v) >= 0
  of 'b':
    var v = cint(ord(arg.b))
    sd_bus_message_append_basic(m, 'b', addr v) >= 0
  of 'd':
    var v = arg.d
    sd_bus_message_append_basic(m, 'd', addr v) >= 0
  of 'x':
    var v = arg.x
    sd_bus_message_append_basic(m, 'x', addr v) >= 0
  of 'A':
    if sd_bus_message_open_container(m, 'a', "s") < 0: return false
    for item in arg.items:
      if sd_bus_message_append_basic(m, 's', item.cstring) < 0: return false
    sd_bus_message_close_container(m) >= 0
  of 'D':
    if sd_bus_message_open_container(m, 'a', "{sv}") < 0: return false
    for (key, value) in arg.entries:
      if sd_bus_message_open_container(m, 'e', "sv") < 0: return false
      if sd_bus_message_append_basic(m, 's', key.cstring) < 0: return false
      if sd_bus_message_open_container(m, 'v', cstring($value.kind)) < 0: return false
      if not m.append(value): return false
      if sd_bus_message_close_container(m) < 0 or sd_bus_message_close_container(m) < 0: return false
    sd_bus_message_close_container(m) >= 0
  else: false

proc call*(dest, path, iface, member: string, args: openArray[Arg], timeoutMs = 2000): tuple[ok: bool, reply: Incoming, error: string] =
  ## A method call; waits for the answer (the UI thread blocks for at most `timeoutMs`).
  if bus == nil: return (false, Incoming(), "no session bus")
  var m: Message
  if sd_bus_message_new_method_call(bus, addr m, dest.cstring, path.cstring, iface.cstring, member.cstring) < 0:
    return (false, Incoming(), "cannot make the call")
  defer: discard sd_bus_message_unref(m)
  for arg in args:
    if not m.append(arg): return (false, Incoming(), "cannot add an argument")
  var err: BusError
  var reply: Message
  let r = sd_bus_call(bus, m, uint64(timeoutMs) * 1000, addr err, addr reply)
  if r < 0:
    result.error = if err.message != nil: $err.message elif err.name != nil: $err.name else: "error " & $r
    sd_bus_error_free(addr err)
    return
  result.ok = true
  readValues(reply, result.reply)
  discard sd_bus_message_unref(reply)

proc emit*(path, iface, member: string, args: openArray[Arg]): bool {.discardable.} =
  ## Sends a signal.
  if bus == nil: return false
  var m: Message
  if sd_bus_message_new_signal(bus, addr m, path.cstring, iface.cstring, member.cstring) < 0: return false
  defer: discard sd_bus_message_unref(m)
  for arg in args:
    if not m.append(arg): return false
  result = sd_bus_send(bus, m, nil) >= 0
  discard sd_bus_flush(bus)

proc describe*(incoming: Incoming): string =
  ## For logs and tests.
  (if incoming.signal: "signal " else: "call ") & incoming.iface & "." & incoming.member & "(" &
    incoming.strings.join(", ") & (if incoming.numbers.len > 0: " | " & $incoming.numbers else: "") & ")"
