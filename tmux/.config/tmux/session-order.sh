#!/usr/bin/env bash
# tmux session 排序。prefix s（choose-tree）默认按 session 编号从小到大列，编号 = 创建先后。
#
#   session-order.sh apply
#       按 session-order.txt 现场重排：需要往后挪的 session 逐个新建一个，用 move-window
#       把 window 原样搬过去（进程、pane、window 编号、链接到别的 session 的 window 都不变），
#       旧 session 搬空后 tmux 自动删掉它，新 session 改回原名，于是拿到更大的编号。
#   session-order.sh sort-save-file <file>
#       tmux-resurrect 的 post-save-layout 钩子：把存档里的 pane/window 行按同一顺序排。
#       恢复时 resurrect 按行序建 session，所以重启后顺序不变。
#
# 顺序表 ~/.config/tmux/session-order.txt：一行一个 session 名，# 后面是注释。
# 表里没有的 session 排在最后，保持原来的先后。

set -euo pipefail

ORDER_FILE="${TMUX_SESSION_ORDER_FILE:-$HOME/.config/tmux/session-order.txt}"
TAB=$'\t'

order_list() {
	[ -f "$ORDER_FILE" ] || return 0
	sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$ORDER_FILE"
}

sort_save_file() {
	local file="$1" sorted
	[ -f "$file" ] || return 0
	sorted="$(mktemp "${TMPDIR:-/tmp}/session-order.XXXXXX")"
	# 每种行（pane / window / state …）留在原来的段里；段内按顺序表排 session，同一 session 保持原行序。
	# pane 里有多个子进程时，resurrect 把命令写成多行：不以已知类型开头的行跟着上一条记录走。
	ORDER="$(order_list)" awk -F"$TAB" '
		BEGIN { n = split(ENVIRON["ORDER"], names, "\n"); for (i = 1; i <= n; i++) rank[names[i]] = i }
		$1 ~ /^(pane|window|state|grouped_session)$/ {
			if (!($1 in section)) section[$1] = ++sections
			sec = section[$1]
			r = 0
			if ($1 == "pane" || $1 == "window") {
				if (!($2 in rank)) rank[$2] = 100000 + (++unknown)
				r = rank[$2]
			}
		}
		{ printf "%d\t%d\t%d\t%s\n", sec, r, NR, $0 }' "$file" | sort -t "$TAB" -k1,1n -k2,2n -k3,3n | cut -f4- >"$sorted"
	cat "$sorted" >"$file"
	rm -f "$sorted"
}

sessions_by_index() {
	tmux list-sessions -F "#{session_id}${TAB}#{session_name}" | sed 's/^\$//' | sort -n | cut -f2-
}

desired_order() {
	# macOS 自带 awk 不接受带换行的 -v 参数，顺序表走环境变量
	ORDER="$(order_list)" awk '
		BEGIN { n = split(ENVIRON["ORDER"], names, "\n") }
		{ have[$0] = 1; cur[++m] = $0 }
		END {
			for (i = 1; i <= n; i++)
				if ((names[i] in have) && !(names[i] in done)) { print names[i]; done[names[i]] = 1 }
			for (i = 1; i <= m; i++)
				if (!(cur[i] in done)) print cur[i]
		}' <<<"$1"
}

rebuild() {
	local s="$1" tmp="__session_order_$$" path cur last ph_id ph_idx windows idx wid kill c tries=0
	path="$(tmux display-message -p -t "=$s:" '#{session_path}')"
	cur="$(tmux display-message -p -t "=$s:" '#{window_id}')"
	last="$(tmux list-windows -t "=$s" -F '#{window_last_flag} #{window_id}' | awk '$1 == 1 { print $2 }')"

	tmux new-session -d -s "$tmp" -c "$path" 'sleep 600'
	ph_id="$(tmux display-message -p -t "=$tmp:" '#{window_id}')"
	ph_idx="$(tmux display-message -p -t "=$tmp:" '#{window_index}')"

	# 挂在旧 session 上的终端先切到新 session，否则旧 session 搬空消失时会被踢出 tmux
	for c in $(tmux list-clients -F "#{client_name}${TAB}#{client_session}" | awk -F"$TAB" -v s="$s" '$2 == s { print $1 }'); do
		tmux switch-client -c "$c" -t "=$tmp"
	done

	# 循环是为了兜住搬家途中别的脚本在旧 session 里新开的 window
	while tmux has-session -t "=$s" 2>/dev/null; do
		tries=$((tries + 1))
		if [ "$tries" -gt 3 ]; then
			echo "session-order: $s 的 window 搬不完，已停下；新 session 叫 $tmp，请手动检查" >&2
			return 1
		fi
		windows="$(tmux list-windows -t "=$s" -F "#{window_index}${TAB}#{window_id}")"
		while IFS="$TAB" read -r idx wid; do
			kill=""
			[ "$idx" = "$ph_idx" ] && kill="-k" # 占位 window 正好在这个编号上，搬进来时顺手替掉
			tmux move-window -d $kill -s "=$s:$wid" -t "=$tmp:$idx" 2>/dev/null ||
				tmux move-window -d -s "=$s:$wid" -t "=$tmp:"
		done <<<"$windows"
	done

	if tmux list-windows -t "=$tmp" -F '#{window_id}' | grep -qx "$ph_id"; then
		tmux kill-window -t "$ph_id"
	fi
	tmux rename-session -t "=$tmp" "$s"
	if [ -n "$last" ]; then tmux select-window -t "=$s:$last" 2>/dev/null || true; fi
	tmux select-window -t "=$s:$cur" 2>/dev/null || true
}

apply() {
	local current desired todo s
	current="$(sessions_by_index)"
	desired="$(desired_order "$current")"
	# 开头已经排对的 session 不用动；从第一个不一致的位置起，后面的按顺序全部重建
	todo="$(paste -d "$TAB" <(echo "$desired") <(echo "$current") | awk -F"$TAB" 'm || $1 != $2 { m = 1; print $1 }')"
	if [ -z "$todo" ]; then
		echo "已经是这个顺序了。"
		return 0
	fi
	local IFS=$'\n'
	for s in $todo; do
		rebuild "$s"
	done
	sessions_by_index | awk '{ printf "%2d. %s\n", NR, $0 }'
}

case "${1:-}" in
apply) apply ;;
sort-save-file) sort_save_file "${2:?用法: session-order.sh sort-save-file <file>}" ;;
*)
	echo "用法: session-order.sh apply | sort-save-file <file>" >&2
	exit 2
	;;
esac
