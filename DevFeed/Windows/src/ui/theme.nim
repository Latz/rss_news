import ../platform/gfx

type
  Slot* = enum
    sBg, sSide, sEditor, sPanel, sTabBar, sTabActive, sFg, sDim, sBorder, sSel,
    sSelInactive, sAccent, sStatusBg, sStatusFg, sKeyword, sString, sNumber,
    sFunc, sType, sRed, sCyan, sScroll

  Theme* = object
    name*: string
    c*: array[Slot, Color]

proc mk(name: string, values: array[Slot, int]): Theme =
  result.name = name
  for slot in Slot: result.c[slot] = rgb(values[slot])

let themes* = @[
  mk("One Dark Pro", [
    sBg: 0x282c34, sSide: 0x21252b, sEditor: 0x282c34, sPanel: 0x21252b,
    sTabBar: 0x21252b, sTabActive: 0x282c34, sFg: 0xabb2bf, sDim: 0x636d83,
    sBorder: 0x181a1f, sSel: 0x2c313a, sSelInactive: 0x2c313a, sAccent: 0x61afef,
    sStatusBg: 0x21252b, sStatusFg: 0x9da5b4, sKeyword: 0xc678dd, sString: 0x98c379,
    sNumber: 0xd19a66, sFunc: 0x61afef, sType: 0xe5c07b, sRed: 0xe06c75,
    sCyan: 0x56b6c2, sScroll: 0x4e5666]),
  mk("Catppuccin Macchiato", [
    sBg: 0x24273a, sSide: 0x1e2030, sEditor: 0x24273a, sPanel: 0x1e2030,
    sTabBar: 0x1e2030, sTabActive: 0x24273a, sFg: 0xcad3f5, sDim: 0x6e738d,
    sBorder: 0x181926, sSel: 0x363a4f, sSelInactive: 0x2e3248, sAccent: 0x8aadf4,
    sStatusBg: 0x181926, sStatusFg: 0xa5adcb, sKeyword: 0xc6a0f6, sString: 0xa6da95,
    sNumber: 0xf5a97f, sFunc: 0x8aadf4, sType: 0xeed49f, sRed: 0xed8796,
    sCyan: 0x8bd5ca, sScroll: 0x5b6078]),
  mk("Tokyo Night", [
    sBg: 0x1a1b26, sSide: 0x16161e, sEditor: 0x1a1b26, sPanel: 0x16161e,
    sTabBar: 0x16161e, sTabActive: 0x1a1b26, sFg: 0xa9b1d6, sDim: 0x565f89,
    sBorder: 0x101014, sSel: 0x292e42, sSelInactive: 0x232637, sAccent: 0x7aa2f7,
    sStatusBg: 0x16161e, sStatusFg: 0x787c99, sKeyword: 0xbb9af7, sString: 0x9ece6a,
    sNumber: 0xff9e64, sFunc: 0x7aa2f7, sType: 0xe0af68, sRed: 0xf7768e,
    sCyan: 0x7dcfff, sScroll: 0x414868]),
  mk("Gruvbox Dark", [
    sBg: 0x282828, sSide: 0x1d2021, sEditor: 0x282828, sPanel: 0x1d2021,
    sTabBar: 0x1d2021, sTabActive: 0x282828, sFg: 0xebdbb2, sDim: 0x928374,
    sBorder: 0x141617, sSel: 0x3c3836, sSelInactive: 0x32302f, sAccent: 0x83a598,
    sStatusBg: 0x1d2021, sStatusFg: 0xa89984, sKeyword: 0xd3869b, sString: 0xb8bb26,
    sNumber: 0xfe8019, sFunc: 0x83a598, sType: 0xfabd2f, sRed: 0xfb4934,
    sCyan: 0x8ec07c, sScroll: 0x665c54]),
]
