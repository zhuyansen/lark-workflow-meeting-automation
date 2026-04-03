#!/bin/bash
# ============================================================================
# 会议自动化：从纪要到待办
# 自动获取会议纪要 → 提取待办 → 创建任务 → 生成文档 → 发送通知
# ============================================================================

set -euo pipefail

# --- 颜色定义 ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# --- 默认参数 ---
DATE=""
CHAT_ID=""
MEETING_ID=""
DRY_RUN=false
USER_OPEN_ID=""  # 自动从 lark-cli auth status 获取

# --- 帮助信息 ---
usage() {
    echo -e "${BOLD}会议自动化：从纪要到待办${NC}"
    echo ""
    echo "用法: $0 [选项]"
    echo ""
    echo "选项:"
    echo "  --date YYYY-MM-DD     搜索指定日期的会议（默认：今天）"
    echo "  --chat-id oc_xxx      发送通知的群聊 ID（不指定则跳过通知）"
    echo "  --meeting-id ID       直接指定会议 ID，跳过搜索"
    echo "  --dry-run             预览模式，不实际创建任务/文档"
    echo "  -h, --help            显示帮助"
    exit 0
}

# --- 日志函数 ---
log_step() { echo -e "\n${BLUE}━━━ Step $1: $2 ━━━${NC}"; }
log_ok()   { echo -e "${GREEN}  ✓ $1${NC}"; }
log_warn() { echo -e "${YELLOW}  ! $1${NC}"; }
log_err()  { echo -e "${RED}  ✗ $1${NC}"; }
log_info() { echo -e "${CYAN}  → $1${NC}"; }

# --- 参数解析 ---
while [[ $# -gt 0 ]]; do
    case $1 in
        --date)      DATE="$2"; shift 2 ;;
        --chat-id)   CHAT_ID="$2"; shift 2 ;;
        --meeting-id) MEETING_ID="$2"; shift 2 ;;
        --dry-run)   DRY_RUN=true; shift ;;
        -h|--help)   usage ;;
        *) echo "未知参数: $1"; usage ;;
    esac
done

if [[ -z "$DATE" ]]; then
    DATE=$(date +%Y-%m-%d)
fi

# 自动获取当前用户 open_id（用于任务指派）
if [[ -z "$USER_OPEN_ID" ]]; then
    USER_OPEN_ID=$(lark-cli auth status 2>&1 | jq -r '.userOpenId // empty' 2>/dev/null || echo "")
fi

echo -e "${BOLD}${CYAN}"
echo "╔══════════════════════════════════════╗"
echo "║    会议自动化：从纪要到待办           ║"
echo "╚══════════════════════════════════════╝"
echo -e "${NC}"
echo -e "  日期: ${BOLD}$DATE${NC}"
echo -e "  群聊: ${BOLD}${CHAT_ID:-未指定（跳过通知）}${NC}"
echo -e "  模式: ${BOLD}$(if $DRY_RUN; then echo '预览模式'; else echo '正式执行'; fi)${NC}"

# ============================================================================
# Step 1: 搜索会议
# ============================================================================
log_step 1 "搜索会议"

if [[ -n "$MEETING_ID" ]]; then
    log_info "使用指定的会议 ID: $MEETING_ID"
    SELECTED_MEETING_ID="$MEETING_ID"
    MEETING_TITLE="会议 $MEETING_ID"
