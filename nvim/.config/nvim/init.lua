-- ─── 鼠标 ───────────────────────────────────
-- 拖选进 nvim 的 Visual 模式，点击、滚轮、拖分屏都归 nvim（kickstart.nvim、LazyVim 默认都开）
-- 想要 iTerm2 自己的选中（松手自动复制、⌘C）：按住 ⌥ Option 再拖
vim.o.mouse = 'a'

-- ─── 剪贴板：和 macOS 系统剪贴板同步 ────────
-- y / d / c / p 直接读写系统剪贴板（macOS 下走 pbcopy / pbpaste）
-- 放进 vim.schedule：首次探测剪贴板工具会拖慢启动（kickstart.nvim 的写法）
vim.schedule(function()
  vim.o.clipboard = 'unnamedplus'
end)
