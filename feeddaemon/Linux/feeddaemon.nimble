version     = "0.1.0"
author      = "Latz"
description = "feeddaemon - Linux user daemon that fetches and stores feeds for local and remote news apps"
license     = "MIT"
srcDir      = "src"
bin         = @["feeddaemon"]

requires "nim >= 2.0.0"
requires "zippy >= 0.10.0"
requires "brotli >= 0.1.0"
taskRequires "test", "unittest2 >= 0.2.0"

task release, "Release build, optimised for speed (feed parsing is twice as fast as with --opt:size; the binary is ~250 KB larger)":
  exec "nim c -d:release --opt:speed --panics:on -o:feeddaemon src/feeddaemon.nim"

task install_user, "Build and install into ~/.local/bin plus the systemd user unit":
  exec "nim c -d:release --opt:speed --panics:on -o:feeddaemon src/feeddaemon.nim"
  exec "install -Dm755 feeddaemon $HOME/.local/bin/feeddaemon"
  exec "install -Dm644 feeddaemon.service $HOME/.config/systemd/user/feeddaemon.service"
  exec "systemctl --user daemon-reload"
  exec "install -Dm755 src/feeddaemonctl.py $HOME/.local/bin/feeddaemonctl"
  exec "install -Dm644 feeddaemonctl.desktop $HOME/.local/share/applications/feeddaemonctl.desktop"
