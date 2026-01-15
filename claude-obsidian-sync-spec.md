# Claude Code → Obsidian 自動同期ツール 仕様書

## 概要

Claude Codeの全プロジェクトの会話履歴を自動的にObsidianにエクスポートするツール。

参考実装: https://zenn.dev/pepabo/articles/ffb79b5279f6ee

## 要件

### 機能要件

1. `${HOME}/.claude/projects/` 配下の**全プロジェクト**を監視対象とする
2. 各セッション（`.jsonl`ファイル）ごとに1つのMarkdownファイルを生成する
3. ホワイトリスト/ブラックリストによるプロジェクトのフィルタリング
4. 5秒ごとにポーリングして新しい会話を検知・追記

### 非機能要件

- macOS環境で動作（LaunchAgentで常駐）
- bashスクリプトで実装
- `jq` コマンドを使用

---

## 出力ファイル仕様

### ファイル名形式

```
{YYYY-MM-DD}-{プロジェクト名}-{連番}.md
```

### 例

```
2026-01-15--Users-you-project-a-001.md
2026-01-15--Users-you-project-a-002.md
2026-01-15--Users-you-project-b-001.md
```

### ルール

| 項目 | 仕様 |
|-----|------|
| 日付 | セッション開始日を使用（日をまたいでも1ファイル） |
| プロジェクト名 | `${HOME}/.claude/projects/` 配下のディレクトリ名をそのまま使用 |
| 連番 | その日・そのプロジェクトで何番目のセッションか（001, 002, ...） |

### 出力先

```
<ホームディれ公取>/Documents/Obsidian
```

※ スクリプト内で変数として定義し、変更可能にする

---

## 状態管理

### ファイル

```
${HOME}/.claude/sync-state.json
```

### 形式

```json
{
  "{プロジェクト名}/{セッションID}": {
    "lastLine": 50,
    "outputFile": "2026-01-15--Users-you-project-a-001.md"
  },
  "-Users-you-project-a/abc123def456": {
    "lastLine": 50,
    "outputFile": "2026-01-15--Users-you-project-a-001.md"
  },
  "-Users-you-project-b/xyz789": {
    "lastLine": 30,
    "outputFile": "2026-01-15--Users-you-project-b-001.md"
  }
}
```

### 用途

- `lastLine`: そのセッションファイルで処理済みの行番号
- `outputFile`: そのセッションに対応するObsidian側のファイル名（連番の紐付けに使用）

---

## フィルタ設定

### ファイル

```
${HOME}/claude-obsidian-sync/obsidian-sync-config.json
```

### 形式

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

### ルール

| 項目 | 仕様 |
|-----|------|
| デフォルト動作 | 全プロジェクトを対象（blacklistモード） |
| mode | `"whitelist"` または `"blacklist"` |
| パターンマッチ | ワイルドカード（`*`）対応 |

### 動作

- `mode: "blacklist"`: blacklistにマッチしないプロジェクトを対象
- `mode: "whitelist"`: whitelistにマッチするプロジェクトのみ対象

### 設定ファイルが存在しない場合

全プロジェクトを対象とする（blacklistモード、リスト空）

---

## 監視対象

### 対象ディレクトリ

```
${HOME}/.claude/projects/*/
```

### 対象ファイル

- 拡張子: `.jsonl`
- 更新時間: 過去60分以内（`-mmin -60`）
- サイズ: 1000バイト以上（`-size +1000c`）

### 除外

- `subagents/` 配下のファイル

---

## ファイル構成

```
${HOME}/claude-obsidian-sync/
├── watch-and-save.sh              # メインスクリプト
├── obsidian-sync-config.json      # フィルタ設定
├── sync-state.json                # 同期状態
└── logs/
    ├── obsidian-sync.log          # 標準出力ログ
    └── obsidian-sync-error.log    # エラーログ

${HOME}/Library/LaunchAgents/
└── com.claude.obsidian-sync.plist # LaunchAgent設定

${HOME}/obsidian/claude/                 # 出力先
└── *.md
```

