switch("mm", "orc")
switch("threads", "on")
switch("app", "gui")
switch("path", "$projectDir/src")
when defined(release):
  switch("opt", "size")
  switch("passC", "-flto")
  switch("passL", "-flto -s")
  switch("define", "strip")
# embed the per-monitor-v2 DPI manifest (papercut.rc -> papercut.res) into the app only, not the test builds
if projectName() == "papercut":
  switch("define", "noRes")          # winim would otherwise embed its own manifest and clash with ours
  switch("passL", "papercut.res")
switch("path", "../../common/feeddaemonclient/src")
switch("path", "../../common/feedcore/src")
switch("path", "../../common/Windows/winhttp/src")
switch("path", "../../common/Windows/winsys/src")
