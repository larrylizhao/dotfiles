#!/usr/bin/env bash
# tmux 存档 / 恢复的三个补充步骤（2026-12-09）。resurrect 和 assistant-resurrect 本身不动。
#
#   1. 链接窗口：today-focus 里的窗口是「链接」（同一个窗口挂在两个 session 下）。resurrect 不认识
#      链接，会存成两个窗口、恢复成两个互不相干的窗口，AI 会话只在其中一个里恢复。
#      存档时把链接关系记进 window-links.tsv；恢复时用 link-window -k 把多出来的那份换回链接。
#   2. 紫线：恢复时把旧布局（比如 45 行）套回已经是 46 行的窗口，pane 不会被拉满，多出的一行被
#      画成边框。对布局和窗口大小不一致的窗口重设一次尺寸，再取消「手动尺寸」。
#   3. 恢复后检查：assistant-resurrect 只管把恢复命令打进 pane，不知道成没成功。等它打完，看哪些
#      pane 还停在 shell，重试一次，再把结果写进 restore-extras.log 并在状态栏提示。
#
# 入口（都由 tmux.conf 里的 resurrect 钩子调用）：
#   restore-extras.sh post-save-layout <存档文件>     先按 session-order.sh 排序，再记链接
#   restore-extras.sh pre-restore-pane-processes      接回链接、修尺寸、后台启动检查
# 手动：
#   restore-extras.sh save-links | relink | fit | check [起始时间]
#
# 可调的 tmux 选项：
#   @restore-extras-view-sessions  只放链接的 session，空格分隔（默认 today-focus）
#   @restore-extras-grace          打完恢复命令后等多少秒再检查（默认 60）
#
# 已知限制：链接窗口里如果跑着 @resurrect-processes 白名单里的进程（pnpm、node 等），resurrect 会
# 按两个地址各恢复一次，启动命令会被打两遍。链接窗口现在都是 Claude / Codex，所以没处理。

set -u

TAB=$'\t'
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SHELLS=" zsh bash sh fish dash ksh "

opt() {
	local v
	v=$(tmux show-option -gqv "$1" 2>/dev/null || true)
	echo "${v:-$2}"
}

# 和 resurrect / assistant-resurrect 用同一套规则找存档目录
resurrect_dir() {
	if [ -n "${TMUX_RESURRECT_DIR:-}" ]; then
		echo "$TMUX_RESURRECT_DIR"
		return
	fi
	local dir
	dir=$(tmux show-option -gqv @resurrect-dir 2>/dev/null || true)
	if [ -z "$dir" ]; then
		if [ -d "$HOME/.tmux/resurrect" ]; then
			dir="$HOME/.tmux/resurrect"
		else
			dir="${XDG_DATA_HOME:-$HOME/.local/share}/tmux/resurrect"
		fi
	fi
	echo "$dir" | sed "s,\$HOME,$HOME,g; s,~,$HOME,g"
}

DIR="$(resurrect_dir)"
LINKS_FILE="$DIR/window-links.tsv"
LOG="$DIR/restore-extras.log"
SIDECAR="$DIR/assistant-sessions.json"
SNAPSHOT="$DIR/restore-extras.sidecar.json"
ASSISTANT_RESTORE="$(opt @restore-extras-assistant-restore "$HOME/.config/tmux/plugins/tmux-assistant-resurrect/scripts/restore-assistant-sessions.sh")"
ASSISTANT_LOG="$DIR/assistant-restore.log"

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG" 2>/dev/null || true; }

# ── 1. 链接窗口 ───────────────────────────────────────────────────────────

