# Kan

Kan (看, "look") — a browser where your agent looks for you.

Kan is a macOS browser built on Chromium (via [CEF](https://github.com/chromiumembedded/cef)) for people who work with coding agents. Everything the browser can do is exposed as a tool, so an agent can open, read, operate and debug pages, then point you at what matters.

Status: early prototype. Not ready for daily use.

## Layout

| Path | What |
|---|---|
| `Sources/KanApp` | AppKit shell: title-bar tab strip, address bar, session restore, crash handling, RPC server |
| `Sources/CEFBridge` | Objective-C++ wrapper over the CEF C++ API, consumed from Swift |
| `Sources/KanHelper` | CEF sub-process executable (GPU, renderer, plugin, alerts helpers) |
| `Sources/KanRPC` | Socket path and wire format shared by the app and the CLI |
| `Sources/KanCLI` | `kan` command-line client |
| `scripts/cef.sh` | Fetches the pinned CEF binary distribution and builds `libcef_dll_wrapper` |
| `scripts/bundle.sh` | Builds everything and assembles `build/Kan.app` |

## Build

Requirements: Apple Silicon Mac, macOS 13+, Xcode command line tools (Swift 6), CMake.

```sh
scripts/bundle.sh          # release build → build/Kan.app
open build/Kan.app
```

The first run downloads CEF (~130 MB) into `~/Library/Caches/kan/cef` and extracts it into `vendor/cef`.

## Agent tools

While Kan is running it listens on `~/Library/Application Support/Kan/kan.sock` (override with `KAN_SOCKET`). The `kan` CLI ships inside the app bundle:

```sh
alias kan="$PWD/build/Kan.app/Contents/Resources/bin/kan"
kan tabs                       # list tabs; each reports state: ok | crashed | unresponsive
kan open https://example.com   # open a tab (--background to keep the current one)
kan text --tab 2               # visible text of a page
kan eval 'document.title'      # run JavaScript, print the JSON result
kan shot page.png              # screenshot a page, background tabs included
kan winshot window.png         # screenshot the whole window
kan cdp Network.getCookies     # any Chrome DevTools Protocol method
kan reload --tab 3             # also recovers a crashed tab
kan info                       # every RPC method
```

Page calls never hang: they fail when the tab's renderer process dies and time out after 30 s (`--timeout S` to change). Each tab runs in its own Chromium renderer process, so a crashed or stuck page does not affect other tabs or the shell.

The protocol is one JSON object per line: `{"id":1,"method":"tabs.list","params":{}}`. Every feature is added to the RPC surface first; the CLI and any UI are clients of it.

Kan also exposes a standard CDP endpoint on `127.0.0.1:9333` (`--cdp-port=N` to change), so tools such as Playwright or agent-browser can attach with `connectOverCDP`.

## License

To be decided.
