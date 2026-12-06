# modelcraft-cli

Terminal coding and AI assistant powered by [ModelCraftKit](https://github.com/zhang-hongshen/ModelCraftKit). Run local models directly in your terminal with file patching, sandboxed shell commands, project search, skills, MCP connectors, and persistent threads shared with [ModelCraft](https://github.com/zhang-hongshen/ModelCraft).

## Features

- **Interactive coding session**: streaming replies, tool call previews, colorized unified patch diffs, interactive tool approvals, `request_user_input` prompts, and `Ctrl+C` turn interruption.
- **Headless / scripting mode**: `-p` / `--print` and `modelcraft exec`, piped stdin support, and `--output-format text|json|stream-json`.
- **Permission modes**: `--mode read-only|ask|auto|full-access` (plus `--yolo` / `--dangerously-skip-permissions`), scoped per session without mutating desktop app settings.
- **Workspace & session continuity**: automatically binds the working directory (`-C` / `--cd`) to a ModelCraft project for `search_project` and project memory; continue (`-c`) or resume (`-r`) saved threads.
- **Multimodal & file mentions**: inline `@path/to/file` resolution and `--attach` for images, videos, audio, and PDFs.
- **Built-in model management**: `modelcraft models list|search|pull|remove|default`.

## Requirements

- macOS 15 or later on Apple silicon
- Swift 6.0 toolchain

## Installation

```bash
git clone https://github.com/zhang-hongshen/modelcraft-cli.git
cd modelcraft-cli
swift build -c release
cp .build/release/modelcraft /usr/local/bin/modelcraft
```

## Quick start

```bash
# Find and download a local model
modelcraft models search qwen
modelcraft models pull mlx-community/Qwen3-8B-4bit

# Start an interactive session in the current repository
modelcraft

# Start with an initial prompt and specific permission mode
modelcraft --mode auto "Inspect this package and explain its architecture"

# Non-interactive headless run (Claude Code -p / Codex exec style)
modelcraft -p "Summarize the git diff"
git diff | modelcraft exec --output-format json "Review these changes for bugs"

# Continue or resume a previous conversation
modelcraft -c
modelcraft -r <thread-id-prefix>
```

## Slash commands

| Command | Description |
| --- | --- |
| `/help` | Show available commands |
| `/model [query]` | List or switch the active local model |
| `/mode [mode]` | Change permission mode (`read-only`, `ask`, `auto`, `full-access`) |
| `/status` | Show model, context usage bar, workspace, and active thread |
| `/compact` | Compact conversation context |
| `/clear`, `/new` | Start a fresh thread |
| `/resume [id]` | List or switch to a saved thread |
| `/history` | Print the current thread's messages |
| `/rewind` | Discard the last user turn and its replies |
| `/retry` | Regenerate the last assistant response |
| `/tasks` | Show tickets/tasks in the current project |
| `/memory [add <note>]` | View or save persistent project memory notes |
| `/skills` | List available skills (`/skill <name>` to invoke) |
| `/thinking` | Toggle `<think>` reasoning display |
| `/attach <path>` | Stage an image, PDF, or audio attachment |
| `/diff` | Show `git status` and `git diff --stat` |
| `!<command>` | Execute a local shell command immediately |
| `/exit`, `/quit` | Exit the session |

## License

MIT License. See [LICENSE](LICENSE).
