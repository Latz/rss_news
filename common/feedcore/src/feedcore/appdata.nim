## Where a program keeps its files: `getConfigDir()/<app>/<name>`, with an own
## <app> directory per program ("midashigawa", "desktopticker", "newsboard").

import std/os

proc appDataDir*(appName: string): string =
  getConfigDir() / appName

proc appDataFile*(appName, fileName: string): string =
  appDataDir(appName) / fileName
