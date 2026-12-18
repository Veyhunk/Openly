#!/bin/bash

readonly mdutil=/usr/bin/mdutil
readonly settings_url='x-apple.systempreferences:com.apple.Spotlight-Settings.extension'
readonly volumes=(/ /System/Volumes/Data)

confirm() {
    local target="$1" risk="$2" token="$3" answer
    shift 3
    printf '\n目标：%s\n提示：%s\n命令：' "$target" "$risk"
    printf ' %q' "$@"
    printf '\n'
    if [[ -z "$token" ]]; then
        read -r -p '继续？[Y/n] ' answer || return 1
        [[ "$answer" == '' || "$answer" == [yY] ]]
    else
        read -r -p "输入 $token 确认，直接回车取消： " answer || return 1
        [[ "$answer" == "$token" ]]
    fi
}

manage_index() {
    local action="$1" choice volume token risk status
    printf '\n  1. 启动卷 /\n  2. 数据卷 /System/Volumes/Data\n'
    read -r -p '选择目标卷，直接回车返回： ' choice || return 0
    case "$choice" in
        1) volume="${volumes[0]}" ;;
        2) volume="${volumes[1]}" ;;
        *) return 0 ;;
    esac

    "$mdutil" -s "$volume" || return
    case "$action" in
        -L) token=''; risk='只读列出索引目录内容，需要管理员认证。' ;;
        -X) token=DELETE; risk='永久删除该卷的 Spotlight 索引目录。若该卷启用了索引，Spotlight 可能稍后重新建立索引。' ;;
        -E) token=REBUILD; risk='清除现有索引。只有系统允许索引时才会重建，期间搜索结果可能不完整。' ;;
    esac
    if confirm "$volume" "$risk" "$token" /usr/bin/sudo "$mdutil" "$action" "$volume"; then
        /usr/bin/sudo "$mdutil" "$action" "$volume"
        status=$?
        if [[ "$status" -eq 0 && "$action" != -L ]]; then
            printf 'Spotlight 当前状态\n'
            "$mdutil" -s "$volume"
        fi
        return "$status"
    fi
    printf '已取消索引操作。\n'
}

open_history_settings() {
    local account
    account="$(/usr/bin/id -un)" || return
    if confirm "当前用户 $account 的聚焦设置" '打开系统设置。' '' /usr/bin/open "$settings_url"; then
        printf '\n搜索历史：选择「删除搜索历史」，在系统弹窗中确认。\n'
        printf '如需清理剪贴板历史，可单独选择「清除剪贴板历史」并确认。\n'
        /usr/bin/open "$settings_url"
    else
        printf '已取消打开系统设置。\n'
    fi
}

main() {
    local version choice status
    if [[ "$(/usr/bin/uname -s)" != Darwin ]]; then
        printf '请在 macOS 26 或 27 主机上运行。\n' >&2
        return 1
    fi
    version="$(/usr/bin/sw_vers -productVersion)" || return
    case "${version%%.*}" in
        26|27) ;;
        *) printf '此脚本适用于 macOS 26 和 27。当前版本：%s\n' "$version" >&2; return 1 ;;
    esac

    while true; do
        printf '\nSpotlight 清理 · macOS %s\n' "$version"
        printf '  1. 查看启动卷和数据卷的索引状态\n  2. 检查指定卷的索引目录\n'
        printf '  3. 删除指定卷的索引目录\n  4. 请求重建指定卷的索引\n'
        printf '  5. 打开搜索历史与剪贴板历史设置\n  q. 退出\n'
        read -r -p '选择操作： ' choice || return 0
        status=0
        case "$choice" in
            1) "$mdutil" -s "${volumes[@]}" || status=$? ;;
            2) manage_index -L || status=$? ;;
            3) manage_index -X || status=$? ;;
            4) manage_index -E || status=$? ;;
            5) open_history_settings || status=$? ;;
            q|Q) return 0 ;;
            *) continue ;;
        esac
        printf '操作退出码：%s\n' "$status"
    done
}

trap ':' INT
status=0
( main ) || status=$?
printf '\n脚本退出码：%s\n' "$status"
if [[ -t 0 ]]; then
    read -r -p '按回车关闭窗口… ' _
fi
exit "$status"
