switch("path", "src")
switch("mm", "orc")
switch("threads", "on")
when not defined(console):
  switch("app", "gui")
when defined(release):
  switch("opt", "speed")
  switch("passC", "-flto")
  switch("passL", "-flto -s")
# feedcore (fetching, parsing, scheduling) and its WinHTTP transport
switch("path", "../../common/feedcore/src")
switch("path", "../../common/Windows/winhttp/src")
switch("path", "../../common/Windows/winsys/src")
# fetch threads exit before their Channel results are freed; ORC's per-thread allocator state is gone by then
switch("define", "useMalloc")
switch("path", "../../common/Windows/feeddaemonclient/src")
