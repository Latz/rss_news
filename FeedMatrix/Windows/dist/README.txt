FeedMatrix 0.1.0 - dense, keyboard-first RSS/Atom reader for Windows

Requires: Windows 10 (version 1809 or later) or Windows 11, 64 bit.

Start
  Unpack the ZIP into its own folder and run feedmatrix.exe. No installation.
  The program is not signed. If SmartScreen says "Windows protected your PC":
  "More info", then "Run anyway".

First steps
  :add <address>            subscribe to a feed or a website
  :import <file.opml>       take over the subscriptions of another reader
  ?                         all keys
  :help                     all commands
  ,                         settings
  F11                       mouse mode

Language
  FeedMatrix takes the language of Windows. To change it: :language en (or de, auto; Tab lists them).
  The folder lang belongs next to feedmatrix.exe. Another language is one more file in it,
  e.g. feedmatrix-fr.mo (template for translating with Poedit: feedmatrix.pot).

Data
  Everything is in %APPDATA%\feedmatrix. To remove FeedMatrix, delete the program folder and this one.
  If "Start with Windows" is on, switch it off in the settings first.

The "FeedDaemon" in the settings is a separate, optional program. Without it FeedMatrix fetches
the feeds itself.

License: MIT (LICENSE), third-party parts: THIRD-PARTY.txt
