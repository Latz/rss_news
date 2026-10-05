## Where a program keeps its files: `getConfigDir()/<app>/<name>`, with an own
## <app> directory per program ("midashigawa", "desktopticker", "newsboard").

import std/os

proc appDataDir*(app: string): string =
  getConfigDir() / app

proc appDataFile*(app, name: string): string =
  appDataDir(app) / name
