# vendor

`imgui/` (not here: the one copy is `common/Windows/glassui/vendor/imgui`, shared with the other programs) – Dear ImGui 1.92.9b (https://github.com/ocornut/imgui), MIT licence (`imgui/LICENSE.txt`).
Only the files the settings windows need: the core (`imgui*.cpp`, headers) and the Win32 / DirectX 11 backends,
copied unmodified from the GitHub release. Compiled statically into the programs by
`src/glassui/imguilite.nim`; `bridge.cpp` is the small `extern "C"` layer the glass dialogs talk to.

Since 1.92 Dear ImGui rasterises glyphs on demand, so `bridge.cpp` needs no list of character ranges: it loads Segoe UI and
merges Microsoft YaHei, Malgun Gothic and Yu Gothic from the same Windows folder as fall-backs (skipped when a file is missing).
Updating ImGui: replace the files, then fix what the compiler reports in `bridge.cpp` (1.92.8 swapped the `thickness` and `flags`
arguments of `ImDrawList::AddRect`; 1.92 removed the one-argument `PushFont`).
