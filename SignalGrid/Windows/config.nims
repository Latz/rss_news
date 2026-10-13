switch("threads", "on")
switch("mm", "orc")
switch("hints", "off")
switch("outdir", "build")
# Worker threads exit before their Channel results are freed; ORC's per-thread allocator state is gone by then.
switch("define", "useMalloc")
switch("path", "../../common/Windows/feeddaemonclient/src")
switch("path", "../common/src")
switch("path", "src")
