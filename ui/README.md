# HUD（HTML 层）

游戏界面全部由 **HTML + CSS** 渲染，通过 [godot_wry](https://github.com/doceazedo/godot_wry)
的 `WebView` 节点以 **OS 级原生覆盖层**叠在游戏画面之上。分两层：

| 层 | 内容 | 何时显示 |
| --- | --- | --- |
| 常驻 HUD | 左上昵称 + 体力/技能蓝/血量/灵力四条 + LV、右侧竖排菜单、左下横排菜单 | 一直显示 |
| 毛玻璃卡片 `#card` | 技能雷达页 / 地图 / 好友 / 背包 / 任务 / 聊天 / 帮助 / 设置 | 按 **E** 唤出，居中占窗口 70% |

改成 HTML 的原因有两条，都是 Godot 做不到或做不好的：

1. **对齐**：Godot 的容器布局（HBox/VBox + 主题覆盖 + 字体度量）不是浏览器盒模型，
   逐像素调不准；CSS 可以在浏览器里直接改，改一像素 = 改一个数字，不用重启游戏。
2. **真毛玻璃**：`backdrop-filter: blur(16px)` 能真正模糊卡片背后的 3D 场景。
   Godot 的 `StyleBoxFlat` 只有半透明填充，没有背景模糊——旧版只能拿深色近似。

---

## ⚠️ 依赖：必须先安装 godot_wry 插件

`addons/godot_wry/` **不在版本库里**（约 23MB，含三平台原生二进制与官方示例）。
新克隆本项目后，**不做这一步则 HTML HUD 不会出现**——`hud.gd` 检测不到 `WebView` 类，
会自动降级回旧的 Godot 控件版状态条（能玩，但没有菜单坞和毛玻璃卡片）。

### 安装步骤（一次性，约 1 分钟）

1. 打开 **Godot 4.7.x**（本项目用 4.7.2.stable.mono）的 Asset Library 页面：
   <https://godotengine.org/asset-library/asset/3426>
   或直接从 GitHub Releases 下载：
   <https://github.com/doceazedo/godot_wry/releases>

2. 下载 **v1.0.2** 的发布包 `godot_wry.zip`（约 9.9MB）。

   校验值（可选，确认下载完整）：
   ```
   sha256 706b407aca47df0626df26997a3e825a49c91985a199cead3d0b75d35fca783c
   ```

3. 解压后，把压缩包内 `godot_wry/addons/godot_wry/` 整个目录放到本项目的
   `game/addons/godot_wry/`，最终结构应为：

   ```
   game/
   └── addons/
       └── godot_wry/
           ├── WRY.gdextension
           ├── bin/
           │   ├── x86_64-pc-windows-msvc/godot_wry.dll
           │   ├── x86_64-unknown-linux-gnu/libgodot_wry.so
           │   └── universal-apple-darwin/libgodot_wry.framework/
           ├── index.html
           └── examples/          ← 用不到，可删（省约 11MB）
   ```

4. 重新打开项目（或用 `项目 → 重新加载当前项目`）。GDExtension 在启动时加载，
   热重载不会生效。

5. 验证：启动游戏进世界，左上应出现昵称 + 四条进度条，右侧 6 个圆形菜单按钮、
   左下 3 个。若没有，看 Godot 输出面板是否有
   `[HUD] HTML HUD 挂载失败，回退到 Godot 控件版`。

### 运行环境要求

| 平台 | 依赖 |
| --- | --- |
| Windows 10/11 | **WebView2 Runtime**。Win11 自带；Win10 若缺，从 <https://developer.microsoft.com/microsoft-edge/webview2/> 装 Evergreen Runtime |
| Linux | 需 `libwebkit2gtk-4.1`（Debian/Ubuntu：`apt install libwebkit2gtk-4.1-dev`） |
| macOS | 系统自带 WebKit，无需额外安装 |

> **透明度限制**：Windows / macOS 支持透明背景（本项目依赖这个）；Linux X11 下
> WebView 透明不支持（上游已知问题），HUD 会带一块不透明底色，但不影响功能。

---

## 文件说明

| 文件 | 作用 |
| --- | --- |
| `hud.html` | 全部界面：常驻 HUD + 8 个卡片页 + 内联 CSS + 内联 JS 桥接。图标以 base64 SVG 内嵌，**无外部依赖，可离线**。双击可在浏览器里直接调样式。 |
| `../code/outer/hud_webview.gd` | GDScript 侧桥接类：创建 WebView、下发状态/列表/聊天、接收点击。 |
| `../code/outer/hud.gd` | HUD 主体。保留原有一切接口（`set_life` / `set_user_name` / `set_red` / `set_panel_open` / `show_toast`），内部把数据同时喂给 HTML 层。 |

---

## 通信协议

双向都走 JSON 字符串。

### GDScript → HTML

用 `WebView.eval()` 调页面里的 `window.hud.dispatch(...)`。`hud_webview.gd` 已封装成几个方法：

| 方法 | 作用 |
| --- | --- |
| `push_state(state)` | 刷昵称 + 四条进度条 + 等级。`state` 支持 `nickname` / `stamina` / `mana` / `hp` / `spirit`（均为 0-100 百分比）/ `level` / `red` |
| `push_card(open, page)` | 开关毛玻璃卡片。`page` = `skill`/`map`/`friends`/`bag`/`quest`/`chat`/`help`/`setting`，空字符串 = 关闭 |
| `push_list(kind, groups)` | 下发列表数据（好友 / 背包 / 任务）。`groups` 形如 `[{"title":"在线","rows":[{"name":"小黑","sub":"巨树之森","online":true}]}]` |
| `push_chat(who, text, mine)` | 追加一条聊天消息 |

### HTML → GDScript

页面里 `ipc.postMessage(JSON.stringify({...}))`，GDScript 侧收 `ipc_message` 信号：

| type | 载荷 | 含义 |
| --- | --- | --- |
| `hud_ready` | `w`, `h`, `dpr` | 页面加载完成，可以开始下发 |
| `hud_action` | `id`（页面 key）、`name`（中文名） | 点了 dock 菜单 |
| `hud_chat` | `text` | 聊天框里按了回车 / 点发送 |

`hud_webview.gd` 已封装，宿主只需实现 `on_hud_action(id, label)`。

---

## E 键与卡片

- E 键由 `world_base.toggle_panel()` 处理。HTML 模式下面板不再实例化 Godot 的
  `character_panel.tscn`，而是翻转 `_panel_open_html` 并调 `hud.set_panel_open()`，
  后者转成 `push_card()` 下发到页面。
- 卡片打开时 `world_base` 把鼠标切到 `MOUSE_MODE_VISIBLE`（要能点按钮），
  关闭时恢复 `MOUSE_MODE_CAPTURED`（回到第一人称视角）。
- 点 dock 上同一个菜单按钮两次 = 收起；点「退出」= 收起。

---

## 修改 HUD 的正确姿势

1. **先在浏览器里调**：直接双击 `game/ui/hud.html` 打开。想看到真实数据，
   在控制台执行：
   ```js
   HUD.state.spiritTotal = 378;      // 灵力（自动换算等级）
   HUD.set('hp', 55);                // 改血量
   HUD.openPage('skill');            // 打开技能页
   ```
2. **再进游戏验证**：改完刷新游戏即可（WebView 每次启动重新加载页面）。

不要为了对齐去改 `character_panel.gd` / `hud.gd` 里的 Godot 控件坐标——
那套是降级用的旧版，不是主路径。

### 三条实现约束（踩过的坑，改代码前必读）

1. **属性必须在 `add_child()` 之前设置**：`url` / `transparent` / `full_window_size`。
   `WebView` 的原生窗口在进树瞬间创建并立刻开始首次导航，后设 `url` 会让它
   兜底去加载插件作者的主页（GitHub 在国内还慢 → 白屏）。
2. **页面坐标是 CSS 逻辑像素**：Windows 125% 缩放下 `innerWidth = 922` 对应物理 1152，
   `devicePixelRatio = 1.25`。HUD 尺寸一律按 CSS px 写，不要手动乘缩放。
3. **`devtools` 必须 `false`**：为 `true` 时 Chromium 右键菜单会多出「检查」项，
   在游戏 HUD 里是破口。右键菜单本身也在 `hud.html` 的 JS 里 `preventDefault` 了。

---

## 调试

| 需求 | 做法 |
| --- | --- |
| 看浏览器控制台 | `hud_webview.gd` 里把 `web.set("devtools", true)`，再 `web.call("open_devtools")` |
| 对比新旧两版 | `hud.gd` 顶部 `USE_HTML_HUD` 改 `false` 即切回 Godot 控件版 |
| 单独跑 HUD 验证场景 | 用 `tests/hud_verify.tscn`（验证握手 / 状态下发 / 点击回调全链路，`1/2/3/4` 键手动触发） |
| 看 HUD 效果不登录服务器 | 用 `tests/hud_test.tscn`（加载 hud.html 并填假数据，供截图检查版面） |