---

## 処理フロー

### メインループ（5秒ごと）

```
1. ${HOME}/.claude/projects/ 配下の全プロジェクトを列挙
2. 各プロジェクトについて:
   a. フィルタ設定をチェック（対象外ならスキップ）
   b. 過去60分以内に更新された .jsonl ファイルを検索（subagents除外）
   c. 各セッションファイルについて:
      i.   sync-state.json から lastLine を取得（なければ0）
      ii.  セッションファイルの現在の行数を取得
      iii. 新しい行があれば処理:
           - 初回の場合: 連番を決定し、outputFile を sync-state.json に記録
           - 新しい行からユーザー/アシスタントのメッセージを抽出
           - ノイズ（システムメッセージ等）を除去
           - Obsidianファイルに追記
           - lastLine を更新
      iv.  Git commit（オプション、サイレント）
```

### 連番の決定ロジック

新規セッションの場合:

```
1. sync-state.json から、同じ日付・同じプロジェクトの outputFile を検索
2. 最大の連番を取得
3. +1 した値を新しい連番とする
4. 該当がなければ 001 から開始
```

---

## JSONLのパース仕様

### 抽出対象

- `type: "user"` のメッセージ
- `type: "assistant"` のメッセージ

### 除外対象（ノイズ）

ユーザーメッセージで以下を含むもの:
- `<local-command`
- `<command-name>`
- `<system-reminder>`
- `<task-notification>`

アシスタントメッセージで以下を含むもの:
- `No response requested` で始まるテキスト

### 出力形式

```markdown
# ユーザー

{メッセージ内容}

---
# Claude

{メッセージ内容}

---
```

---

## LaunchAgent設定

### ファイル

```
${HOME}/Library/LaunchAgents/com.claude.obsidian-sync.plist
```

```
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.claude.obsidian-sync</string>

    <key>ProgramArguments</key>
    <array>
        <string>${HOME}/claude-obsidian-sync/watch-and-save.sh</string>
    </array>

    <key>RunAtLoad</key>
    <true/>

    <key>KeepAlive</key>
    <true/>

    <key>StandardOutPath</key>
    <string>${HOME}/claude-obsidian-sync/logs/obsidian-sync.log</string>

    <key>StandardErrorPath</key>
    <string>${HOME}/claude-obsidian-sync/logs/obsidian-sync-error.log</string>

    <key>WorkingDirectory</key>
    <string>${HOME}</string>

    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
</dict>
</plist>
```

### 設定内容

- `RunAtLoad`: true（ログイン時に自動起動）
- `KeepAlive`: true（クラッシュ時に自動再起動）
- 標準出力: `${HOME}/claude-obsidian-sync/logs/obsidian-sync.log`
- 標準エラー: `${HOME}/claude-obsidian-sync/logs/obsidian-sync-error.log`

---

## 初期セットアップ手順

```bash
# 1. 必要なディレクトリを作成
mkdir -p ${HOME}/claude-obsidian-sync/logs
mkdir -p ${HOME}/obsidian/claude

# 2. スクリプトを配置
# watch-and-save.sh を ${HOME}/claude-obsidian-sync/ に配置
chmod +x ${HOME}/claude-obsidian-sync/watch-and-save.sh

# 3. 設定ファイルを作成（オプション）
# ${HOME}/claude-obsidian-sync/obsidian-sync-config.json を作成

# 4. LaunchAgentを配置・有効化
# com.claude.obsidian-sync.plist を ${HOME}/Library/LaunchAgents/ に配置
launchctl load ${HOME}/Library/LaunchAgents/com.claude.obsidian-sync.plist

# 5. 動作確認
launchctl list | grep claude
tail -f ${HOME}/claude-obsidian-sync/logs/obsidian-sync.log
```

---

## 注意事項

- `jq` コマンドが必要（`brew install jq`）
- Git連携はオプション（Obsidianディレクトリがgitリポジトリの場合のみ動作）
- セッションファイルのタイムスタンプはUTCで記録されている可能性があるため、日付変換時に注意
