# Smart Commit

> AI-powered conventional commits with interactive file staging

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT) [![Version](https://img.shields.io/badge/version-1.0.0-blue.svg)](https://github.com/clark-14/smart-commit) [![Stars](https://img.shields.io/github/stars/clark-14/smart-commit?style=social)](https://github.com/clark-14/smart-commit/stargazers)

## ✨ Features

- 🧠 **AI-Powered** - Analyzes your changes and generates conventional commit messages
- 📝 **Smart File Staging** - Interactive UI to add files if you forgot `git add`
- ⚡ **Fast Mode** - One-command commit for quick workflows
- 📖 **Verbose Mode** - Detailed commit messages with explanations
- 🎨 **Beautiful UI** - Clean, colorful terminal interface
- 🔄 **Regenerate** - Not happy? Regenerate the message instantly
- ⚙️ **Configurable** - Customize prompts and behavior

## 🚀 Quick Start

### Prerequisites

- **zsh** (macOS default, or install on Linux)
- **git** (obviously 😉)
- **[Ollama](https://ollama.ai/)** with a model. The script picks the first installed one of `qwen2.5-coder:7b`, `llama3.1:8b`, `mistral` (or set `SMART_COMMIT_MODEL`)
- **timeout** (optional, recommended): macOS does not ship it. `brew install coreutils` gives you `gtimeout`, which the script uses to cap slow model calls

```bash
# Install Ollama
curl -fsSL https://ollama.ai/install.sh | sh

# Pull a model (mistral is the tested default)
ollama pull mistral
```

### Installation

**Option 1: One-liner (Recommended)**

```bash
curl -sSL https://raw.githubusercontent.com/clark-14/smart-commit/main/install.sh | bash
```

**Option 2: Manual**

```bash
# Clone the repo
git clone https://github.com/clark-14/smart-commit.git
cd smart-commit

# Make executable
chmod +x smart-commit.sh

# Move to PATH
sudo mv smart-commit.sh /usr/local/bin/smart-commit
```

**Option 3: Git alias (Recommended)**

```bash
# Add to git config
git config --global alias.sc '!smart-commit.sh'

# Now use it with:
git sc
```

**Option 4: Shell alias**

```bash
# Add to ~/.zshrc
echo 'alias sc="smart-commit.sh"' >> ~/.zshrc
source ~/.zshrc

# Now use it with:
sc
```

## 📖 Usage

### Basic Usage

```bash
git sc                    # Interactive mode with AI
# or
sc                        # If using shell alias
```

The interactive flow:

1. The AI summarizes each staged file, then proposes a **type** and a **scope**.
2. You confirm them: press **Enter** to accept the suggestion, type another type or number, or `-` for no scope.
3. The commit message is generated and shown. Choose `[c]` commit, `[e]` edit, `[r]` regenerate, `[d]` discard.

Type and scope suggestions are checked before use: a type is taken from the file paths when they are unambiguous (only tests, only docs, only CI, only lock files), and a scope that is not a short slug is dropped.

### Flags

```bash
git sc --fast             # No prompts: AI picks type and scope, commits right away
git sc --verbose          # Subject + body explaining what changed and why
git sc --no-ai            # Manual commit (no AI)
git sc --no-test          # Leave test files out of the analysis
git sc --config           # Show resolved model, limits and prompt sources
git sc --help             # Show usage
```

Messages are short by default (subject only, max 72 characters). Use `--verbose` when the commit needs context in the body; the body is wrapped at 72 columns.

### Examples

**Scenario 1: You forgot to `git add`**

```bash
# No files staged yet
$ git sc

⚠ No files staged for commit

Modified/Untracked files:
1) M src/app.js
2) M src/utils.js
3) ? README.md

Add files to commit:
  a) Add all
  1,2,3) Add specific files (comma-separated)
  q) Quit

Your choice: 1,3
✓ Staged: src/app.js
✓ Staged: README.md
```

**Scenario 2: Quick commit**

```bash
$ git add .
$ git sc --fast

🧠 Analyzing 3 file(s)...
🧠 Generating commit message...
✓ Commit successful!
```

**Scenario 3: Detailed commit**

```bash
$ git add .
$ git sc --verbose

📄 src/auth.service.ts
  → validate jwt expiry before issuing a session

📄 src/user.controller.ts
  → return a token on successful login

Type [feat]:            # Enter accepts the suggestion
Scope [auth]:           # Enter accepts the suggestion

────────────────────────────────────────
Proposed commit message:

feat(auth): issue jwt tokens on login

Login now returns a signed token and the middleware rejects expired
tokens on protected routes. Sessions can be stateless, so the
server no longer has to store them.

────────────────────────────────────────

[c] commit   [e] edit   [r] regenerate   [d] discard: c
✓ Commit successful!
```

(The output above is illustrative. Actual wording depends on your diff and model.)

## ⚙️ Configuration

### Custom Prompts

Create custom prompts in `~/.config/smart-commit/prompts/`:

```bash
# View current configuration and which prompt files are in use
git sc --config

# Create the user prompt directory and copy the defaults you want to change
mkdir -p ~/.config/smart-commit/prompts
cp /path/to/smart-commit/prompts/file_prompt.txt ~/.config/smart-commit/prompts/

# Edit the copy
vim ~/.config/smart-commit/prompts/file_prompt.txt
```

Prompt files:

| File                          | Used for                                              |
| ----------------------------- | ----------------------------------------------------- |
| `file_prompt.txt`             | one-sentence summary per changed file                 |
| `type_prompt.txt`             | proposes commit type and scope                        |
| `final_prompt_nonverbose.txt` | subject-only message                                  |
| `final_prompt_verbose.txt`    | subject plus body                                     |

The script loads each prompt with this priority:

1. `~/.config/smart-commit/prompts/`
2. `./prompts/` in this repository
3. embedded defaults inside `smart-commit.sh`

Copy only the files you change: a copied file overrides the defaults for good, so it will not pick up later improvements. The installer no longer copies prompts for this reason.

### Environment Variables

You can customize behavior with environment variables in `~/.zshrc`:

```bash
# Ollama model (default: first installed of qwen2.5-coder:7b, llama3.1:8b, mistral)
export SMART_COMMIT_MODEL="mistral"

# Timeout per model call, in seconds (default 120)
export SMART_COMMIT_TIMEOUT=120

# Subject length limit (default 72, the usual git and GitHub display width)
export SMART_COMMIT_SUBJECT_MAX_LENGTH=72

# Body limit and wrap width for --verbose (defaults 500 and 72)
export SMART_COMMIT_BODY_MAX_LENGTH=500
export SMART_COMMIT_BODY_WRAP=72

# Maximum diff characters sent per file (default 6000)
export SMART_COMMIT_MAX_DIFF_CHARS=6000
```

Shorter diffs make answers faster and more precise. Lower `SMART_COMMIT_MAX_DIFF_CHARS` if the model is slow.

## 🎯 Supported Commit Types

Following [Conventional Commits](https://www.conventionalcommits.org/):

| Type       | Description                               |
| ---------- | ----------------------------------------- |
| `feat`     | New feature                               |
| `fix`      | Bug fix                                   |
| `docs`     | Documentation changes                     |
| `style`    | Code style (formatting, semicolons, etc.) |
| `refactor` | Code refactoring                          |
| `perf`     | Performance improvements                  |
| `test`     | Adding tests                              |
| `chore`    | Maintenance tasks                         |
| `ci`       | CI/CD changes                             |
| `build`    | Build system changes                      |

## 🛠 Troubleshooting

### "Ollama not found"

```bash
# Install Ollama
curl -fsSL https://ollama.ai/install.sh | sh
ollama pull mistral
```

### "AI unavailable: model ... is not installed"

```bash
# See what is installed, then pull the model you want
ollama list
ollama pull mistral
```

### "AI unavailable: ollama server is not reachable"

```bash
# Start the server
ollama serve
```

### "--fast needs a working model"

`--fast` commits without asking, so it refuses to run without the AI. Run `git sc` without `--fast`, or use `git sc --no-ai` for a manual message.

### "AI could not produce a commit message"

Run the script without `--fast` to enter the description yourself, or press `r` to regenerate.

### "Command not found: smart-commit"

```bash
# Option 1: Check if it's in PATH
which smart-commit.sh

# Option 2: Check PATH variable
echo $PATH

# Option 3: Use full path
~/path/to/smart-commit.sh

# Option 4: Add to PATH in ~/.zshrc
echo 'export PATH="$HOME/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc

# Option 5: Create shell alias
echo 'alias sc="~/path/to/smart-commit.sh"' >> ~/.zshrc
source ~/.zshrc
```

### Colors not working

```bash
# Make sure you're using a terminal that supports ANSI colors
# iTerm2, Terminal.app, Alacritty, Hyper, etc.

# Test colors
echo -e "\033[0;32mGreen\033[0m"
```

### Script doesn't have execute permission

```bash
chmod +x ~/path/to/smart-commit.sh
```

## 🤝 Contributing

Contributions are welcome! Here's how:

1. Fork the repo
2. Create a feature branch (`git checkout -b feature/amazing`)
3. Commit using **this tool** 😉 (`git sc`)
4. Push to the branch (`git push origin feature/amazing`)
5. Open a Pull Request

## 💖 Support

If you find this tool useful, consider:

- ⭐ [Star the repo](https://github.com/clark-14/smart-commit)
- ☕ [Buy me a coffee](https://buymeacoffee.com/clark14)
- 💖 [Become a sponsor](https://github.com/sponsors/clark-14)
- 🐛 [Report bugs](https://github.com/clark-14/smart-commit/issues)
- 💡 [Request features](https://github.com/clark-14/smart-commit/issues)
- 🔀 [Contribute code](https://github.com/clark-14/smart-commit/pulls)

## 📄 License

MIT License

Copyright (c) 2025 Giuseppe Gusmeroli

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## 🙏 Acknowledgments

- Powered by [Ollama](https://ollama.ai/)
- Based on [Conventional Commits](https://www.conventionalcommits.org/)

---

**Made by [Giuseppe Gusmeroli](https://github.com/clark-14)**
