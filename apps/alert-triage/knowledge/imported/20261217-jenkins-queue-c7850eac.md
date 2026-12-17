## Jenkins 构建队列堆积

现象：构建排队超过 20 个，executor 空闲但任务不动。常见原因：1) 标签 label 写错导致没有匹配的 agent；2) 某条流水线 holding 一个 agent 未释放（withCredentials 或 input 步骤挂住）；3) 磁盘满导致 workspace 无法创建。处置：先看 Manage Nodes 的在线状态，再 kill 掉卡住的 build，最后检查 agent 的 disk space 与标签。

<!-- source: dir:jenkins-queue.md | imported: 2026-12-17 10:42 -->
