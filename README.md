# voice2memo (Notion Edition)

iPhoneのボイスメモを自動で文字起こしし、**Notion データベース** に登録するスクリプトです。  
AIによる自動タイトル生成・カテゴリ分類・タグ付けに対応しています。

元のスクリプト: [rkmt/voice2memo](https://github.com/rkmt/voice2memo)（Apple Notes版）

## 変更点

| 項目 | 元のスクリプト | Notion Edition |
|------|--------------|----------------|
| 出力先 | Apple Notes (AppleScript) | Notion データベース (API) |
| タイトル | 文字起こし1行目 | AI自動生成 |
| 分類 | なし | AI自動分類（カテゴリ + タグ） |
| APIキー管理 | スクリプト内 | `.env` ファイル |

## 必要なもの

### ソフトウェア
- macOS（iCloudボイスメモ同期のため）
- [ffmpeg](https://ffmpeg.org/) — `brew install ffmpeg`
- [whisper-cli](https://github.com/vatsalaggarwal/whisper-cli) — `pip install whisper-cli`
- [jq](https://stedolan.github.io/jq/) — `brew install jq`
- Whisper モデルファイル（例: `ggml-large-v3-turbo-q5_0.bin`）

### APIキー
1. **Notion API Key** — [Notion Integrations](https://www.notion.so/my-integrations) で作成
2. **OpenAI API Key**（任意）— [OpenAI Platform](https://platform.openai.com/api-keys) で取得

## セットアップ

### 1. Notion側の準備

1. [Notion Integrations](https://www.notion.so/my-integrations) で新規 Integration を作成
2. **Internal Integration Secret** をコピー

3. Notionに「ボイスメモ」データベースを作成し、以下のプロパティを追加：

   | プロパティ名 | 型 |
   |---|---|
   | タイトル | title（デフォルト） |
   | 録音日時 | Date |
   | カテゴリ | Select |
   | タグ | Multi-select |
   | 文字起こし原文 | Rich text |
   | 元ファイル名 | Rich text |

4. データベースページの「…」→「コネクトの追加」→ 作成した Integration を接続

5. データベースURLから ID を取得：
   ```
   https://www.notion.so/xxxxxxxxxxxxxxxxx?v=...
                        ^^^^^^^^^^^^^^^^^ ← この部分がID
   ```

### 2. 設定ファイルの作成

```bash
cp .env.example .env
```

`.env` を編集して各値を設定：

```bash
# Mac側のパス
AUDIO_DIR="/Users/あなたのユーザー名/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings"
TRANSCRIBE_DIR="/Users/あなたのユーザー名/voice2memo/transcriptions"
MODEL="/path/to/whisper.cpp/models/ggml-large-v3-turbo-q5_0.bin"

# Notion API
NOTION_API_KEY="secret_xxxxx"
NOTION_DATABASE_ID="xxxxx"

# OpenAI API（空欄ならAI分類スキップ）
OPENAI_API_KEY="sk-xxxxx"
```

### 3. 実行

```bash
chmod +x transcribe_and_post.sh
./transcribe_and_post.sh
```

### 4. 定期実行（オプション）

cron で5分おきに自動実行：

```bash
crontab -e
```

以下を追加：
```
*/5 * * * * /path/to/voice2memo/transcribe_and_post.sh >> /path/to/voice2memo/log.txt 2>&1
```

## AI分類について

OpenAI API（GPT-5 nano）を使用して、文字起こしテキストから以下を自動生成します：

- **タイトル** — 内容を要約した20文字以内のタイトル
- **カテゴリ** — 仕事 / アイデア / タスク / メモ / 日記 / 学習 / その他
- **タグ** — 関連キーワード（1〜3個）

`OPENAI_API_KEY` を設定しない場合、AI分類をスキップし、文字起こし1行目をタイトルとして使用します。

## ライセンス

(c) Jun Rekimoto (元のスクリプト)  
Notion Edition modifications are provided as-is.
