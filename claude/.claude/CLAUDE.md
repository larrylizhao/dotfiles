
## 沟通节奏:一件一件来

- 我一次提了好几件事时:先列出来、按轻重缓急排好顺序,再一件一件推进;做完一件、我确认后再做下一件
- 每次回复只推进一件事,结尾最多留一个需要我决定的问题
- 回复要好消化,不要一次铺开太多信息

## Memo 知识库

我在 ~/.claude/memo/ 维护了一个个人知识库,通过 QMD CLI 检索。

目录结构:
- `experiences/` — /learn 写入的编码经验(decisions/patterns/domain/)
- `knowledge/` — /save 保存的外部知识(按主题分子目录)
- `tasks/` — /dev-log 记录的任务进度

三个输入 skill:
- /learn — 从对话提炼编码经验 → experiences/
- /save — 从链接抓取外部知识 → knowledge/
- /dev-log — 记录任务进度 → tasks/

编译管道:
- /ingest — 只审计 experiences/,编译通用规则到 CLAUDE.md,项目特定知识到项目 Memory
- /lint — 审计已编译规则,防止膨胀和腐烂(/ingest 管进,/lint 管出)

QMD 使用规则:
- 优先用 `qmd query`(混合搜索 + 重排序);回退用 `qmd search`(BM25)
- 统一走 Bash 调用 QMD CLI,不依赖 MCP 工具
- 新增 memo 文件后需 `qmd update && qmd embed` 更新索引

## Memo · hot-path 提示

对话中察觉到用户明确的、可长期复用的编码偏好/教训/决策时,在回复里主动提示一句:
`💡 这条像 durable 偏好,要 /learn 吗?`
由用户决定是否记录;**不自动写文件**。只在信号明确时提示,避免打扰。
