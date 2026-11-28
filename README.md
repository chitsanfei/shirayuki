

<div align="center">
    <hr>
    <img src="./.assets/icon.png" height="200" alt="Shirayuki">
    <h1>Shirayuki</h1>
    <b>一个为 PicACG（哔咔漫画）打造的第三方 iOS / macOS 客户端</b>
</div>

<br>

<p align="center">
    <a href="https://github.com/chitsanfei/shirayuki/issues"><img src="https://img.shields.io/github/issues/chitsanfei/shirayuki"></a>
    <a href="https://github.com/chitsanfei/shirayuki/forks"><img src="https://img.shields.io/github/forks/chitsanfei/shirayuki"></a>
    <a href="https://github.com/chitsanfei/shirayuki"><img src="https://img.shields.io/github/stars/chitsanfei/shirayuki"></a>
    <a href="https://github.com/chitsanfei/shirayuki/blob/master/LICENSE"><img src="https://img.shields.io/github/license/chitsanfei/shirayuki"></a>
    <a href="https://github.com/chitsanfei/shirayuki"><img src="https://img.shields.io/github/commit-activity/t/chitsanfei/shirayuki"></a>
</p>

---

## 介绍

Shirayuki 是用 SwiftUI 编写的 PicACG（哔咔漫画）第三方客户端，支持 iOS 和 macOS。

## 界面（v0.1.0）

| 首页 · 推荐 | 首页 · 最新 | 首页 · 分类 |
| :---: | :---: | :---: |
| ![首页 - 推荐](./docs/screenshots/iphone-recommended.png) | ![首页 - 最新](./docs/screenshots/iphone-latest.png) | ![首页 - 分类](./docs/screenshots/iphone-categories.png) |

| 我的 | 设置 | 漫画阅读器 |
| :---: | :---: | :---: |
| ![我的](./docs/screenshots/iphone-profile.png) | ![设置](./docs/screenshots/iphone-settings.png) | ![漫画阅读器](./docs/screenshots/iphone-reader.png) |

- **首页 · 推荐**：全屏竖向瀑布流，上下滑动逐部浏览。候选池来自你喜欢的 tag（LLM 画像 + 本机收藏/阅读权重），每批随机抽取 tag 并打乱结果，没有上传时间顺序；还没有偏好时回退到随机榜单。点按漫画或「立即阅读」直接进入阅读页，并带一个推近式入场动画；「详情」按钮仍会打开详情。
- **首页 · 最新 / 日榜 / 周榜 / 月榜**：使用统一的自适应栅格（`ComicGridLayout`）与等比例 `3:4` 封面卡片；iPhone 竖屏固定两列等宽等高、横屏与 iPad/Mac/visionOS 自动扩展列数，标题、作者、标签槽与底部统计基线严格对齐。模式栏依次是 推荐、最新、日榜、周榜、月榜、分类、记忆，并在切换时自动居中滚动到当前胶囊。
- **首页 · 分类**：分类不再弹窗，直接在首页内嵌展示；顶部栏、左右边距与滚动边沿模糊效果与榜单、对话、我的保持一致，选择分类后进入一致的自适应漫画栅格。
- 推荐页使用 OS 26 原生全屏分页流水线：`ScrollView` 配合 `.ignoresSafeArea()`、`.contentMargins(.all, 0, ...)`、`.scrollTargetBehavior(.paging)` 与 `.containerRelativeFrame([.horizontal, .vertical])`，使每本漫画在竖屏与横屏下都正好铺满整个屏幕/窗口且上下不露出相邻漫画；标题区、预览提示胶囊与底部操作区处于系统安全区内自适应排布（横屏自动切换紧凑单行布局），原生 `TabView` 保持 `.tabBarMinimizeBehavior(.never)` 避免折叠遮挡。
- 推荐封面与自动预览浏览图共用按原始像素宽高比锁定的 `aspectRatio(..., contentMode: .fill)` 裁切管道与自适应渐隐遮罩，在任意屏幕比例下均满屏铺满且无拉伸畸变、无黑边；「正在加载预览…」与「预览 X / Y」状态胶囊置于顶部模式栏正下方自然流式排布，不与模式胶囊重叠。
- 首页（非沉浸页）、对话、我的统一通过 OS 26 官方 `.safeAreaBar(edge: .top)` 与 `.scrollEdgeEffectStyle(.soft, for: .top)`（旧系统回退 `.safeAreaInset`）固定同一套 `AppTabHeader` 顶部栏，确保所有主栏目图标、标题、副标题、右侧玻璃按钮位置与字号完全对齐。
- 主栏目的图标与 AI 悬浮入口使用薄荷绿品牌色；首页主按钮、选项选中态和标签栏同步为薄荷绿。
- 三个主栏目的背景默认是纯黑或纯白，跟随「设置 → 外观」的系统 / 浅色 / 深色主题切换；只有加载卡片和启动状态使用带品牌底色的背景。
- 首页内容支持左右滑动切换顶部模式：例如在推荐向左滑到最新，再向左依次进入日榜、周榜、月榜。
- 设置项按平铺结构排列：「记忆与推荐」「首页推荐」与其他设置入口处于同一层级，不再单独划出分组。
- 首页自动预览开启后默认使用 2 秒间隔、低画质和 5 张；可在 1–5 张之间调整。预览会从当前漫画章节中随机抽页、按页码升序加载并轮播；图片严格按原图比例铺满全屏容器且透传手势，不影响上下翻页。
- **对话**：独立的 Agent 对话栏。可以让它搜索、打开漫画详情或直接开始阅读，搜索结果会以可点击卡片出现在对话里。
- **我的**：账户资料、收藏、下载、个性化推荐开关、独立的图片质量页、内容过滤、阅读与外观子页、记忆管理与退出登录。

