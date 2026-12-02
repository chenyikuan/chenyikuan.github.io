#!/bin/bash
#
# pagevault 交互式加密脚本
# 用法: ./pagevault_encrypt.sh
# 依赖: pip install pagevault

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

CONFIG_FILE=".pagevault.yaml"
GLOBAL_CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/pagevault/config.yaml"
DEFAULT_OUT_DIR="_locked"
DEFAULT_UNLOCK_DIR="_unlocked"
PLAIN_DIR="_plaintext"

# 参数数组提前初始化，避免后面被重置
PW_ARGS=()
LOCK_ARGS=()

# ---------- 颜色 ----------
C_INFO="\033[36m"
C_OK="\033[32m"
C_WARN="\033[33m"
C_ERR="\033[31m"
C_END="\033[0m"

info()  { echo -e "${C_INFO}ℹ $1${C_END}"; }
ok()    { echo -e "${C_OK}✔ $1${C_END}"; }
warn()  { echo -e "${C_WARN}⚠ $1${C_END}"; }
err()   { echo -e "${C_ERR}✘ $1${C_END}"; }

# 从配置中提取 users 下的用户名（跳过注释）
extract_users() {
    awk '/^users:/ {flag=1; next}
         /^[^ \t#]/ {flag=0}
         flag && $0 !~ /^[ \t]*#/ && $0 ~ /:/ {
             gsub(/^[ \t]+/, ""); split($0, a, ":"); print a[1]
         }' "$1"
}

# 解密到指定目录；成功时把结果路径写入 DECRYPTED_PATH
decrypt_to_dir() {
    local src="$1" out_dir="$2" pw_prompt="$3"
    out_dir="${out_dir%/}"

    if ! grep -qE 'data-pv-v4|data-pv-chunked' "$src"; then
        err "文件里没有 pagevault 加密内容: $src"
        return 1
    fi
    if grep -q 'data-pv-chunked' "$src"; then
        err "该文件是 --wrap 整体封装格式，pagevault 命令行无法还原明文"
        err "请用原始明文文件重新加密，不要对已加密文件直接重跑本脚本"
        return 1
    fi

    local decrypt_user=""
    if pagevault inspect "$src" 2>/dev/null | grep -q 'Mode: *user'; then
        read -rp "用户名（加密该文件时用的）: " decrypt_user
    fi

    local decrypt_pw=""
    while true; do
        IFS= read -srp "${pw_prompt}: " decrypt_pw; echo ""
        [[ -n "$decrypt_pw" ]] && break
        warn "密码不能为空，请重试"
    done

    mkdir -p "$out_dir"
    : > "$out_dir/.empty.yaml"
    grep -Fqx "${out_dir}/" .gitignore 2>/dev/null || echo "${out_dir}/" >> .gitignore

    local dst="$out_dir/$(basename "$src")"
    rm -f "$dst"

    local unlock_args=(-c "$out_dir/.empty.yaml" -p "$decrypt_pw" -d "$out_dir")
    [[ -n "$decrypt_user" ]] && unlock_args+=(-u "$decrypt_user")

    local unlock_out
    if ! unlock_out=$(XDG_CONFIG_HOME="$out_dir/.no-config" pagevault unlock "${unlock_args[@]}" "$src" 2>&1); then
        echo "$unlock_out"
        err "解密失败：pagevault unlock 执行出错"
        return 1
    fi
    echo "$unlock_out"

    # pagevault unlock 单文件失败时仍返回 0，必须检查输出和结果文件
    if grep -q 'Error processing\|Error:' <<< "$unlock_out" \
       || [[ ! -f "$dst" ]] || grep -q 'data-pv-v4' "$dst"; then
        err "未能还原明文：用户名或密码不正确，或文件异常"
        return 1
    fi

    DECRYPTED_PATH="$dst"
}

# ---------- 前置检查 ----------
if ! command -v pagevault >/dev/null 2>&1; then
    err "未检测到 pagevault，请先执行: pip install pagevault"
    exit 1
fi

