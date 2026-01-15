#!/usr/bin/env bash

# Claude Code → Obsidian 自動同期スクリプト
# 全プロジェクトの会話履歴を監視してObsidianにエクスポート

set -euo pipefail

# ============================================
# 設定
# ============================================
CLAUDE_PROJECTS_DIR="$HOME/.claude/projects"
OBSIDIAN_OUTPUT_DIR="$HOME/Documents/Obsidian/Claude"
STATE_FILE="$HOME/claude-obsidian-sync/sync-state.json"
CONFIG_FILE="$HOME/claude-obsidian-sync/obsidian-sync-config.json"
POLL_INTERVAL=5

# ============================================
# 初期化
# ============================================
# 状態ファイルが存在しない場合は空のJSONオブジェクトを作成
if [[ ! -f "$STATE_FILE" ]]; then
    echo '{}' > "$STATE_FILE"
fi

# 出力ディレクトリが存在しない場合は作成
mkdir -p "$OBSIDIAN_OUTPUT_DIR"

# ============================================
# フィルタ設定を読み込む
# ============================================
load_filter_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        local mode=$(jq -r '.mode // "blacklist"' "$CONFIG_FILE")
        local whitelist=$(jq -r '.whitelist // [] | join(" ")' "$CONFIG_FILE")
        local blacklist=$(jq -r '.blacklist // [] | join(" ")' "$CONFIG_FILE")
        echo "$mode|$whitelist|$blacklist"
    else
        echo "blacklist||"
    fi
}

# ============================================
# プロジェクトがフィルタ条件を満たすかチェック
# ============================================
should_process_project() {
    local project_name="$1"
    local config=$(load_filter_config)
    local mode=$(echo "$config" | cut -d'|' -f1)
    local whitelist=$(echo "$config" | cut -d'|' -f2)
    local blacklist=$(echo "$config" | cut -d'|' -f3)

    if [[ "$mode" == "whitelist" ]]; then
        # whitelistモード: リストに一致するもののみ対象
        for pattern in $whitelist; do
            if [[ "$project_name" == $pattern ]]; then
                return 0
            fi
        done
        return 1
    else
        # blacklistモード: リストに一致しないものを対象
        for pattern in $blacklist; do
            if [[ "$project_name" == $pattern ]]; then
                return 1
            fi
        done
        return 0
    fi
}

# ============================================
# セッション開始日を取得（UTC→JST変換）
# ============================================
get_session_date() {
    local jsonl_file="$1"
    local timestamp=$(head -1 "$jsonl_file" | jq -r '.timestamp // empty' 2>/dev/null || echo "")

    if [[ -z "$timestamp" ]]; then
        # timestampがない場合はファイルの更新日時を使用
        if [[ "$OSTYPE" == "darwin"* ]]; then
            date -r "$(stat -f %m "$jsonl_file")" "+%Y-%m-%d"
        else
            date -d "@$(stat -c %Y "$jsonl_file")" "+%Y-%m-%d"
        fi
    else
        # UTCからJSTに変換（+9時間）
        if [[ "$OSTYPE" == "darwin"* ]]; then
            date -j -f "%Y-%m-%dT%H:%M:%S" "${timestamp:0:19}" "+%Y-%m-%d" 2>/dev/null || \
            date -j -f "%Y-%m-%dT%H:%M:%S.%N" "${timestamp:0:23}" "+%Y-%m-%d" 2>/dev/null || \
            date "+%Y-%m-%d"
        else
            date -d "$timestamp" "+%Y-%m-%d"
        fi
    fi
}

# ============================================
# 連番を決定
# ============================================
get_next_sequence() {
    local project_name="$1"
    local session_date="$2"

    # 同じ日付・同じプロジェクトのファイルを検索
    local max_seq=0
    while IFS= read -r key; do
        local output_file=$(jq -r --arg k "$key" '.[$k].outputFile' "$STATE_FILE")
        if [[ "$output_file" == "$session_date-$project_name-"* ]]; then
            local seq=$(echo "$output_file" | sed -E "s/.*-([0-9]{3})\.md$/\1/")
            if [[ "$seq" =~ ^[0-9]+$ ]] && [[ $seq -gt $max_seq ]]; then
                max_seq=$seq
            fi
        fi
    done < <(jq -r 'keys[]' "$STATE_FILE")

    printf "%03d" $((max_seq + 1))
}

