#!/bin/bash

# ============================================================
# voice2memo - Notion Edition
# ボイスメモを文字起こしし、Notion データベースに登録するスクリプト
#
# 元のスクリプト: https://github.com/rkmt/voice2memo
# 変更点: Apple Notes → Notion API + AI自動分類
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# .env ファイルの読み込み
if [ -f "$SCRIPT_DIR/.env" ]; then
    source "$SCRIPT_DIR/.env"
else
    echo "エラー: .env ファイルが見つかりません"
    echo ".env.example をコピーして .env を作成し、設定値を入力してください"
    echo "  cp .env.example .env"
    exit 1
fi

# 必須設定の確認
if [ -z "$NOTION_API_KEY" ] || [ "$NOTION_API_KEY" = "secret_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" ]; then
    echo "エラー: NOTION_API_KEY が未設定です。.env ファイルを確認してください"
    exit 1
fi

if [ -z "$NOTION_DATABASE_ID" ] || [ "$NOTION_DATABASE_ID" = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" ]; then
    echo "エラー: NOTION_DATABASE_ID が未設定です。.env ファイルを確認してください"
    exit 1
fi

# jq の存在確認
if ! command -v jq &> /dev/null; then
    echo "エラー: jq がインストールされていません"
    echo "  brew install jq"
    exit 1
fi

# ============================================================
# 関数定義
# ============================================================

# 日時文字列を変換する関数（元のスクリプトから継承）
format_datetime() {
    local dt=$1
    local year=${dt:0:4}
    local month=${dt:4:2}
    local day=${dt:6:2}
    local hour=${dt:9:2}
    local minute=${dt:11:2}
    local second=${dt:13:2}

    # 月・日の先頭の0を削除
    month=${month#0}
    day=${day#0}

    echo "${year}年${month}月${day}日 ${hour}時${minute}分${second}秒"
}

# 日時文字列を ISO 8601 形式に変換する関数（Notion API 用）
format_datetime_iso() {
    local dt=$1
    local year=${dt:0:4}
    local month=${dt:4:2}
    local day=${dt:6:2}
    local hour=${dt:9:2}
    local minute=${dt:11:2}
    local second=${dt:13:2}

    echo "${year}-${month}-${day}T${hour}:${minute}:${second}+09:00"
}

# テキストを2000文字ごとに分割して paragraph ブロックの JSON 配列を生成
generate_content_blocks() {
    local text="$1"
    local blocks="[]"
    local chunk_size=2000

    while [ -n "$text" ]; do
        # 先頭から chunk_size 文字を取得
        local chunk="${text:0:$chunk_size}"
        # 残りのテキスト
        text="${text:$chunk_size}"

        # JSON エスケープ（jq を使用）
        local escaped_chunk
        escaped_chunk=$(echo -n "$chunk" | jq -Rs '.')

        # paragraph ブロックを追加
        blocks=$(echo "$blocks" | jq --argjson content "$escaped_chunk" \
            '. + [{
                "object": "block",
                "type": "paragraph",
                "paragraph": {
                    "rich_text": [{
                        "type": "text",
                        "text": { "content": $content }
                    }]
                }
            }]')
    done

    echo "$blocks"
}

# AI 分類（OpenAI API）
classify_memo() {
    local text="$1"

    # OPENAI_API_KEY が未設定ならフォールバック
    if [ -z "$OPENAI_API_KEY" ] || [ "$OPENAI_API_KEY" = "sk-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" ]; then
        local fallback_title
        fallback_title=$(echo "$text" | head -n 1 | cut -c 1-50)
        if [ -z "$fallback_title" ]; then
            fallback_title="無題のメモ"
        fi
        echo "{\"title\": $(echo -n "$fallback_title" | jq -Rs '.'), \"category\": \"メモ\", \"tags\": []}"
        return 0
    fi

    # テキストが長すぎる場合は先頭3000文字に制限（コスト削減）
    local input_text="${text:0:3000}"
    local escaped_text
    escaped_text=$(echo -n "$input_text" | jq -Rs '.')

    local prompt="あなたはボイスメモを分類するアシスタントです。
以下の文字起こしテキストを分析し、JSONで回答してください。

- title: 内容を要約した簡潔なタイトル（20文字以内）
- category: 以下から最も適切な1つを選択
  [仕事, アイデア, タスク, メモ, 日記, 学習, その他]
- tags: 内容に関連するキーワードタグ（1〜3個）

JSONのみで回答し、他の文章は出力しないでください。"

    local escaped_prompt
    escaped_prompt=$(echo -n "$prompt" | jq -Rs '.')

    local response
    response=$(curl -s -w "\n%{http_code}" "https://api.openai.com/v1/chat/completions" \
        -H "Authorization: Bearer ${OPENAI_API_KEY}" \
        -H "Content-Type: application/json" \
        -d "$(jq -n \
            --argjson prompt "$escaped_prompt" \
            --argjson text "$escaped_text" \
            '{
                "model": "gpt-5-nano",
                "messages": [
                    {"role": "system", "content": $prompt},
                    {"role": "user", "content": $text}
                ],
                "temperature": 0.3,
                "response_format": {"type": "json_object"}
            }'
        )")

    local http_code
    http_code=$(echo "$response" | tail -n 1)
    local body
    body=$(echo "$response" | sed '$d')

    if [ "$http_code" != "200" ]; then
        echo "  ⚠ AI分類に失敗 (HTTP $http_code)、フォールバックを使用" >&2
        local fallback_title
        fallback_title=$(echo "$text" | head -n 1 | cut -c 1-50)
        if [ -z "$fallback_title" ]; then
            fallback_title="無題のメモ"
        fi
        echo "{\"title\": $(echo -n "$fallback_title" | jq -Rs '.'), \"category\": \"メモ\", \"tags\": []}"
        return 0
    fi

    # レスポンスから content を抽出
    local ai_result
    ai_result=$(echo "$body" | jq -r '.choices[0].message.content')

    # JSON として有効か検証
    if echo "$ai_result" | jq empty 2>/dev/null; then
        echo "$ai_result"
    else
        echo "  ⚠ AI応答のJSON解析に失敗、フォールバックを使用" >&2
        local fallback_title
        fallback_title=$(echo "$text" | head -n 1 | cut -c 1-50)
        echo "{\"title\": $(echo -n "$fallback_title" | jq -Rs '.'), \"category\": \"メモ\", \"tags\": []}"
    fi
}

# Notion データベースにページを作成
post_to_notion() {
    local title="$1"
    local category="$2"
    local tags_json="$3"
    local recording_date_iso="$4"
    local transcription="$5"
    local original_filename="$6"
    local content_blocks="$7"

    # transcription が2000文字を超える場合は切り詰め（プロパティ用）
    local truncated_transcription="${transcription:0:2000}"
    local escaped_transcription
    escaped_transcription=$(echo -n "$truncated_transcription" | jq -Rs '.')

    local escaped_title
    escaped_title=$(echo -n "$title" | jq -Rs '.')

    local escaped_filename
    escaped_filename=$(echo -n "$original_filename" | jq -Rs '.')

    # multi_select の tags 配列を構築
    local notion_tags
    notion_tags=$(echo "$tags_json" | jq '[.[] | {"name": .}]')

    # date プロパティ
    local date_prop="null"
    if [ -n "$recording_date_iso" ]; then
        date_prop=$(jq -n --arg d "$recording_date_iso" '{"start": $d}')
    fi

    # リクエストボディを構築
    local request_body
    request_body=$(jq -n \
        --arg db_id "$NOTION_DATABASE_ID" \
        --argjson title "$escaped_title" \
        --arg category "$category" \
        --argjson tags "$notion_tags" \
        --argjson date "$date_prop" \
        --argjson transcription "$escaped_transcription" \
        --argjson filename "$escaped_filename" \
        --argjson children "$content_blocks" \
        '{
            "parent": { "database_id": $db_id },
            "properties": {
                "タイトル": {
                    "title": [{ "text": { "content": $title } }]
                },
                "カテゴリ": {
                    "select": { "name": $category }
                },
                "タグ": {
                    "multi_select": $tags
                },
                "録音日時": {
                    "date": $date
                },
                "文字起こし原文": {
                    "rich_text": [{ "text": { "content": $transcription } }]
                },
                "元ファイル名": {
                    "rich_text": [{ "text": { "content": $filename } }]
                }
            },
            "children": $children
        }')

    local response
    response=$(curl -s -w "\n%{http_code}" -X POST "https://api.notion.com/v1/pages" \
        -H "Authorization: Bearer ${NOTION_API_KEY}" \
        -H "Content-Type: application/json" \
        -H "Notion-Version: 2022-06-28" \
        -d "$request_body")

    local http_code
    http_code=$(echo "$response" | tail -n 1)
    local body
    body=$(echo "$response" | sed '$d')

    if [ "$http_code" = "200" ]; then
        local page_url
        page_url=$(echo "$body" | jq -r '.url // "URL不明"')
        echo "  ✅ Notion に登録完了: $page_url"
        return 0
    else
        local error_msg
        error_msg=$(echo "$body" | jq -r '.message // "不明なエラー"')
        echo "  ❌ Notion 登録失敗 (HTTP $http_code): $error_msg" >&2
        return 1
    fi
}

# ============================================================
# メイン処理
# ============================================================

echo "=========================================="
echo " voice2memo (Notion Edition)"
echo " $(date '+%Y-%m-%d %H:%M:%S')"
echo "=========================================="

# 一時ディレクトリの作成
mkdir -p "$TEMP_DIR"
mkdir -p "$TRANSCRIBE_DIR"

# 音声ファイルの処理
processed=0
skipped=0
errors=0

for audio_file in "$AUDIO_DIR"/*.m4a; do
    # ファイルが存在しない場合（glob がマッチしなかった場合）
    [ -f "$audio_file" ] || continue

    basename=$(basename "$audio_file" .m4a)
    output_file="$TRANSCRIBE_DIR/${basename}"
    txt_file="$TRANSCRIBE_DIR/${basename}.txt"

    # 既に処理済みならスキップ
    if [ -f "${txt_file}" ]; then
        skipped=$((skipped + 1))
        continue
    fi

    echo ""
    echo "--- 処理中: $basename ---"

    # Step 1: 音声変換（m4a → wav）
    echo "  [1/4] 音声変換中..."
    wav_file="$TEMP_DIR/$basename.wav"
    ffmpeg -y -i "$audio_file" -ar 16000 -ac 1 -c:a pcm_s16le "$wav_file" 2>/dev/null

    if [ ! -f "$wav_file" ]; then
        echo "  ❌ ffmpeg による変換に失敗しました"
        errors=$((errors + 1))
        continue
    fi

    # Step 2: 文字起こし（Whisper）
    echo "  [2/4] 文字起こし中..."
    whisper-cli "$wav_file" -of "$output_file" --model "$MODEL" --language ja -otxt 2>/dev/null

    # 一時 wav ファイルを削除
    rm -f "$wav_file"

    if [ ! -f "${txt_file}" ]; then
        echo "  ❌ 文字起こしに失敗しました"
        errors=$((errors + 1))
        continue
    fi

    content=$(cat "$txt_file")

    if [ -z "$content" ]; then
        echo "  ⚠ 文字起こし結果が空です、スキップします"
        skipped=$((skipped + 1))
        continue
    fi

    # Step 3: AI 分類
    echo "  [3/4] AI分類中..."
    ai_result=$(classify_memo "$content")
    ai_title=$(echo "$ai_result" | jq -r '.title // empty')
    ai_category=$(echo "$ai_result" | jq -r '.category // "メモ"')
    ai_tags=$(echo "$ai_result" | jq '.tags // []')

    if [ -z "$ai_title" ]; then
        ai_title=$(echo "$content" | head -n 1 | cut -c 1-50)
    fi

    echo "  タイトル: $ai_title"
    echo "  カテゴリ: $ai_category"
    echo "  タグ: $(echo "$ai_tags" | jq -r 'join(", ")')"

    # 録音日時の取得
    datetime_part=$(echo "$basename" | grep -o "^[0-9]\{8\} [0-9]\{6\}")
    recording_date_iso=""
    formatted_date=""

    if [ -n "$datetime_part" ]; then
        recording_date_iso=$(format_datetime_iso "$datetime_part")
        formatted_date=$(format_datetime "$datetime_part")
        # 本文末尾に録音日時を追加
        content=$(printf "%s\n\n📅 録音日時: %s" "$content" "$formatted_date")
    fi

    # ページ本文のブロックを生成
    content_blocks=$(generate_content_blocks "$content")

    # Step 4: Notion に投稿
    echo "  [4/4] Notion に投稿中..."
    post_to_notion "$ai_title" "$ai_category" "$ai_tags" "$recording_date_iso" "$content" "$basename" "$content_blocks"

    if [ $? -eq 0 ]; then
        processed=$((processed + 1))
    else
        errors=$((errors + 1))
    fi
done

echo ""
echo "=========================================="
echo " 完了: 処理=$processed件, スキップ=$skipped件, エラー=$errors件"
echo "=========================================="