echo "=========================================="
echo "        pagevault 交互式加密工具"
echo "=========================================="
echo ""

# ---------- 0. 选择操作 ----------
echo "请选择操作："
echo "  1) 加密页面 [默认]"
echo "  2) 输入密码解密恢复"
echo ""
read -rp "请选择 [默认 1]: " ACTION
ACTION=${ACTION:-1}

if [[ "$ACTION" == "2" ]]; then
    info "选择要解密恢复的 HTML 文件"

    mapfile -t DEC_FILES < <(
        {
            find . -maxdepth 1 -name '*.html' ! -path './_*'
            find "$DEFAULT_OUT_DIR" -maxdepth 1 -name '*.html' 2>/dev/null
        } | sed 's|^\./||' | sort -u
    )
    DEC_FILES+=("手动输入路径")

    echo ""
    i=1
    for f in "${DEC_FILES[@]}"; do
        echo "  $i) $f"
        i=$((i + 1))
    done
    echo ""
    read -rp "请输入编号 [默认 1]: " DEC_CHOICE
    DEC_CHOICE=${DEC_CHOICE:-1}
    if [[ "$DEC_CHOICE" =~ ^[0-9]+$ ]] && (( DEC_CHOICE >= 1 && DEC_CHOICE <= ${#DEC_FILES[@]} - 1 )); then
        DEC_FILE="${DEC_FILES[$((DEC_CHOICE - 1))]}"
    else
        read -rp "请输入文件路径: " DEC_FILE
    fi

    if [[ ! -f "$DEC_FILE" ]]; then
        err "文件不存在: $DEC_FILE"
        exit 1
    fi

    read -rp "解密输出目录 [默认 $DEFAULT_UNLOCK_DIR]: " DEC_OUT_DIR
    DEC_OUT_DIR="${DEC_OUT_DIR:-$DEFAULT_UNLOCK_DIR}"

    if ! decrypt_to_dir "$DEC_FILE" "$DEC_OUT_DIR" "密码"; then
        exit 1
    fi
    ok "解密完成: $DECRYPTED_PATH"

    read -rp "是否用解密版覆盖原文件 $DEC_FILE？[y/N]: " RESTORE
    if [[ "$RESTORE" =~ ^[Yy]$ ]]; then
        cp "$DECRYPTED_PATH" "$DEC_FILE"
        ok "已恢复: $DEC_FILE"
    else
        info "未覆盖原文件，解密结果位于 $DECRYPTED_PATH"
    fi
    exit 0
fi
echo ""

# ---------- 1. 选择文件 ----------
info "第 1 步：选择要加密的 HTML 文件"

mapfile -t HTML_FILES < <(find . -maxdepth 1 -name "*.html" ! -path "./_*" | sed 's|^\./||' | sort)
HTML_FILES=("${HTML_FILES[@]}" "手动输入路径")

echo ""
i=1
for f in "${HTML_FILES[@]}"; do
    echo "  $i) $f"
    i=$((i + 1))
done
echo ""
read -rp "请输入编号 [默认 1]: " FILE_CHOICE
FILE_CHOICE=${FILE_CHOICE:-1}

if [[ "$FILE_CHOICE" =~ ^[0-9]+$ ]] && (( FILE_CHOICE >= 1 && FILE_CHOICE <= ${#HTML_FILES[@]} - 1 )); then
    TARGET_FILE="${HTML_FILES[$((FILE_CHOICE - 1))]}"
else
    read -rp "请输入文件路径: " TARGET_FILE
fi

if [[ ! -f "$TARGET_FILE" ]]; then
    err "文件不存在: $TARGET_FILE"
    exit 1
fi
ORIGINAL_FILE="$TARGET_FILE"
ok "已选择: $TARGET_FILE"

# 检测是否为已加密文件
if grep -qE 'data-pv-v4|data-pv-chunked' "$TARGET_FILE" 2>/dev/null; then
    warn "该文件已包含 pagevault 加密内容"
    echo ""
    echo "  1) 用旧密码解密还原明文，再用新密码重新加密（推荐，可以改密码）"
    echo "  2) 退出，换其他文件"
    echo ""
    read -rp "请选择 [默认 1]: " ENC_CHOICE
    case "${ENC_CHOICE:-1}" in
        2) exit 0 ;;
        *)
            if ! decrypt_to_dir "$TARGET_FILE" "$PLAIN_DIR" "旧密码（用于解密当前文件）"; then
                exit 1
            fi
            TARGET_FILE="$DECRYPTED_PATH"
            ok "已还原明文: $TARGET_FILE（接下来设置新密码）"
            ;;
    esac
fi
echo ""

# ---------- 2. 选择加密范围 ----------
info "第 2 步：选择加密范围"
echo ""
echo "  1) 整个页面主体（保留样式/脚本框架，正文全部加密）[默认]"
echo "  2) 指定区域（通过 CSS 选择器只加密页面中的敏感区块）"
echo "  3) 整体封装（--wrap，连页面结构一起整体加密为不透明文件）"
echo ""
read -rp "请选择 [默认 1]: " SCOPE
SCOPE=${SCOPE:-1}

case "$SCOPE" in
    2)
        info "输入要加密的 CSS 选择器（例如 #chart-section、.secret、div#admin），可多个"
        echo ""
        while true; do
            read -rp "CSS 选择器（直接回车结束）: " SEL
            [[ -z "$SEL" ]] && break
            LOCK_ARGS+=(-s "$SEL")

            read -rp "  该区域的密码提示 hint（可留空）: " HINT
            [[ -n "$HINT" ]] && LOCK_ARGS+=(--hint "$HINT")

            read -rp "  该区域的标题 title（可留空，默认 Protected Content）: " REGION_TITLE
            [[ -n "$REGION_TITLE" ]] && LOCK_ARGS+=(--title "$REGION_TITLE")
            echo ""
        done
        if [[ ${#LOCK_ARGS[@]} -eq 0 ]]; then
            err "未输入任何选择器，退出"
            exit 1
        fi
        ;;
    3)
        LOCK_ARGS+=(--wrap)
        ok "将整体封装整个文件"
        ;;
    *)
        SCOPE=1
        ok "将加密整个页面主体"
        ;;
esac
echo ""

# ---------- 3. 设置密码 ----------
info "第 3 步：设置加密密码"
echo ""

# 解析本地 + 全局配置中的 users（pagevault 会合并两者）
MULTI_USERS=()
declare -A SEEN_USER=()
for cfg in "$CONFIG_FILE" "$GLOBAL_CONFIG_FILE"; do
    [[ -f "$cfg" ]] || continue
    while IFS= read -r u; do
        [[ -n "$u" && -z "${SEEN_USER[$u]+x}" ]] || continue
        SEEN_USER[$u]=1
        MULTI_USERS+=("$u")
    done < <(extract_users "$cfg")
done

if [[ ${#MULTI_USERS[@]} -gt 0 ]]; then
    warn "检测到多用户配置: ${MULTI_USERS[*]}"
    warn "注意：多用户文件解锁时必须同时输入【用户名 + 密码】，只填密码会提示密码错误"
    echo ""
    echo "  1) 为所有配置的用户加密 [默认]"
    echo "  2) 仅为选定的部分用户加密"
    echo "  3) 单个临时凭据（输入用户名和密码，不写入配置）"
    echo ""
    read -rp "请选择 [默认 1]: " PW_MODE
    PW_MODE=${PW_MODE:-1}
    case "$PW_MODE" in
        2)
            read -rp "输入用户名（多个用英文逗号分隔，可选: ${MULTI_USERS[*]}）: " USUB
            [[ -z "$USUB" ]] && USUB="${MULTI_USERS[*]}"
            USUB=$(echo "$USUB" | tr ' ' ',')
            PW_ARGS+=(--users "$USUB")
            ok "将为以下用户加密: $USUB（解锁需输入用户名 + 密码）"
            ;;
        3)
            read -rp "用户名: " ADHOC_USER
            if [[ -z "$ADHOC_USER" ]]; then
                err "用户名不能为空"
                exit 1
            fi
            while true; do
                IFS= read -srp "请输入密码: " PW1; echo ""
                IFS= read -srp "再次确认密码: " PW2; echo ""
                if [[ -z "$PW1" ]]; then
                    warn "密码不能为空，请重试"
                elif [[ "$PW1" != "$PW2" ]]; then
                    warn "两次输入不一致，请重试"
                else
                    break
                fi
            done
            PW_ARGS+=(-u "$ADHOC_USER" -p "$PW1")
            ok "将使用临时凭据: $ADHOC_USER"
            warn "解锁时必须输入用户名 $ADHOC_USER + 刚才设置的密码"
            ;;
        *)
            ok "将为所有配置的用户加密（访客需输入用户名 + 密码）"
            ;;
    esac
else
    echo "  1) 使用 $CONFIG_FILE 中已配置的密码 [默认]"
    echo "  2) 本次临时输入新密码（不写入配置）"
    echo "  3) 自动生成随机密码并写入 $CONFIG_FILE"
    echo ""
    read -rp "请选择 [默认 1]: " PW_MODE
    PW_MODE=${PW_MODE:-1}
    case "$PW_MODE" in
        2)
            while true; do
                IFS= read -srp "请输入密码: " PW1; echo ""
                IFS= read -srp "再次确认密码: " PW2; echo ""
                if [[ -z "$PW1" ]]; then
                    warn "密码不能为空，请重试"
                elif [[ "$PW1" != "$PW2" ]]; then
                    warn "两次输入不一致，请重试"
                else
                    break
                fi
            done
            PW_ARGS=(-p "$PW1")
            ok "将使用本次输入的密码（不会写入配置，请自行记住）"
            ;;
        3)
            NEW_PW=$(openssl rand -base64 18 | tr -d '/+=' | head -c 20)
            if [[ -f "$CONFIG_FILE" ]] && grep -q '^password:' "$CONFIG_FILE"; then
                sed -i "s|^password:.*|password: \"$NEW_PW\"|" "$CONFIG_FILE"
            else
                pagevault config init --force >/dev/null 2>&1
                sed -i "s|^password:.*|password: \"$NEW_PW\"|" "$CONFIG_FILE"
            fi
            grep -q "^\.pagevault.yaml$" .gitignore 2>/dev/null || echo ".pagevault.yaml" >> .gitignore
            PW_ARGS=(-p "$NEW_PW")
            ok "已生成新密码并写入 $CONFIG_FILE（已加入 .gitignore）"
            echo -e "  ${C_WARN}新密码: $NEW_PW${C_END}  （请妥善保存）"
            ;;
        *)
            if [[ ! -f "$CONFIG_FILE" ]] || ! grep -q '^password:' "$CONFIG_FILE"; then
                if ! pagevault config show 2>/dev/null | grep -q '^password:'; then
                    err "$CONFIG_FILE 未配置密码且全局配置也没有密码，请先运行: pagevault config init（或选 2/3）"
                    exit 1
                fi
                ok "将使用全局配置中的密码（可用 pagevault config show 查看）"
            else
                if grep -q 'your-strong-passphrase' "$CONFIG_FILE"; then
                    warn "$CONFIG_FILE 仍是占位密码 your-strong-passphrase！"
                    warn "请修改配置，或选择 2（临时密码）/ 3（自动生成密码）"
                fi
                ok "将使用 $CONFIG_FILE 中配置的密码"
            fi
            ;;
    esac
fi
echo ""

# ---------- 4. 其他选项 ----------
info "第 4 步：其他选项（直接回车使用默认值）"
echo ""

read -rp "输出目录 [默认 $DEFAULT_OUT_DIR]: " OUT_DIR
OUT_DIR=${OUT_DIR:-$DEFAULT_OUT_DIR}
LOCK_ARGS+=(-d "$OUT_DIR")

if [[ "$SCOPE" -eq 1 || "$SCOPE" -eq 3 ]]; then
    read -rp "解锁页标题 [默认: 受保护内容]: " PAGE_TITLE
    [[ -n "$PAGE_TITLE" ]] && LOCK_ARGS+=(--title "$PAGE_TITLE")

    read -rp "密码提示 hint（访客可见，可留空）: " PAGE_HINT
    [[ -n "$PAGE_HINT" ]] && LOCK_ARGS+=(--hint "$PAGE_HINT")

    echo "  解锁状态记住方式:"
    echo "    1) 询问访客 [默认]"
    echo "    2) 不记住"
    echo "    3) 本次会话内记住"
    echo "    4) 本地长期记住"
    read -rp "  请选择 [默认 1]: " REMEMBER
    case "${REMEMBER:-1}" in
        2) LOCK_ARGS+=(--remember none) ;;
        3) LOCK_ARGS+=(--remember session) ;;
        4) LOCK_ARGS+=(--remember local) ;;
    esac
