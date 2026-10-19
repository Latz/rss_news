version = "0.1.0"
author  = "latz"
description = "Glass-style dialog windows (Dear ImGui over a DirectX 11 swapchain, blur-behind) and the shared feed list editor"
license = "MIT"
srcDir  = "src"

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"

# The feed list rules are tested with feedcore (feedcore/feedrules); the windows themselves need a display.
