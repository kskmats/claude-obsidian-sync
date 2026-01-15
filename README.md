# Claude Code → Obsidian Sync

Automatically export Claude Code conversation history to Obsidian notes.

## About

This tool monitors all Claude Code projects under `${HOME}/.claude/projects/` and automatically exports conversation sessions to Markdown files in your Obsidian vault.

### Features

- **Automatic Monitoring**: Watches all Claude Code projects for new conversations
- **Real-time Sync**: Polls every 5 seconds to detect and append new messages
- **Project Filtering**: Whitelist/blacklist support for selective project syncing
- **Smart Organization**: One Markdown file per session with date and sequence numbering
- **Incremental Updates**: Only syncs new messages, preserving existing content
- **Background Service**: Runs as a macOS LaunchAgent for always-on syncing

### Output Format

Files are created in the format: `{YYYY-MM-DD}-{project-name}-{sequence}.md`

Example:
```
2026-01-15--Users-you-project-a-001.md
2026-01-15--Users-you-project-a-002.md
2026-01-15--Users-you-project-b-001.md
```

## Reference Implementation

This tool is based on: [https://zenn.dev/pepabo/articles/ffb79b5279f6ee](https://zenn.dev/pepabo/articles/ffb79b5279f6ee)

## Installation

### Prerequisites

- macOS
- `jq` command: `brew install jq`
- Claude Code installed
- Obsidian vault

### Setup

1. **Create necessary directories**
   ```bash
   mkdir -p ${HOME}/claude-obsidian-sync/logs
   mkdir -p ${HOME}/Documents/Obsidian
   ```

2. **Place the script**
   ```bash
   # Place watch-and-save.sh in ${HOME}/claude-obsidian-sync/
   chmod +x ${HOME}/claude-obsidian-sync/watch-and-save.sh
   ```

3. **Configure filtering (optional)**

   Create `${HOME}/claude-obsidian-sync/obsidian-sync-config.json`:
   ```json
   {
     "mode": "blacklist",
     "whitelist": [],
     "blacklist": [
       "-Users-you-secret-*",
       "-Users-you-tmp-test"
     ]
   }
   ```

4. **Install LaunchAgent**
   ```bash
   # Place com.claude.obsidian-sync.plist in ${HOME}/Library/LaunchAgents/
   launchctl load ${HOME}/Library/LaunchAgents/com.claude.obsidian-sync.plist
   ```

5. **Verify installation**
   ```bash
   launchctl list | grep claude
   tail -f ${HOME}/claude-obsidian-sync/logs/obsidian-sync.log
   ```

## Configuration

### Output Directory

Edit the script to change the output directory (default: `${HOME}/Documents/Obsidian`):

```bash
OBSIDIAN_DIR="/your/obsidian/vault/path"
```

### Filtering

- **Blacklist mode** (default): Syncs all projects except those in the blacklist
- **Whitelist mode**: Only syncs projects in the whitelist
- Supports wildcard patterns (`*`)

## License

MIT
