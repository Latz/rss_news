## Types shared between app.nim and the platform modules (Windows/ or Linux/ `platform.nim`).

type
  UiMsg* = enum      ## posted from worker threads to the UI thread (`postUi`)
    umResults, umFeedLink, umDaemonTest, umAiDone

  Key* = enum        ## the non-character keys the application reacts to
    kNone, kUp, kDown, kPageUp, kPageDown, kHome, kEnd, kEnter, kEsc, kTab, kF1, kLeft, kRight, kSpace, kLetter
