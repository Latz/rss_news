## Reading the apps' own files and validating what clients send: common/src/feedlist.nim (shared with the Windows daemon).
import std/[json, os, strutils, uri, parseutils]
import ./[common, feedstore]

include ../../../common/src/feedlist