# 每行：窗口名 <TAB> 留下的那份（工作 session:编号）<TAB> 换回链接的那份（session:编号）
save_links() {
	local views tmp
	views=" $(opt @restore-extras-view-sessions today-focus) "
	tmp=$(mktemp "$LINKS_FILE.XXXXXX") || return 0
	if tmux list-windows -a -F "#{window_id}${TAB}#{session_name}${TAB}#{window_index}${TAB}#{window_name}" |
		VIEWS="$views" awk -F"$TAB" '
			{
				n[$1]++; sess[$1, n[$1]] = $2; idx[$1, n[$1]] = $3; name[$1] = $4
				if (!($1 in seen)) { seen[$1] = 1; order[++m] = $1 }
			}
			END {
				for (i = 1; i <= m; i++) {
					id = order[i]
					if (n[id] < 2) continue
					home = 0
					for (j = 1; j <= n[id]; j++)
						if (index(ENVIRON["VIEWS"], " " sess[id, j] " ") == 0) { home = j; break }
					if (!home) home = 1
					for (j = 1; j <= n[id]; j++)
						if (j != home)
							printf "%s\t%s:%s\t%s:%s\n", name[id], sess[id, home], idx[id, home], sess[id, j], idx[id, j]
				}
			}' >"$tmp"; then
		mv -f "$tmp" "$LINKS_FILE"
	else
		rm -f "$tmp"
	fi
}

# session:编号 上的窗口，输出「id <TAB> 名字」；没有就什么都不输出。
# 不用 display-message -t 查：目标不存在时它不报错，会悄悄换成当前窗口。
window_at() {
	tmux list-windows -t "=${1%:*}" -F "#{window_index}${TAB}#{window_id}${TAB}#{window_name}" 2>/dev/null |
		awk -F"$TAB" -v i="${1##*:}" '$1 == i { print $2 "\t" $3; exit }'
}

# 窗口里所有 pane 都只是一个空 shell（没有子进程）才算。刚建好的 pane 还在 cat 旧画面，等一下。
bare_shell() {
	local id="$1" tries=0 ok line cmd pid
	while [ "$tries" -lt 8 ]; do
		ok=1
		while IFS="$TAB" read -r cmd pid; do
			case "$SHELLS" in *" ${cmd#-} "*) ;; *) ok=0 ;; esac
			if [ -n "$(pgrep -P "$pid" 2>/dev/null | head -1)" ]; then ok=0; fi
		done <<EOF
$(tmux list-panes -t "$id" -F "#{pane_current_command}${TAB}#{pane_pid}" 2>/dev/null)
EOF
		[ "$ok" = 1 ] && return 0
		tries=$((tries + 1))
		sleep 0.5
	done
	return 1
}

relink() {
	[ -s "$LINKS_FILE" ] || return 0
	local name home link hid hname lid lname done_n=0 skip_n=0
	while IFS="$TAB" read -r name home link; do
		[ -n "$name" ] && [ -n "$home" ] && [ -n "$link" ] || continue
		hid="" hname="" lid="" lname=""
		IFS="$TAB" read -r hid hname <<EOF
$(window_at "$home")
EOF
		IFS="$TAB" read -r lid lname <<EOF
$(window_at "$link")
EOF
		if [ -z "$hid" ] || [ -z "$lid" ]; then
			log "relink: 跳过 ${name}（${home} 或 ${link} 不存在）"; skip_n=$((skip_n + 1)); continue
		fi
		[ "$hid" = "$lid" ] && continue # 已经是同一个窗口
		if [ "$hname" != "$name" ] || [ "$lname" != "$name" ]; then
			log "relink: 跳过 ${name}（${home} / ${link} 上的窗口名对不上）"; skip_n=$((skip_n + 1)); continue
		fi
		if ! bare_shell "$lid"; then
			log "relink: 跳过 ${name}（${link} 里有东西在跑，不关它）"; skip_n=$((skip_n + 1)); continue
		fi
		if tmux link-window -k -d -s "$hid" -t "=$link" 2>/dev/null; then
			done_n=$((done_n + 1))
		else
			log "relink: ${name} 链接失败（${home} -> ${link}）"; skip_n=$((skip_n + 1))
		fi
	done <"$LINKS_FILE"
	log "relink: 接回 ${done_n} 个链接窗口，跳过 ${skip_n} 个"
}

