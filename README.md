# ModelCraft CLI

**ModelCraft CLI (`modelcraft`, shortcut `mc`) is a local-first AI coding assistant that runs directly in your terminal.**

Run local models on Apple silicon with file patching, sandboxed shell commands, project search, skills, MCP connectors, and persistent threads—no cloud API keys required.

> Looking for a desktop interface? ModelCraft CLI shares local models, conversation threads, projects, memory notes, and skills with the [ModelCraft](https://github.com/zhang-hongshen/ModelCraft) macOS app.

---

## Quickstart

### Requirements

- macOS 15 or later on Apple silicon (`arm64`)
- For building from source: Xcode / Swift 6.0 toolchain with the Metal toolchain installed

### Install

#### Quick install (recommended)

```bash
curl -fsSL https://raw.githubusercontent.com/zhang-hongshen/modelcraft-cli/main/install.sh | sh
```

This downloads the latest Apple silicon release, installs it to `~/.local/lib/modelcraft`, and links both `modelcraft` and `mc` into `~/.local/bin`. You can override the version or directories with `MODELCRAFT_VERSION`, `MODELCRAFT_INSTALL_DIR`, and `MODELCRAFT_BIN_DIR`.

#### Manual download (GitHub Releases)

Download the latest `modelcraft_<version>_macos_arm64.tar.gz` archive from [GitHub Releases](https://github.com/zhang-hongshen/modelcraft-cli/releases), extract it keeping `modelcraft` alongside its `*.bundle` directories, and link `modelcraft` and its `mc` shortcut into your `PATH`:

```bash
mkdir -p ~/.local/lib/modelcraft ~/.local/bin
tar -xzf modelcraft_*_macos_arm64.tar.gz -C ~/.local/lib/modelcraft
ln -sf ~/.local/lib/modelcraft/modelcraft ~/.local/bin/modelcraft
ln -sf ~/.local/lib/modelcraft/modelcraft ~/.local/bin/mc
```

#### Build from source

```bash
git clone https://github.com/zhang-hongshen/modelcraft-cli.git
cd modelcraft-cli
xcodebuild build \
  -scheme modelcraft-cli \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/DerivedData
```

Keep the built `modelcraft` binary together with the `*.bundle` directories from `build/DerivedData/Build/Products/Release`, and symlink `modelcraft` (and `mc`) onto your `PATH`.

### First run

Open your repository and start an interactive session with `modelcraft` (or `mc`):

```bash
cd /path/to/your-project
mc
```

If you don't have a local model installed yet, search and download one right inside the session:

```text
/model search qwen
/model pull mlx-community/Qwen3-8B-4bit
```

You can also launch with a different working root or an initial prompt:

```bash
mc --cd /path/to/project
mc "Inspect this repository and explain its architecture"
```

---

## CLI options

| Option | Description |
| --- | --- |
| `-C, --cd <DIR>` | Tell the agent to use the specified directory as its working root |
| `--version`, `-h, --help` | Print version or help |

---

## Interactive workflow

- **Streaming, persistent composer & message queue**: streams replies and tool progress above a live composer box—type follow-up prompts while the assistant is responding and press `Enter` to queue them (press `↑` on an empty prompt to edit the last queued message).
- **Interactive approvals & prompts**: review tool calls (`y` allow once, `a` always allow, `n` deny) and answer structured `request_user_input` prompts directly in the terminal.
- **Skills (`$<skill>`)**: invoke a skill inline in any prompt with `$<skill-name>` (for example `$review check the diff`). Run `/skills` to see discovered skills.
- **Clipboard paste (`Ctrl+V`)**: paste screenshots, images, videos, audio, or PDFs directly from the macOS clipboard into the composer—they appear as inline tokens such as `[IMAGE #1]` or `[PDF #1]` and are attached when you send the message.
- **Shell escape (`!<command>`)**: prefix any line with `!` (for example `!git status`) to run a local shell command immediately in the working directory.
- **Multi-line input**: wrap blocks in `"""` on their own lines, or end a line with `\` to continue on the next line.
- **Quick permission cycling (`Shift+Tab`)**: press `Shift+Tab` in the composer at any time to cycle through permission levels without losing your current input.
- **Session controls**: press `Ctrl+C` to cancel an active turn cleanly; press `Ctrl+D` or enter `/exit` (`/quit`, `/q`) to leave.

---

## Permission levels

Use `/permission` (or press `Shift+Tab` in the composer) to change the permission level for the current session. CLI permission changes never overwrite ModelCraft desktop settings.

| Level | Description |
| --- | --- |
| `ask` | Prompt for approval before edits or commands |
| `auto` *(default)* | Edit inside the workspace automatically; ask for sensitive actions |
| `full-access` | Run tools without asking for approval |

---

## Status line (`/statusline`)

Run `/statusline` to customize the right-aligned footer status line below the prompt: use `↑`/`↓` to navigate, `Space` to toggle items, `←`/`→` to reorder, `r` to reset defaults, and `Enter` to save. Items whose data is unavailable (such as `git-branch` outside a Git repository) are omitted automatically.

Available items:

- `current-dir` — working directory *(default)*
- `permission` — current permission level *(default)*
- `model` — active local model *(default)*
- `context-used` — used context window percentage *(default)*
- `git-branch` — current Git branch
- `context-remaining` — remaining context window percentage
- `context-window` — model context window size
- `thread-name` — current thread title or short ID

You can also pass items directly (`/statusline current-dir permission model context-used`) or reset with `/statusline reset`.

---

## Slash commands

| Command | Description |
| --- | --- |
| `/resume [id]` | Resume a saved thread in the current project |
| `/delete` | Delete the current thread and start a fresh one |
| `/rewind [turn]` | Interactively choose a conversation turn to rewind to (or pass a turn number) |
| `/new` | Clear the terminal and start a fresh thread |
| `/compact` | Compact conversation context |
| `/model [query]` | Switch installed local model, or run `/model search <q>`, `/model pull <id>`, `/model remove [query]` (`/model rm`) |
| `/dir [path\|rm]` | Browse, search, add, or remove (`/dir rm`) extra writable working directories (alias `/add-dir`) |
| `/permission [level]` | Choose or set permission level (`ask`, `auto`, `full-access`) |
| `/statusline` | Configure footer status line items and order |
| `/skills` | List discovered skills (invoke inline with `$<skill-name>`) |
| `/tasks` | Show tasks/tickets in the current project |
| `/diff` | Show `git status -s` and `git diff --stat` in the working directory |
| `/help`, `/?` | Show available commands |
| `/exit`, `/quit`, `/q` | Exit the session |

---

## Environment variables

- `NO_COLOR`: disable ANSI color output.
- `CLICOLOR_FORCE=1`: force ANSI color output even when output is not a TTY.

---

## License

MIT License. See [LICENSE](LICENSE).