fi

read -rp "是否添加 --pad 混淆加密内容大小以防止体积分析？[y/N]: " USE_PAD
[[ "$USE_PAD" =~ ^[Yy]$ ]] && LOCK_ARGS+=(--pad)
echo ""

# ---------- 5. 预览并确认 ----------
info "第 5 步：确认执行"
echo ""

# 预览时屏蔽 -p 的密码值
PREVIEW_PW=()
SKIP_NEXT=0
for arg in "${PW_ARGS[@]}"; do
    if (( SKIP_NEXT )); then
        SKIP_NEXT=0
        continue
    fi
    if [[ "$arg" == "-p" || "$arg" == "--password" ]]; then
        PREVIEW_PW+=("$arg" "****")
        SKIP_NEXT=1
    else
        PREVIEW_PW+=("$arg")
    fi
done

echo "  文件:   $TARGET_FILE"
echo "  范围:   $( [[ $SCOPE -eq 1 ]] && echo '整个页面主体'; [[ $SCOPE -eq 2 ]] && echo '指定区域'; [[ $SCOPE -eq 3 ]] && echo '整体封装(--wrap)' )"
echo "  输出:   $OUT_DIR/$(basename "$ORIGINAL_FILE")"
echo "  命令:   pagevault lock ${PREVIEW_PW[*]} ${LOCK_ARGS[*]} $TARGET_FILE"
echo ""
read -rp "确认开始加密？[Y/n]: " CONFIRM
if [[ "$CONFIRM" =~ ^[Nn]$ ]]; then
    warn "已取消"
    exit 0