# ── 2. 紫线：布局和窗口大小不一致的窗口，重设一次尺寸 ─────────────────────

fit() {
	local id w h zoomed layout root n=0
	while IFS="$TAB" read -r id w h zoomed layout; do
		[ -n "$id" ] && [ "$zoomed" = 0 ] || continue
		root=${layout#*,}
		root=${root%%,*}
		[ "$root" = "${w}x${h}" ] && continue
		if tmux resize-window -t "$id" -x "$w" -y "$h" 2>/dev/null; then
			tmux set-option -wu -t "$id" window-size 2>/dev/null || true
			n=$((n + 1))
		fi
	done <<EOF
$(tmux list-windows -a -F "#{window_id}${TAB}#{window_width}${TAB}#{window_height}${TAB}#{window_zoomed_flag}${TAB}#{window_layout}" 2>/dev/null | sort -u)
EOF
	[ "$n" -gt 0 ] && log "fit: 修了 ${n} 个窗口的尺寸"
	return 0
}

# ── 3. 恢复后检查 ─────────────────────────────────────────────────────────

# 输出还停在 shell 的 AI pane：pane 地址 <TAB> pane id <TAB> window id <TAB> 工具 <TAB> 窗口名
failed_panes() {
	[ -s "$SNAPSHOT" ] || return 0
	local pane tool info pid cmd wid wname seen="|"
	while IFS="$TAB" read -r pane tool; do
		[ -n "$pane" ] || continue
		# pane 地址是 session:窗口编号.pane编号；在那个 session 的 pane 列表里精确找，找不到就不算
		info=$(tmux list-panes -s -t "=${pane%:*}" \
			-F "#{window_index}.#{pane_index}${TAB}#{pane_id}${TAB}#{pane_current_command}${TAB}#{window_id}${TAB}#{window_name}" 2>/dev/null |
			awk -F"$TAB" -v k="${pane##*:}" '$1 == k { print $2 "\t" $3 "\t" $4 "\t" $5; exit }')
		[ -n "$info" ] || continue
		IFS="$TAB" read -r pid cmd wid wname <<EOF
$info
EOF
		case "$seen" in *"|$pid|"*) continue ;; esac
		seen="$seen$pid|"
		case "$SHELLS" in *" ${cmd#-} "*) printf '%s\t%s\t%s\t%s\t%s\n' "$pane" "$pid" "$wid" "$tool" "$wname" ;; esac
	done <<EOF
$(jq -r '(.sessions // [])[] | select(type == "object") | [.pane // "", .tool // ""] | @tsv' "$SNAPSHOT" 2>/dev/null)
EOF
}

# 只对没人在看的 pane 重试：用 assistant-resurrect 自己的恢复脚本，喂它一份只含失败 pane 的清单
retry_failed() {
	local failed="$1" visible panes_json tmpdir
	visible="|$(tmux list-clients -F '#{window_id}' 2>/dev/null | tr '\n' '|')"
	panes_json=$(printf '%s\n' "$failed" | awk -F"$TAB" -v vis="$visible" 'index(vis, "|" $3 "|") == 0 { print $1 }' | jq -R . | jq -sc .)
	[ -n "$panes_json" ] && [ "$panes_json" != "[]" ] || return 0
	[ -f "$ASSISTANT_RESTORE" ] || return 0
	tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/restore-extras.XXXXXX") || return 0
	if jq --argjson panes "$panes_json" \
		'{timestamp, sessions: [(.sessions // [])[] | select(.pane as $p | $panes | index($p))], relaunch: []}' \
		"$SNAPSHOT" >"$tmpdir/assistant-sessions.json" 2>/dev/null; then
		log "check: 重试 $(printf '%s' "$panes_json" | jq 'length') 个 pane"
		TMUX_RESURRECT_DIR="$tmpdir" bash "$ASSISTANT_RESTORE" >/dev/null 2>&1 || true
		[ -f "$tmpdir/assistant-restore.log" ] && sed 's/^/  retry: /' "$tmpdir/assistant-restore.log" >>"$LOG" 2>/dev/null
	fi
	rm -f "$tmpdir/assistant-sessions.json" "$tmpdir/assistant-restore.log"
	rmdir "$tmpdir" 2>/dev/null || true
}

