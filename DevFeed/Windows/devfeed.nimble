# Package

version       = "0.1.0"
author        = "Latz"
description   = "DevFeed - IDE-style RSS reader (Direct2D/DirectWrite)"
license       = "MIT"
srcDir        = "src"
bin           = @["devfeed"]

requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "unittest2 >= 0.3.0"  # test runner (tests only)
