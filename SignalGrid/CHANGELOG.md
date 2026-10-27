# Changelog - SignalGrid

Generated from the git history (`git log -- SignalGrid`), newest first; the hash is the commit.

## 2026-10-26
- SignalGrid: self-explanatory variable names (no behaviour change) `4ef8284`

## 2026-10-25
- newsboard, Ambient, EchoChamber, EntityMesh, MidashiGawa, SignalGrid: build with --opt:speed instead of --opt:size `a07c0ee`

## 2026-10-13
- Fetch and parse through feedcore in all programs when the feeddaemon is not used `16731f0`
- Commit pending work: SignalGrid nodejs/Windows updates, feedcore OPML tools, feeddaemonctl, mycel notes and aging `3be5950`
- SignalGrid: split into common/Windows/Linux and add a GTK 4 Linux version `9c989f6`

## 2026-10-11
- Document the capped ranking bonuses in the README `9be44f6`
- Cap summed ranking bonuses at +2 and drop the clamp at 10 in effScore `25157a8`
- Make the selected headline row stand out more `846bc1d`
- Make :ignore also match the AI category `d0f2534`
- Add remaining untracked files `d6e89d1`
- SignalGrid: plan for an optional built-in text reader (reader.md) `85a6a86`
- SignalGrid: summary/headline in the story's language, AI keywords for cross-language coverage, README `cb82b91`
- SignalGrid: config and state live next to the exe, state files get a leading dot `251cf6d`
- SignalGrid: :ignore / :unignore with /regex/ entries, help box sized to its content `62859bf`
- SignalGrid: min AI score, row stripes and hover, feeds.txt synced both ways with the daemon `ef93491`

## 2026-10-10
- SignalGrid: sort by column title (click or key), AI score with two decimals `329af52`
- SignalGrid: show AI state and token usage only in the footer `bc223f7`
- SignalGrid: AI provider configurable in feeds.txt, Anthropic and OpenAI-compatible styles `4009e36`
- SignalGrid: AI headline rating, token usage in header, feeds moved to feeds.txt `e92965e`
- SignalGrid: external (Linux) feeddaemon over HTTP, :daemon command `999f31d`