announce() {
	local msg="$1" c
	for c in $(tmux list-clients -F '#{client_name}' 2>/dev/null); do
		tmux display-message -c "$c" -d 20000 "$msg" 2>/dev/null || true
	done
}

check() {
	local since="${1:-}" grace waited=0 total failed names n
	grace=$(opt @restore-extras-grace 60)
	[ -s "$SNAPSHOT" ] || { log "check: 没有 AI 会话清单，不检查"; return 0; }
	total=$(jq '[(.sessions // [])[] | select(type == "object")] | length' "$SNAPSHOT" 2>/dev/null || echo 0)
	[ "$total" -gt 0 ] 2>/dev/null || { log "check: 清单里没有 AI 会话"; return 0; }

	# 等 assistant-resurrect 把恢复命令打完（它在日志里写一行 restored N of M），最多 15 分钟
	if [ -n "$since" ]; then
		while [ "$waited" -lt 900 ]; do
			if [ -f "$ASSISTANT_LOG" ] && awk -v since="[$since]" \
				'substr($0, 1, 22) >= since && /restored [0-9]+ of [0-9]+ assistant|no assistant panes to restore|skipping restore/ { found = 1 } END { exit !found }' \
				"$ASSISTANT_LOG"; then
				break
			fi
			sleep 5
			waited=$((waited + 5))
		done
	fi
	sleep "$grace"
	fit

	failed=$(failed_panes)
	if [ -n "$failed" ]; then
		retry_failed "$failed"
		sleep "$grace"
		failed=$(failed_panes)
	fi

	if [ -z "$failed" ]; then
		log "check: ${total} 个 AI 窗口都起来了"
		announce "恢复检查：${total} 个 AI 窗口都起来了"
	else
		n=$(printf '%s\n' "$failed" | wc -l | tr -d ' ')
		names=$(printf '%s\n' "$failed" | awk -F"$TAB" '{ printf "%s%s（%s）", (NR > 1 ? "、" : ""), $5, $1 }')
		log "check: ${total} 个 AI 窗口，${n} 个没起来：${names}"
		announce "恢复检查：${n} 个 AI 窗口没起来：${names}"
	fi
}

# ── 钩子入口 ──────────────────────────────────────────────────────────────

post_save_layout() {
	local file="${1:-}" order="$(dirname "$SELF")/session-order.sh"
	if [ -n "$file" ] && [ -f "$order" ]; then
		bash "$order" sort-save-file "$file" || true
	fi
	save_links
}

pre_restore_pane_processes() {
	local since
	since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
	log "restore: 开始"
	relink
	fit
	if [ -f "$SIDECAR" ]; then
		cp -f "$SIDECAR" "$SNAPSHOT" 2>/dev/null || true
	else
		: >"$SNAPSHOT" 2>/dev/null || true
	fi
	tmux run-shell -b "bash '$SELF' check '$since' >/dev/null 2>&1" 2>/dev/null || true
}

case "${1:-}" in
post-save-layout) post_save_layout "${2:-}" ;;
pre-restore-pane-processes) pre_restore_pane_processes ;;
save-links) save_links ;;
relink) relink ;;
fit) fit ;;
check) check "${2:-}" ;;
failed) failed_panes ;;
*)
	echo "用法: restore-extras.sh post-save-layout <file> | pre-restore-pane-processes | save-links | relink | fit | check [since] | failed" >&2
	exit 2
	;;
esac
