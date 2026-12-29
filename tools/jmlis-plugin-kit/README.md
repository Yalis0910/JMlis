# JMlis 插件集合仓库模板（`jmlis-plugin-kit`）

本目录可直接推送至一个独立的 GitHub 仓库（如 `github.com/<owner>/jmlis-plugins`），在 JMlis 客户端内粘贴仓库地址（`owner/repo`）即可一键订阅、按分类勾选安装和检查更新。

## 目录结构

```text
jmlis-plugin-kit/
├── index.json                  # 由 publish_plugins.mjs 自动生成的校验索引
├── tools/
│   ├── jmlis_runtime.js        # 与 App 端完全一致的共享运行时
│   ├── publish_plugins.mjs     # 零依赖 Node 校验与索引生成脚本
│   └── test_plugin.mjs         # 命令行真网联调自检工具
└── plugins/
    ├── book18/main.js          # 小说示例插件
    └── wnacg/main.js           # 漫画示例插件
```

## 常用命令

```powershell
# 离线沙箱校验并预览（不写文件）
node tools/publish_plugins.mjs --dry-run

# 校验并重新生成 index.json（含 sha256）
node tools/publish_plugins.mjs

# 联调测试单个插件
node tools/test_plugin.mjs book18
node tools/test_plugin.mjs wnacg
```
