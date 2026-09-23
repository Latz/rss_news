## Persistence for user settings, as `getConfigDir()/midashigawa/config.json`.
## The "already seen this headline" history and per-feed fetch/backoff state
## live in their own files -- see seenstore.nim and feedstatestore.nim.
## This module is a facade: the actual types and logic live in config/*.nim,
## split by concern (feed list, keyword matching, the Config type, disk I/O).

import ./config/[feedconfig, keywords, configtype, configio,
                  seenstore, feedstatestore]

export feedconfig, keywords, configtype, configio
export seenstore, feedstatestore
