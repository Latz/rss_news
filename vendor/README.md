# vendor

`imgui/` – Dear ImGui 1.91.9b (https://github.com/ocornut/imgui), MIT licence (`imgui/LICENSE.txt`).
Only the files the settings windows need: the core (`imgui*.cpp`, headers) and the Win32 / DirectX 11 backends.
Copied unmodified from the `imgui` Nimble package (cimgui 1.91.9b). Compiled statically into newsboard.exe by
`src/newsboard/ui/imguilite.nim`; `bridge.cpp` is the small `extern "C"` layer newsboard talks to.