fi
echo ""

# ---------- 6. 执行加密 ----------
info "正在加密..."
pagevault lock "${PW_ARGS[@]}" "${LOCK_ARGS[@]}" "$TARGET_FILE"

OUTPUT_FILE="$OUT_DIR/$(basename "$ORIGINAL_FILE")"
if [[ ! -f "$OUTPUT_FILE" ]]; then
    err "加密失败，未找到输出文件: $OUTPUT_FILE"
    exit 1
fi
ok "加密完成: $OUTPUT_FILE"
echo ""

# ---------- 7. 检查结果 ----------
info "加密文件信息:"
pagevault inspect "$OUTPUT_FILE"
echo ""

# ---------- 8. 部署选项 ----------
if [[ "$(basename "$ORIGINAL_FILE")" == "index.html" ]]; then
    read -rp "是否用加密版覆盖根目录 index.html（用于 GitHub Pages 部署）？[y/N]: " DEPLOY
    if [[ "$DEPLOY" =~ ^[Yy]$ ]]; then
        cp "$OUTPUT_FILE" index.html
        ok "已覆盖 index.html，可执行 git add / commit / push 发布"
    else
        info "已跳过，加密文件位于 $OUTPUT_FILE"
    fi
else
    info "加密文件位于 $OUTPUT_FILE，请自行部署"
fi

echo ""
echo "=========================================="
echo "        脚本执行完成"
echo "=========================================="
exit 0
