# SkyAutoPianoApp

光遇自动弹琴独立 App。基于 [Swipt](https://github.com/swipt-automation/swipt) 改造，把原先只能跑在插件里的能力做成完整 App。

无需越狱、无需巨魔，安装后自己签名就能用。目前最新版本见 [Releases](https://github.com/soci-art/SkyAutoPianoApp/releases)。

插件版订阅请去 [SkyAutoPianoSub](https://github.com/soci-art/SkyAutoPianoSub)，本仓库只发独立 App。

## 能做什么

- **内置曲库**：一千多首现成谱子，按字母排序，支持搜索
- **热歌榜**：合并网易云、QQ 音乐、酷狗、汽水音乐榜单，只显示曲库里有的歌
- **我的曲库**：支持从剪贴板或本地文件导入 Sky Studio JSON
- **播放队列**：自己加歌、排序，进入游戏后自动弹
- **页面内试听**：点圆按钮就能用钢琴音色先听一遍（插件版做不到）
- **键位校准**：自动识别 15 个琴键位置，支持重新识别和校验
- **自动更新检查**：打开 App 会检查新版本

## 使用流程（简版）

1. 安装并信任证书（自己签名）
2. 打开 App，完成配对和 LocalDevVPN 相关设置
3. 第一次使用先做一次键位校准
4. 在曲库里把想弹的歌加进队列
5. 点「进入游戏」，切到光遇开始播放

建议播放前打开专注模式（勿扰），避免通知把键位挡住。

## 和插件版的区别

| | 独立 App（本仓库） | 插件版 |
|---|---|---|
| 运行方式 | 独立安装 | 装在官方 Swipt 里 |
| 页面内试听 | 有 | 无 |
| 更新方式 | App 内检查 + Releases | 订阅链接 |
| 签名 | 自己签 | 跟随 Swipt |

## 构建

环境要求大致和上游 Swipt 一致，主要命令：

```bash
make build_ios          # Debug
make build_ios_ipa      # 出未签名 IPA
bun dev install         # 编译并装到设备
```

更完整的说明见 `CLAUDE.md` 和 `Makefile`。

## 和上游的关系

本仓库是 [swipt-automation/swipt](https://github.com/swipt-automation/swipt) 的 fork，遵循 GPL-3.0。  
除为光遇自动弹琴做的适配外，其余代码与上游保持一致。上游的问题请优先到原仓库反馈。

使用本仓库名称或标识不代表上游作者认可。

## License

GPL-3.0，详见 [LICENSE](LICENSE)。