# ============================================
# メッセージを抽出してMarkdownに変換
# ============================================
extract_and_format_message() {
    local line="$1"

    # typeとmessageを抽出
    local msg_type=$(echo "$line" | jq -r '.type // empty' 2>/dev/null || echo "")

    if [[ "$msg_type" == "user" ]]; then
        # ユーザーメッセージ
        local content=$(echo "$line" | jq -r '.message.content // empty' 2>/dev/null || echo "")

        # contentが文字列でない場合（tool_resultなど）はスキップ
        if ! echo "$line" | jq -e '.message.content | type == "string"' > /dev/null 2>&1; then
            return
        fi

        # ノイズを除外
        if echo "$content" | grep -qE '<local-command|<command-name>|<system-reminder>|<task-notification>'; then
            return
        fi

        # 空のメッセージはスキップ
        if [[ -z "$content" ]]; then
            return
        fi

        echo "# ユーザー"
        echo ""
        echo "$content"
        echo ""
        echo "---"
        echo ""

    elif [[ "$msg_type" == "assistant" ]]; then
        # アシスタントメッセージ
        local text_content=""

        # message.content配列からtype="text"のものを抽出
        text_content=$(echo "$line" | jq -r '
            .message.content[]? |
            select(.type == "text") |
            .text // empty
        ' 2>/dev/null || echo "")

        # 空のメッセージはスキップ
        if [[ -z "$text_content" ]]; then
            return
        fi

        # "No response requested"で始まるものは除外
        if echo "$text_content" | grep -q "^No response requested"; then
            return
        fi

        echo "# Claude"
        echo ""
        echo "$text_content"
        echo ""
        echo "---"
        echo ""
    fi
}

# ============================================
# セッションファイルを処理
# ============================================
process_session_file() {
    local jsonl_file="$1"
    local project_name="$2"

    # セッションIDを取得（ファイル名から）
    local session_id=$(basename "$jsonl_file" .jsonl)
    local state_key="$project_name/$session_id"

    # 現在の行数を取得
    local total_lines=$(wc -l < "$jsonl_file" | tr -d ' ')

    # 状態ファイルから前回処理済みの行数を取得
    local last_line=$(jq -r --arg k "$state_key" '.[$k].lastLine // 0' "$STATE_FILE")

    # 新しい行がない場合はスキップ
    if [[ $total_lines -le $last_line ]]; then
        return
    fi

    # 出力ファイル名を取得または決定
    local output_file=$(jq -r --arg k "$state_key" '.[$k].outputFile // empty' "$STATE_FILE")

    if [[ -z "$output_file" ]]; then
        # 初回処理: 日付と連番を決定
        local session_date=$(get_session_date "$jsonl_file")
        local sequence=$(get_next_sequence "$project_name" "$session_date")
        output_file="${session_date}-${project_name}-${sequence}.md"

        # 状態ファイルを更新
        local temp_state=$(mktemp)
        jq --arg k "$state_key" \
           --arg of "$output_file" \
           --argjson ll "$last_line" \
           '.[$k] = {outputFile: $of, lastLine: $ll}' \
           "$STATE_FILE" > "$temp_state"
        mv "$temp_state" "$STATE_FILE"
    fi

    local output_path="$OBSIDIAN_OUTPUT_DIR/$output_file"

    # 新しい行を処理
    local start_line=$((last_line + 1))
    local messages_added=false

    # sedで指定範囲の行を抽出して処理
    sed -n "${start_line},${total_lines}p" "$jsonl_file" | while IFS= read -r line; do
        local formatted=$(extract_and_format_message "$line")
        if [[ -n "$formatted" ]]; then
            echo "$formatted" >> "$output_path"
            messages_added=true
        fi
    done

    # lastLineを更新
    local temp_state=$(mktemp)
    jq --arg k "$state_key" \
       --argjson ll "$total_lines" \
       '.[$k].lastLine = $ll' \
       "$STATE_FILE" > "$temp_state"
    mv "$temp_state" "$STATE_FILE"

    if [[ $messages_added == true ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] Synced: $project_name/$session_id -> $output_file"
    fi
}

# ============================================
# メインループ
# ============================================
main_loop() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starting Claude -> Obsidian sync..."
    echo "Watching: $CLAUDE_PROJECTS_DIR"
    echo "Output: $OBSIDIAN_OUTPUT_DIR"
    echo ""

    while true; do
        # 全プロジェクトを列挙
        for project_dir in "$CLAUDE_PROJECTS_DIR"/*; do
            if [[ ! -d "$project_dir" ]]; then
                continue
            fi

            local project_name=$(basename "$project_dir")

            # フィルタチェック
            if ! should_process_project "$project_name"; then
                continue
            fi

            # 条件に合う.jsonlファイルを検索
            # - 過去60分以内に更新
            # - サイズ1000バイト以上
            # - subagents配下を除外
            find "$project_dir" \
                -name "*.jsonl" \
                -type f \
                -mmin -60 \
                -size +1000c \
                ! -path "*/subagents/*" \
                2>/dev/null | while IFS= read -r jsonl_file; do

                # セッションファイルを処理
                process_session_file "$jsonl_file" "$project_name" || true
            done
        done

        # 指定秒数待機
        sleep "$POLL_INTERVAL"
    done
}

# ============================================
# エントリーポイント
# ============================================
# 単発実行モード（引数に --once を指定）
if [[ "${1:-}" == "--once" ]]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Running once..."

    for project_dir in "$CLAUDE_PROJECTS_DIR"/*; do
        if [[ ! -d "$project_dir" ]]; then
            continue
        fi

        project_name=$(basename "$project_dir")

        if ! should_process_project "$project_name"; then
            continue
        fi

        find "$project_dir" \
            -name "*.jsonl" \
            -type f \
            -mmin -60 \
            -size +1000c \
            ! -path "*/subagents/*" \
            2>/dev/null | while IFS= read -r jsonl_file; do

            process_session_file "$jsonl_file" "$project_name" || true
        done
    done

    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Done."
else
    # 継続実行モード
    main_loop
fi