iOS / iPadOS / macOS / visionOS 26 上使用系统原生 `TabView` 的 Liquid Glass 标签栏，以及 `safeAreaBar`、`scrollEdgeEffectStyle`、`glassEffect`、`GlassEffectContainer`（visionOS 与旧系统保留材质回退）等官方接口。内容延伸到安全区，控件以玻璃胶囊浮在安全区内之上。

## 功能

- **浏览**：首页推荐、日 / 周 / 月榜、分类、搜索和排序筛选。
- **漫画详情**：章节、标签、推荐漫画、点赞、收藏和阅读进度。
- **评论**：查看评论、发表评论和回复。一级评论在列表边缘继续滑动后松开翻页，二级回复使用分页按钮。
- **阅读**：纵向滚动或横向翻页、缩放、自动翻页、进度保存，支持章节下载和离线阅读。竖读或横读到达本章第一页/最后一页后继续滑动，会切换到上一话/下一话。
- **个人中心**：账户信息、收藏和每日打卡。
- **设置**：主题、语言、API 线路、图片质量、缓存和漫画筛选词。
- **AI 助手**：读取漫画与评论信息，协助收藏、评论等操作。支持 OpenAI Chat Completions / Responses 和 Anthropic Messages 兼容接口，默认模型为 DeepSeek `deepseek-chat`。
- **记忆**：把收藏、打开、点赞、阅读等本机信号折算成标签权重，并可用已配置的模型生成一份可编辑的口味画像。画像会作为推荐偏好与 Agent 的长期上下文；所有信号只保存在本机。记忆页和设置页都可以开启「自动总结」：开启后，启动或回到前台且距上次总结超过 24 小时时，会自动把行为摘要发送到模型服务；也可随时手动生成。

## 安装

从 [Releases](https://github.com/chitsanfei/shirayuki/releases) 下载应用，或到 [GitHub Actions](https://github.com/chitsanfei/shirayuki/actions/workflows/ios-unsigned-ipa.yml) 下载最新的未签名 iOS IPA。

iOS 安装包需要通过 AltStore、TrollStore 等工具签名或安装。

## AI 助手与隐私

- 登录凭据和模型 API Key 分开保存在系统钥匙串中。
- 使用助手时，必要的漫画、评论等信息会发送给你配置的模型服务；发送当前阅读页图片前会单独征求确认。
- 发表评论、回复、删除、点赞和举报都属于风险操作，需先开启风险权限。Ask 模式逐次确认，YOLO 模式按授权自动执行。
- 会话记录保存在本机，并按账户隔离。你主动输入的文本会原样保存，请勿在对话中粘贴密码或密钥。

## 开发

- 支持 iOS 17+ / macOS 14+，使用 Xcode 构建，Swift 5.9+。
- 评论页面和 AI 助手共用 `CommentRepository`。写请求不自动重试，网络失败后请先刷新，避免重复提交。
- 评论删除受服务端权限限制，普通账户可能无法使用。

本项目与 PicACG 官方无关，使用风险请自行承担。

## 许可证

`Shirayuki` 采用 `GPL-3.0` 许可证进行开源。

```text
This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <https://www.gnu.org/licenses/>.
```

## 参考

- [Kubai Icons](https://icons.kubai.design/)：三栏标题与操作按钮使用的线性图标（MIT）
- [Beautiful UI](https://www.beautifului.dev/)：Agent 思考态、工具调用与确认卡的交互参考
- [haka_comic](https://github.com/raoxwup/haka_comic)：接口实现、UI
- [pica-go](https://github.com/niuhuan/pica-go)：评论写入、回复及删除/隐藏接口参考
- [Apple Liquid Glass](https://developer.apple.com/documentation/SwiftUI/Landmarks-Building-an-app-with-Liquid-Glass)：UI
