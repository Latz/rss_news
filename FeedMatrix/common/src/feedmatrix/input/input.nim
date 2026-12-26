## Keys and typed characters: normal mode (vim-like, with counts), search and command line.
##
## Input:  see moving and actions (steps, counts), inputline and normalmode (characters), specialkeys (keys).
## Output: see there; this file only passes on the five modules, their shared helpers stay internal.
import moving, actions, inputline, normalmode, specialkeys
export moving, actions, normalmode, specialkeys
export inputline except historyKey
