switch("threads", "on")
switch("mm", "orc")
switch("hints", "off")
switch("outdir", "build")
# Worker threads exit before their Channel results are freed; ORC's per-thread allocator state is gone by then.
switch("define", "useMalloc")
switch("path", "../../common/feeddaemonclient/src")
switch("path", "../common/src")
switch("path", "../../FeedMatrix/common/src")   # feedmatrix/prefs/theme: the colour themes
switch("path", "src")
switch("path", "../../common/feedcore/src")
switch("path", "../../common/Windows/winhttp/src")
# embed the program icon (signalgrid.rc -> signalgrid.res) into the app only, not the test builds
if projectName() == "signalgrid":
  switch("passL", "signalgrid.res")
