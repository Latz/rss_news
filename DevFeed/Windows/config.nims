switch("app", "gui")
switch("mm", "orc")
switch("define", "release")
switch("define", "strip")
switch("define", "noSignalHandler")
switch("opt", "size")
switch("passL", "-static")
# feeddaemon client; its thread's Channel results outlive the thread, hence useMalloc
switch("path", "../../common/Windows/feeddaemonclient/src")
switch("define", "useMalloc")
# feedcore (fetching, parsing) and its WinHTTP transport
switch("path", "../../common/feedcore/src")
switch("path", "../../common/Windows/winhttp/src")
