version       = "0.1.0"
author        = "Latz"
description   = "NewsRadar - spatial/temporal RSS news dashboard (Direct2D)"
license       = "MIT"
srcDir        = "src"
bin           = @["newsradar"]
requires "nim >= 2.0.0", "winim >= 3.9.0", "zippy >= 0.10.0", "brotli >= 0.1.0"
requires "unittest2 >= 0.3.0"  # test runner (tests only)
