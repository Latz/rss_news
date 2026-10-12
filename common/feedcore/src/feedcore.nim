## feedcore: RSS/Atom/JSON Feed loading shared by MidashiGawa (Windows, Wayland) and
## Newsboard. Parsing and scheduling are pure Nim; HTTP uses WinHTTP on
## Windows and std/httpclient elsewhere (compile with -d:ssl there).

import feedcore/[types, identity, parser, htmlsanitize, feedparse, feedbody, fetchschedule,
                 compression, charset, http, fetcher, atomicwrite, appdata, statestore, seenstore, jsonfeed]
export types, identity, parser, htmlsanitize, feedparse, feedbody, fetchschedule, atomicwrite, appdata, statestore, seenstore,
       compression, charset, http, fetcher, jsonfeed
