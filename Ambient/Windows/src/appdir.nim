import std/os

proc appDir*(): string = getAppFilename().parentDir
