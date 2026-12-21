# ── Files ─────────────────────────────────────
# Replacement tools keep their own names (l, ll, lt, bat): ls and cat stay the
# system ones, because agents and scripts rely on their flags and behaviour.
alias l="eza --icons --group-directories-first -a"
alias ll="eza --icons --group-directories-first -a -l --git --time-style=relative --no-user"
# --git-ignore hides node_modules, .next and the like, which otherwise flood the tree
alias lt="eza --icons --group-directories-first --tree --level=2 --git-ignore"

# ── Git ───────────────────────────────────────

function git_main_branch() {
  command git rev-parse --git-dir &>/dev/null || return
  local ref
  for ref in refs/{heads,remotes/{origin,upstream}}/{main,trunk}; do
    if command git show-ref -q --verify $ref; then
      echo ${ref:t}
      return
    fi
  done
  echo master
}
alias g="git"
alias ga="git add"
alias gaa="git add --all"
alias gb="git branch"
alias gba="git branch -a"
alias gc="git commit -v"
alias gc!="git commit -v --amend"
alias gcm='git checkout $(git_main_branch)'  # 切到 main/master（omz 原意）
alias gco="git checkout"
alias gcb="git checkout -b"
alias gd="git diff"
alias gds="git diff --staged"
alias gf="git fetch"
alias gl="git pull"
alias gp="git push"
alias gpf="git push --force-with-lease"
alias glg="git log --stat"
alias glog="git log --oneline --decorate --graph"
alias gloga="git log --oneline --decorate --graph --all"
alias gm="git merge"
alias gmom='git merge origin/$(git_main_branch)'
alias grb="git rebase"
alias grbi="git rebase -i"
alias gst="git status"
alias gss="git status -s"
alias gsb="git status -sb"
alias gsta="git stash push"
alias gstp="git stash pop"
alias gstl="git stash list"
alias gsw="git switch"
alias gswc="git switch -c"
alias grh="git reset HEAD"
alias grhh="git reset HEAD --hard"
alias gcp="git cherry-pick"
# —— 从 oh-my-zsh git 插件补回的高频别名 ——
alias gcl="git clone"
alias gcmsg="git commit -m"
alias gpsup='git push --set-upstream origin $(git rev-parse --abbrev-ref HEAD)'  # 推新分支
alias grbc="git rebase --continue"
alias grba="git rebase --abort"
alias gbd="git branch -d"
alias gbD="git branch -D"
alias gpristine='git reset --hard && git clean -dffx'  # 彻底还原工作区（慎用）
# 删除所有已合并进主分支的本地分支
alias gbda='git branch --no-color --merged | command grep -vE "^([+*]|\s*($(git_main_branch))\s*$)" | command xargs git branch -d 2>/dev/null'

# ── Neovim ────────────────────────────────────
alias vi="nvim"
alias lazyvim="NVIM_APPNAME=lazyvim nvim"
alias nvchad="NVIM_APPNAME=nvchad nvim"
alias astronvim="NVIM_APPNAME=astronvim nvim"
alias nvimdots="NVIM_APPNAME=nvimdots nvim"

# ── macOS 防休眠 ──────────────────────────────
# awake 后台保持唤醒，superawake 同时禁止合盖休眠，rest 恢复。
unalias awake awake1 awake2 highawake 2>/dev/null || :
unfunction highawake 2>/dev/null || :
function awake superawake rest sleepstat {
  /usr/bin/python3 -IS "${${(%):-%x}:A:h}/sleep_modes.py" "${funcstack[1]}" "$@"
}

# ── tmux ──────────────────────────────────────
# 全新 session 默认从 ~/Code 启动（attach / resurrect 恢复不受影响）。
# 某台机器要换目录：在 local.zsh 里设 TMUX_START_DIR
tmux() { ( cd "${TMUX_START_DIR:-$HOME/Code}" 2>/dev/null; command tmux "$@" ) }

# ── GLM（智谱）委派 ────────────────────────────
# glm "任务描述"  跑一轮 headless claude 让 GLM 帮你干活（Anthropic 兼容端点）。
# 自动选模型：按偏好顺序（好→兜底）用 1-token 预检额度，永远用「当前可用的最好模型」，
# 额度用光自动降级；预检避免了把已耗尽的模型丢给 claude 傻等重试。
# 密钥读自 ~/.config/glm/apikey（仓库外真实文件，永不入库）。
# 覆盖：GLM_MODELS="glm-5.2 glm-4.5-air" 改偏好顺序；glm --model X "..." 跳过自动选择。
# 端点行为对齐官方 Claude Code 配置：长超时 + 关闭对 Anthropic 的非必要遥测回连。
glm() {
  local keyfile=~/.config/glm/apikey
  local base="https://open.bigmodel.cn/api/anthropic"
  [[ -r "$keyfile" ]] || { echo "❌ 没找到 GLM 密钥：$keyfile" >&2; return 1; }
  local key; key="$(< "$keyfile")"

  # 端点行为对齐官方配置：长超时（复杂任务不被切）+ 关闭对 Anthropic 的非必要回连
  local -a envcommon=(
    ANTHROPIC_BASE_URL="$base"
    ANTHROPIC_AUTH_TOKEN="$key"
    API_TIMEOUT_MS="3000000"
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1"
    ANTHROPIC_SMALL_FAST_MODEL="glm-4.5-air"
  )

  # 你显式 --model 时尊重之，跳过自动选择
  # 用 env 而非赋值前缀：数组展开的 VAR=val 不会被 zsh 当赋值前缀识别，必须交给 env
  if [[ "$*" == *"--model"* ]]; then
    env "${envcommon[@]}" claude -p "$@"
    return
  fi

  # 偏好顺序：最好 → 兜底（glm-5.2 旗舰 → glm-4.6 → air 额度最厚兜底）
  local -a models=(${=GLM_MODELS:-glm-5.2 glm-4.6 glm-4.5-air})
  local m resp http body model=""
  for m in "${models[@]}"; do
    resp=$(curl -s --max-time 15 -w $'\n%{http_code}' "$base/v1/messages" \
      -H "x-api-key: $key" -H "anthropic-version: 2023-06-01" -H "content-type: application/json" \
      -d "{\"model\":\"$m\",\"max_tokens\":1,\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}")
    http="${resp##*$'\n'}"; body="${resp%$'\n'*}"
    if [[ "$http" == "200" && "$body" != *'"type":"error"'* ]]; then
      model="$m"; break
    fi
    echo "⚠️ $m 不可用（HTTP $http），降级尝试下一个…" >&2
  done
  [[ -z "$model" ]] && { echo "❌ 所有候选模型都不可用（额度耗尽或端点故障）" >&2; return 1; }
  [[ "$model" != "${models[1]}" ]] && echo "→ 已降级到 $model" >&2

  env "${envcommon[@]}" ANTHROPIC_MODEL="$model" claude -p "$@"
}
