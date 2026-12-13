# dotfiles — AI agent 指南

larryli 的个人配置仓库。GNU Stow 风格管理,远程 `git@github.com:larrylizhao/dotfiles.git`。

## 架构(必须先理解)

每个顶层目录是一个 **stow 包**,其内部目录树镜像 `$HOME`:

```
~/dotfiles/
├── zsh/        → .zshrc, .config/zsh/aliases.zsh, .local/bin/pcl(列出/接管 Paseo 里的 claude 会话)
├── git/        → .gitconfig
├── starship/   → .config/starship.toml
├── ghostty/    → Library/Application Support/com.mitchellh.ghostty/config.ghostty
├── claude/     → .claude/CLAUDE.md(Claude Code 全局指令)
├── tmux/       → .config/tmux/{tmux.conf,window-icon.sh}
└── nvim/       → .config/nvim/init.lua(裸 nvim / vi 的最小配置)
```

> ⚠️ **`claude` 包必须用 `stow --no-folding claude`**。`~/.claude` 里大部分是运行时状态(对话记录、session、缓存);若目标目录不存在,stow 默认会把整个 `~/.claude` 链成仓库目录,这些状态就全漏进这个**公开**仓库。skills 含私有内容,放在私有仓库 `larrylizhao/claude-kit`,不进这里。

`stow zsh` 会把 `zsh/` 下的文件**软链**到 `$HOME` 对应位置。所以:

> ⚠️ **编辑 `~/.config/tmux/tmux.conf`、`~/.zshrc` 等,改的就是本仓库文件**(它们是软链)。这是特性也是陷阱。

## 改配置时的约定

0. **改前先确认目标是软链**(`ls -l <路径>` 看有没有 `->`,或比 inode)。stow 可能只链了部分文件,残留的真实副本会和仓库**双向漂移**——表面正常(zsh 照常加载),实则你编辑/提交的是两个不同文件。曾发生:`~/.config/zsh/aliases.zsh` 是脱钩的真实副本,编辑生效但 `git` 看不到改动。修法:以真实文件为准合并进仓库 → `rm` 真实文件 → `ln -s` 回仓库(或 `stow` 重链)。
1. **直接编辑目标路径即可**(软链会落到仓库),或直接编辑仓库内文件——等价。
2. **生成物绝不入库**:插件、缓存、运行时数据。已在 `.gitignore` 排除(如 `tmux/.config/tmux/plugins/`)。新增工具若会在配置目录生成内容,先加 `.gitignore`(用仓库内真实路径,不是软链后的路径)。
3. **提交按语义分组**:一个逻辑改动一个 commit(例:`zsh: ...`、`git: ...`),不要一坨 "update configs"。
4. **commit 不自动 push**,等用户审阅。
5. 新配置优先纳入 dotfiles;但工具自动生成、含机器相关状态的(`gh`/`iterm2`/`raycast` 等)保持游离不纳管。
6. **只在某台机器成立的值不入库**:工作目录路径、session 名、公司身份、公司专用的快捷方式这类。仓库里的配置读一个变量并给通用默认值,具体的值写在本机文件里,文件不存在时一切照默认值走。本机文件:
   - tmux:`~/.config/tmux/local.conf`(如 `@new-session-dir`)和 `~/.config/tmux/session-order.txt`
   - zsh:`~/.config/zsh/local.zsh`(如 `TMUX_START_DIR`)
   - git:`~/.gitconfig.local`(如这台机器用的身份)

   前三个在仓库目录里,已 gitignore;`~/.gitconfig.local` 在仓库外。本机文件没有 git 历史,改之前想清楚。

## 关键工具链

- **shell**: zsh + fnm(node)+ starship + fzf + zsh-autosuggestions/syntax-highlighting(brew)
- **terminal**: ghostty(Catppuccin Mocha 基础上自定义前/背景色)
- **tmux**: prefix `C-s`,Rosé Pine 状态栏;TPM 管理插件;resurrect+continuum 做 session 持久化(每 15min 自动存档、启动自动恢复、node/npm/pnpm/yarn 进程重启),assistant-resurrect 按 session ID 精确恢复 claude 会话(靠注入 `~/.claude/settings.json` 的 SessionStart/End hook;claude 绝不能进 `@resurrect-processes`,会双开)。手动键:`prefix+r` reload、`prefix+S`/`prefix+R` 存/恢复。
- **nvim**: 裸 `nvim`/`vi` 用 `nvim/` 包里的最小 init.lua(鼠标 + 同步系统剪贴板)。四套 distro 经 `NVIM_APPNAME` 别名切换(`lazyvim`/`nvchad`/`astronvim`/`nvimdots`),均未纳管。

## 换新机恢复

```sh
git clone git@github.com:larrylizhao/dotfiles.git ~/dotfiles
cd ~/dotfiles
# 装 stow: brew install stow
stow zsh git starship ghostty tmux nvim # 软链各包到 $HOME
# tmux 插件(被 gitignore,需重新拉取):
git clone https://github.com/tmux-plugins/tpm ~/.config/tmux/plugins/tpm
# 进 tmux 后按 prefix(C-s) + I 安装 resurrect/continuum

# ── Claude Code ──
stow --no-folding claude                 # 全局 CLAUDE.md(--no-folding 不能省,见上)
git clone git@github.com:larrylizhao/claude-kit.git ~/Code/claude-kit   # 私有:skills
~/Code/claude-kit/install.sh all         # 软链 skills;只装部分:install.sh learn save ...
git clone git@github.com:larrylizhao/memo.git ~/.claude/memo            # 私有:memo 知识库
npm i -g @tobilu/qmd@2.5.3               # 需先装好 node(fnm)
qmd collection add ~/.claude/memo --name memo && qmd embed   # 建索引,首次会下载模型
```
依赖:`brew install stow fnm starship fzf tmux zsh-autosuggestions zsh-syntax-highlighting`
