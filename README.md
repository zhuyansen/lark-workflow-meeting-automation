# lark-workflow-meeting-automation

> 会议自动化：从纪要到待办。一行命令搞定会议后的所有重复性工作。

飞书 CLI + Claude Code Skill，会议结束后自动完成：

1. **搜索会议** — 查找指定日期的会议记录
2. **获取纪要** — 从妙记中提取摘要和待办事项
3. **创建任务** — 在飞书任务中批量创建待办并指派
4. **生成文档** — 创建结构化纪要文档（或复用已有妙记）
5. **发送通知** — 将纪要摘要和待办发送到群聊

## 效果

```
╔══════════════════════════════════════╗
║    会议自动化：从纪要到待办           ║
╚══════════════════════════════════════╝

━━━ Step 1: 搜索会议 ━━━
  ✓ 找到 4 个会议

━━━ Step 2: 获取会议纪要 ━━━
  ✓ 找到妙记文档
  ✓ 获取到会议纪要（摘要 + 待办）

━━━ Step 3: 创建飞书任务 ━━━
  ✓ 任务已创建 (ID: b5a76ecd-xxxx)
  ✓ 已指派给用户

━━━ Step 4: 生成会议纪要文档 ━━━
  ✓ 已有妙记文档，直接复用

━━━ Step 5: 发送群聊通知 ━━━
  ✓ 通知已发送

━━━ 自动化完成 ━━━
  待办: 3 项任务已创建
  文档: https://feishu.cn/docx/xxxxx
  通知: 已发送
```

## 安装

### 前提条件

- [lark-cli](https://github.com/nicepkg/lark-cli) — 飞书命令行工具
- [jq](https://jqlang.github.io/jq/) — JSON 处理工具
- Bash 4.0+

### 作为 Claude Code Skill 安装

```bash
git clone https://github.com/zhuyansen/lark-workflow-meeting-automation.git
cp -r lark-workflow-meeting-automation ~/.claude/skills/
```

安装后在 Claude Code 中直接说「帮我整理会议纪要并创建待办」即可触发。

### 作为独立脚本使用

```bash
git clone https://github.com/zhuyansen/lark-workflow-meeting-automation.git
cd lark-workflow-meeting-automation
chmod +x meeting-automation.sh
```

### 配置 lark-cli

```bash
# 初始化应用配置
lark-cli config init --new

# 登录授权（需要 vc、task、im、docs 权限域）
lark-cli auth login --domain vc,task,im,docs
```

## 使用

```bash
# 查看帮助
bash meeting-automation.sh --help

# 预览模式（不实际执行）
bash meeting-automation.sh --dry-run

# 处理今天的会议
bash meeting-automation.sh

# 指定日期
bash meeting-automation.sh --date 2026-04-01

# 指定会议 ID
bash meeting-automation.sh --meeting-id 7620370091625106363

# 完整执行：处理会议 + 发送群聊通知
bash meeting-automation.sh --date 2026-04-01 --chat-id oc_xxx
```

### 参数说明

| 参数 | 说明 | 默认值 |
|------|------|--------|
| `--date YYYY-MM-DD` | 搜索指定日期的会议 | 今天 |
| `--meeting-id ID` | 直接指定会议 ID，跳过搜索 | - |
| `--chat-id oc_xxx` | 发送通知的群聊 ID | 不发送 |
| `--dry-run` | 预览模式，不实际创建 | false |

## 核心设计：bot 创建 + assign 给 user

任务创建采用 **bot 创建 → assign 给 user** 的模式：

```
bot: task +create → 获得 task GUID
bot: task +assign → 指派给 user open_id
user: 飞书待办列表中看到任务 ✓
```

这样做的好处：
- **不依赖 user token**：bot token 更稳定，不会因用户登录过期而失败
- **用户可见**：assign 后任务出现在用户的飞书待办列表中
- **可批量操作**：bot 可以同时指派给多个用户

## 踩坑指南

详见 [飞书CLI会议自动化实战.md](飞书CLI会议自动化实战.md)，记录了完整的探索过程和 6 个关键踩坑点。

## 文件结构

```
├── SKILL.md                      # Claude Code Skill 定义
├── README.md                     # 项目说明
├── meeting-automation.sh         # 自动化脚本
├── 飞书CLI会议自动化实战.md        # 实战文章（踩坑记录）
└── LICENSE                       # MIT License
```

## License

MIT
