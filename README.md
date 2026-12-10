# SkyAutoPianoApp

> **本仓库是 [Swipt](https://github.com/swipt-automation/swipt) 的 fork**，用于把《光遇》自动弹琴 **SkyAutoPiano** 做成一个独立 App：在 Swipt 宿主的应用层做适配，让插件版做不到的能力（页面内试听、画中画控制等）在 App 层实现。
>
> 光遇自动弹琴 App，无需越狱和巨魔，无需另外单独安装游戏即可实现自动弹琴，不要求签名环境。
>
> **目前状态：已发布 1.0.3，见 [Releases](https://github.com/soci-art/SkyAutoPianoApp/releases)。**

## 这是什么

- 上游：[swipt-automation/swipt](https://github.com/swipt-automation/swipt)（作者 nekohasekai）——通用 iOS 自动化平台，GPL-3.0。本仓库与上游保持 fork 关系，上游的版权与许可声明完整保留（见文末上游 README 原文及 LICENSE）。
- 本仓库的改动方向（规划中）：在宿主应用层为 SkyAutoPiano 做适配，例如把曲谱在页面内合成为钢琴声试听、用画中画窗口在游戏内控制播放（暂停/继续、上一首、下一首）等；构建按独立工程从源码进行，产物为未签名 IPA、由使用者自行签名。
- 插件版仍在维护：SkyAutoPiano 插件（运行于官方 Swipt 内）的订阅与发布已转到订阅仓库 [soci-art/SkyAutoPianoSub](https://github.com/soci-art/SkyAutoPianoSub)，本仓库不发布插件订阅。

## 与上游的关系

- 本仓库是衍生作品，遵循 GPL-3.0 发布；上游名称与标识的使用不代表上游作者的认可（上游许可声明中亦有此要求）。
- 除为上述适配所做的改动外，其余代码与上游一致；问题若出在上游本体，请优先到上游仓库反馈。

---

# 上游 README 原文（Swipt）

<p align="center">
  <img src="SkyAutoPiano/Assets.xcassets/SkyAutoPianoIcon.imageset/scroll.svg" alt="" width="160">
</p>

<h1 align="center">Swipt</h1>

<p align="center">The universal iOS automation platform.</p>

## Requirements

- iOS 27 (First-tier support)
- iOS 17.4–26 (I do not have actual devices for testing)

## Architecture

- Swipt SDK: A TypeScript SDK built upon CoreDevice, Accessibility services, and other developer services.
- Swipt API (MCP-compatible): Allows you to run a JS REPL based on the Swipt SDK directly, enabling you to control an iPhone or iPad, manage and debug Swiplets.
- Swipt CLI: A client for the Swipt API that offers a more comprehensive set of features than MCP.
- Swiplet: Apps that run within Swipt, built using the Swipt SDK and SwiftUI.

## Documentation

https://swipt.io

## LICENSE

```text
Copyright (C) 2026 by nekohasekai <i@sekai.icu>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see <http://www.gnu.org/licenses/>.

In addition, no derivative work may use the name or imply association
with this application without prior consent.
```