else
    log_info "搜索 $DATE 的会议..."

    SEARCH_RESULT=$(lark-cli vc +search --start "$DATE" --end "$DATE" --as user --format json 2>&1) || {
        log_err "搜索会议失败"
        echo "$SEARCH_RESULT" | jq -r '.error.message // .error // empty' 2>/dev/null | sed 's/^/    /'
        exit 1
    }

    MEETING_COUNT=$(echo "$SEARCH_RESULT" | jq -r '.data.items | length // 0' 2>/dev/null || echo "0")

    if [[ "$MEETING_COUNT" == "0" ]]; then
        log_warn "$DATE 没有找到会议记录"
        exit 0
    fi

    log_ok "找到 $MEETING_COUNT 个会议"

    # 显示会议列表
    echo ""
    echo -e "${BOLD}  序号  会议信息${NC}"
    echo "  ────  ────────────────────────────────────────────────"

    for i in $(seq 0 $((MEETING_COUNT - 1))); do
        DISPLAY=$(echo "$SEARCH_RESULT" | jq -r ".data.items[$i].display_info // \"未知会议\"" | head -1)
        DESC=$(echo "$SEARCH_RESULT" | jq -r ".data.items[$i].meta_data.description // \"\"")
        printf "  ${GREEN}[%d]${NC}  %s\n" "$((i+1))" "$DISPLAY"
        if [[ -n "$DESC" ]]; then
            printf "       ${CYAN}%s${NC}\n" "$DESC"
        fi
    done

    echo ""

    # 选择会议
    if [[ "$MEETING_COUNT" == "1" ]]; then
        SELECTED_IDX=0
        log_info "自动选择唯一会议"
    else
        read -p "  请选择会议序号 [1-$MEETING_COUNT]: " CHOICE
        SELECTED_IDX=$((CHOICE - 1))
        if [[ $SELECTED_IDX -lt 0 || $SELECTED_IDX -ge $MEETING_COUNT ]]; then
            log_err "无效选择"
            exit 1
        fi
    fi

    SELECTED_MEETING_ID=$(echo "$SEARCH_RESULT" | jq -r ".data.items[$SELECTED_IDX].id")
    MEETING_TITLE=$(echo "$SEARCH_RESULT" | jq -r ".data.items[$SELECTED_IDX].display_info" | head -1)

    if [[ -z "$SELECTED_MEETING_ID" || "$SELECTED_MEETING_ID" == "null" ]]; then
        log_err "无法获取会议 ID"
        exit 1
    fi

    log_ok "已选择: $MEETING_TITLE (ID: $SELECTED_MEETING_ID)"
fi

# ============================================================================
# Step 2: 获取会议纪要
# ============================================================================
log_step 2 "获取会议纪要"

log_info "正在查询妙记..."

NOTES_RAW=$(lark-cli vc +notes --meeting-ids "$SELECTED_MEETING_ID" --as user --format json 2>&1) || true
# 过滤掉 [vc +notes] 日志行，只保留 JSON
NOTES_RESULT=$(echo "$NOTES_RAW" | grep -v '^\[vc ')

NOTE_DOC_TOKEN=$(echo "$NOTES_RESULT" | jq -r '.data.notes[0].note_doc_token // empty' 2>/dev/null || echo "")

SUMMARY=""
TODOS_TEXT=""
FULL_MARKDOWN=""
DOC_TITLE_FROM_NOTES=""

if [[ -z "$NOTE_DOC_TOKEN" || "$NOTE_DOC_TOKEN" == "null" ]]; then
    log_warn "该会议没有妙记/智能纪要"
    log_info "将创建基础纪要文档"
else
    log_ok "找到妙记文档 (Token: $NOTE_DOC_TOKEN)"
    log_info "正在获取纪要内容..."

    DOC_RESULT=$(lark-cli docs +fetch --doc "$NOTE_DOC_TOKEN" --as user --format json 2>&1) || {
        log_err "获取纪要文档失败"
        DOC_RESULT="{}"
    }

    FULL_MARKDOWN=$(echo "$DOC_RESULT" | jq -r '.data.markdown // empty' 2>/dev/null || echo "")
    DOC_TITLE_FROM_NOTES=$(echo "$DOC_RESULT" | jq -r '.data.title // empty' 2>/dev/null || echo "")

    if [[ -n "$DOC_TITLE_FROM_NOTES" ]]; then
        MEETING_TITLE="$DOC_TITLE_FROM_NOTES"
    fi

    if [[ -n "$FULL_MARKDOWN" ]]; then
        # 提取总结部分（# 总结 到下一个 # 之间的内容）
        SUMMARY=$(echo "$FULL_MARKDOWN" | sed -n '/^# 总结$/,/^# /{/^# 总结$/d;/^# /d;p;}' | \
            sed 's/<[^>]*>//g' | \
            sed '/^$/N;/^\n$/d' | \
            head -30)

        # 提取待办部分（# 待办 到下一个 # 之间的内容）
        TODOS_TEXT=$(echo "$FULL_MARKDOWN" | sed -n '/^# 待办$/,/^# /{/^# 待办$/d;/^# /d;p;}' | \
            sed 's/<[^>]*>//g' | \
            grep -E '^\s*-\s*\[' || echo "")

        log_ok "获取到会议纪要"

        if [[ -n "$SUMMARY" ]]; then
            echo -e "${CYAN}  摘要预览:${NC}"
            echo "$SUMMARY" | head -5 | sed 's/^/    /'
        fi
    else
        log_warn "纪要文档内容为空"
    fi
fi

