version = "0.1.0"
author  = "latz"
description = "Daemon client (socket / pipe / HTTP) and FeedBackend (daemon / builtin / auto) shared by the programs that can use the feeddaemon"
license = "MIT"
srcDir  = "src"

requires "nim >= 2.0.0"
when defined(windows): requires "winim >= 3.0.0"
