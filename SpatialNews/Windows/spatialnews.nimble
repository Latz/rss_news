# Package
version       = "0.1.0"
author        = "Latz"
description   = "SpatialNews - infinite zoomable GPU-accelerated RSS/Atom canvas"
license       = "MIT"
srcDir        = "src"
bin           = @["spatialnews"]

# Dependencies
requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "zippy >= 0.10.0"   # feedcore: gzip/deflate
requires "brotli >= 0.1.0"   # feedcore: Brotli