# 解析待办事项
TODO_ITEMS=()
if [[ -n "$TODOS_TEXT" ]]; then
    while IFS= read -r line; do
        # 清理待办文本：去掉 - [ ] 前缀和来源标注
        CLEAN=$(echo "$line" | sed 's/^[[:space:]]*-[[:space:]]*\[.\][[:space:]]*//' | sed 's/（来自.*）$//')
        if [[ -n "$CLEAN" ]]; then
            TODO_ITEMS+=("$CLEAN")
        fi
    done <<< "$TODOS_TEXT"
fi

TODO_COUNT=${#TODO_ITEMS[@]}
log_info "识别到 $TODO_COUNT 个待办事项"

if [[ $TODO_COUNT -gt 0 ]]; then
    echo ""
    echo -e "${BOLD}  待办事项列表:${NC}"
    for i in $(seq 0 $((TODO_COUNT - 1))); do
        echo -e "    ${GREEN}$((i+1)).${NC} ${TODO_ITEMS[$i]}"
    done
fi

# ============================================================================
# Step 3: 创建飞书任务
# ============================================================================
log_step 3 "创建飞书任务"

CREATED_TASKS=()

if [[ $TODO_COUNT -eq 0 ]]; then
    log_warn "没有待办事项，跳过任务创建"
else
    for i in $(seq 0 $((TODO_COUNT - 1))); do
        TODO_TEXT="${TODO_ITEMS[$i]}"
        # 截断过长的任务标题（飞书任务标题限制）
        TASK_SUMMARY=$(echo "$TODO_TEXT" | head -c 200)

        log_info "创建任务 $((i+1))/$TODO_COUNT: $(echo "$TASK_SUMMARY" | head -c 60)..."

        if $DRY_RUN; then
            log_ok "[预览] 将创建任务: $TASK_SUMMARY"
            CREATED_TASKS+=("$TASK_SUMMARY")
            continue
        fi

        # bot 创建任务，再指派给 user（这样 user 待办里能看到）
        TASK_RESULT=$(lark-cli task +create \
            --summary "$TASK_SUMMARY" \
            --description "来自会议「${MEETING_TITLE}」($DATE) 的待办事项" \
            --due "+7d" \
            --as bot \
            --format json 2>&1) || {
            log_err "创建任务失败: $(echo "$TASK_RESULT" | jq -r '.error.message // empty' 2>/dev/null)"
            continue
        }

        TASK_GUID=$(echo "$TASK_RESULT" | jq -r '.data.guid // .guid // "unknown"' 2>/dev/null || echo "unknown")
        TASK_URL=$(echo "$TASK_RESULT" | jq -r '.data.url // .url // empty' 2>/dev/null || echo "")
        log_ok "任务已创建 (ID: $TASK_GUID)"
        if [[ -n "$TASK_URL" && "$TASK_URL" != "null" ]]; then
            log_info "$TASK_URL"
        fi

        # 指派给用户
        if [[ "$TASK_GUID" != "unknown" ]]; then
            lark-cli task +assign --task-id "$TASK_GUID" --add "$USER_OPEN_ID" --as bot --format json >/dev/null 2>&1 && \
                log_ok "已指派给用户" || \
                log_warn "指派失败"
        fi

        CREATED_TASKS+=("$TASK_SUMMARY")
    done

    log_ok "任务创建完成: ${#CREATED_TASKS[@]}/$TODO_COUNT"
fi

# ============================================================================
# Step 4: 生成会议纪要文档
# ============================================================================
log_step 4 "生成会议纪要文档"

DOC_TITLE="会议纪要: $MEETING_TITLE"

# 如果已有妙记文档，直接使用其链接
if [[ -n "$NOTE_DOC_TOKEN" && "$NOTE_DOC_TOKEN" != "null" ]]; then
    DOC_URL="https://feishu.cn/docx/$NOTE_DOC_TOKEN"
    log_ok "已有妙记文档: $DOC_URL"
    log_info "跳过文档创建（使用已有妙记）"
else
    # 构建 Markdown 内容
    MARKDOWN_CONTENT="# $DOC_TITLE

## 会议信息
- 日期: $DATE
- 会议 ID: $SELECTED_MEETING_ID

## 会议摘要

${SUMMARY:-（该会议未开启妙记，暂无摘要）}

## 待办事项
"
    if [[ $TODO_COUNT -gt 0 ]]; then
        for item in "${TODO_ITEMS[@]}"; do
            MARKDOWN_CONTENT+="- [ ] $item
"
        done
    else
        MARKDOWN_CONTENT+="暂无待办事项
"
    fi

    MARKDOWN_CONTENT+="
---
*由会议自动化脚本生成 | $(date '+%Y-%m-%d %H:%M')*
"

    if $DRY_RUN; then
        log_ok "[预览] 将创建文档: $DOC_TITLE"
        echo -e "${CYAN}  文档内容预览:${NC}"
        echo "$MARKDOWN_CONTENT" | head -15 | sed 's/^/    /'
        DOC_URL="(dry-run)"
    else
        log_info "正在创建飞书文档..."

        DOC_RESULT=$(lark-cli docs +create \
            --title "$DOC_TITLE" \
            --markdown "$MARKDOWN_CONTENT" \
            --as bot \
            --format json 2>&1) || {
            log_err "创建文档失败"
            DOC_URL=""
        }

        if [[ -n "${DOC_RESULT:-}" ]]; then
            DOC_URL=$(echo "$DOC_RESULT" | jq -r '.url // .data.url // empty' 2>/dev/null || echo "")
            DOC_TOKEN=$(echo "$DOC_RESULT" | jq -r '.document_id // .data.document_id // empty' 2>/dev/null || echo "")

            if [[ -n "$DOC_URL" && "$DOC_URL" != "null" ]]; then
                log_ok "文档已创建: $DOC_URL"
            elif [[ -n "$DOC_TOKEN" && "$DOC_TOKEN" != "null" ]]; then
                DOC_URL="https://feishu.cn/docx/$DOC_TOKEN"
                log_ok "文档已创建: $DOC_URL"
            else
                log_warn "文档创建结果未知"
                DOC_URL=""
            fi
        fi
    fi
fi

# ============================================================================
# Step 5: 发送群聊通知
# ============================================================================
log_step 5 "发送群聊通知"

if [[ -z "$CHAT_ID" ]]; then
    log_warn "未指定 --chat-id，跳过群聊通知"
else
    # 构建通知消息
    SUMMARY_PREVIEW=$(echo "${SUMMARY:-（暂无摘要）}" | head -c 300 | head -5)

    NOTIFY_MSG="**${DOC_TITLE}**

**摘要:**
${SUMMARY_PREVIEW}

**待办事项 (${#CREATED_TASKS[@]} 项):**"

    if [[ ${#CREATED_TASKS[@]} -gt 0 ]]; then
        for task in "${CREATED_TASKS[@]}"; do
            NOTIFY_MSG+="
- $task"
        done
    else
        NOTIFY_MSG+="
（无待办事项）"
    fi

    if [[ -n "${DOC_URL:-}" && "$DOC_URL" != "(dry-run)" ]]; then
        NOTIFY_MSG+="

[查看完整纪要](${DOC_URL})"
    fi

    if $DRY_RUN; then
        log_ok "[预览] 将发送通知到群聊: $CHAT_ID"
        echo -e "${CYAN}  消息预览:${NC}"
        echo "$NOTIFY_MSG" | head -15 | sed 's/^/    /'
    else
        log_info "正在发送通知到 $CHAT_ID..."

        SEND_RESULT=$(lark-cli im +messages-send \
            --chat-id "$CHAT_ID" \
            --markdown "$NOTIFY_MSG" \
            --as bot \
            --format json 2>&1) || {
            log_err "发送通知失败: $(echo "$SEND_RESULT" | jq -r '.error.message // empty' 2>/dev/null)"
        }

        if [[ -n "${SEND_RESULT:-}" ]]; then
            MSG_ID=$(echo "$SEND_RESULT" | jq -r '.message_id // .data.message_id // empty' 2>/dev/null || echo "")
            if [[ -n "$MSG_ID" && "$MSG_ID" != "null" ]]; then
                log_ok "通知已发送 (消息ID: $MSG_ID)"
            fi
        fi
    fi
fi

# ============================================================================
# 完成
# ============================================================================
echo ""
echo -e "${GREEN}${BOLD}━━━ 自动化完成 ━━━${NC}"
echo ""
echo -e "  会议: ${BOLD}$MEETING_TITLE${NC}"
echo -e "  日期: $DATE"
echo -e "  待办: ${#CREATED_TASKS[@]} 项任务已创建"
echo -e "  文档: ${DOC_URL:-未创建}"
echo -e "  通知: $(if [[ -n "$CHAT_ID" ]]; then echo '已发送'; else echo '已跳过'; fi)"
if $DRY_RUN; then
    echo ""
    echo -e "  ${YELLOW}(预览模式 - 实际未执行任何操作)${NC}"
fi
echo ""
