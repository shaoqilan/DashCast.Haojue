# 副屏主题包

副屏使用 JavaScriptCore 和 CoreGraphics。每帧脚本读取数据快照并产生绘图指令，App 将背景资源和绘图结果合成一帧，经现有视频编码链发送给仪表。主题预览使用示例数据，可在未连接仪表时查看。

## 包结构

使用无压缩 ZIP 保存为 .dctheme。版本 2 要求根目录包含 manifest.json 和 theme.js，可选 preview.png。图片或视频放入 assets/，字体放入 fonts/。总大小上限为 24 MiB，单张图片为 4 MiB，单个字体为 1 MiB，视频为 20 MiB。

```json
{
  "version": 2,
  "identifier": "example.navigation",
  "name": "导航仪表",
  "themeVersion": "1.0.0",
  "width": 800,
  "height": 384,
  "background": "#0A141F",
  "fps": 24,
  "sources": ["navigation", "gps", "system"],
  "minAppBuild": 133,
  "actions": [{ "id": "nextPage", "title": "下一页" }],
  "pageCount": 2,
  "backgroundResource": {
    "asset": "assets/background.mp4",
    "fit": "cover",
    "poster": "assets/poster.png"
  }
}
```

backgroundResource 可用 PNG、JPEG、HEIC、WebP 图像，或本地 MP4、MOV 视频。视频只绘制画面，按 12 FPS 取帧并循环。fit 支持 cover、contain、stretch，默认 cover。未选本地背景且省略该字段时使用纯色画布。绘图指令在背景之上执行，ctx.clear 会以指定颜色覆盖画布。动画 fps 可设为 0–60，0 为按数据变化重绘。系统、媒体和 GPS 的低频字段额外定时刷新。

要允许用户自选背景，可在 v2 manifest 顶层添加 `"backgroundOverride": {"allowedTypes":["image","video"]}`。数组可只选一种。纯色主题同样可声明。省略声明或数组中没有支持的类型时，长按已安装主题不会显示「选择背景文件…」。

图片支持 PNG、JPEG、HEIC、WebP（最大 4 MiB），视频支持 MP4、MOV（最大 20 MiB，视频轨 0.04–600 秒）。App 校验文件后，把副本和选择设置按 identifier 存入 Application Support/ThemeOverrides。取消或导入失败会保留上次选择。同 identifier 的新版本继续声明该素材类型时，选择仍然生效。

仪表与主题预览优先绘制有效的本地背景，其次绘制包内 backgroundResource，最后使用 background 纯色。本地背景沿用包内 fit，缺省为 cover。长按「恢复默认背景」会删除该主题的本地设置和副本。


## 数据接口

| 对象 | 可用字段 |
| --- | --- |
| navigation | active、phase、title、direction、distance、distanceText、instruction、currentRoad、nextRoad、remainingDistance、remainingDistanceText、remainingTime、remainingTimeText、arrivalTime |
| gps | available、speed、displaySpeed、heading、altitude、latitude、longitude、horizontalAccuracy、verticalAccuracy、speedAccuracy、courseAccuracy、timestamp、acceleration、longitudinalG、turnRate、lateralAcceleration、lateralG、estimatedLean |
| motion | available、calibrated、lean、maxLeftLean、maxRightLean、roll、pitch、yaw、gravityX、gravityY、gravityZ、accelerationX、accelerationY、accelerationZ、totalG、rotationX、rotationY、rotationZ |
| media | title、artist、playing |
| vehicle | available、rpm、gear、fuel |
| system | time、date、weekday、darkMode、battery、instrumentConnected、carPlayConnected |
| event | key、source、gesture、sequence |
| carPlay | state、videoReady、commandReady |
| actionResult | status、key |
| theme | version、name、identifier、themeVersion、minAppBuild、width、height、background、fps、pageCount、sources、backgroundResource |

距离数字以米表示，剩余时间数字以秒表示。GPS 速度以 km/h 表示，displaySpeed 是逐帧平滑的速度。主题声明 gps 后，App 在主题投屏时启用定位，需要用户授权。缺失的数值与状态返回 null，缺失的显示文字返回空串。目前主题的媒体播放状态来自 CarPlay。车辆模型预留 OBD 字段，目前没有 OBD 实时采集。主题按键事件来自当前主题声明并绑定的自定义操作。

### 当前主题信息

从 App Build 132 起，脚本可以通过只读的 `data.theme` 访问当前主题的配置。Build 133 起可通过 `context.data.theme` 读取同一份数据。

- `width` 和 `height` 是主题逻辑画布的尺寸，`version` 是主题包格式版本，`themeVersion` 是主题自身的版本。
- 省略 `pageCount` 时读取到 `1`，省略 `fps` 时读取到 `0`。主题可用自己的状态变量记录当前页。省略 `minAppBuild` 时读取到 `null`。
- 用 `data.theme.sources.carplay` 或 `data.theme.sources.gps` 检查对应数据源是否在清单中声明。其余可读数据源为 `carplayExpand`、`navigation`、`motion`、`media`、`vehicle`、`system`、`buttons`。
- `data.theme.backgroundResource` 提供 `asset`、`fit`、`poster`。未配置背景资源时三个字段均为 `null`。已配置背景资源时，`fit` 默认是 `cover`，未设置的 `poster` 为 `null`。

```javascript
function render(context) {
    context.ctx.text({
        content: context.data.theme.name + " · " + ((context.frame.state.v_page || 0) + 1) + "/" + context.data.theme.pageCount,
        box: { x: 16, y: 16, width: context.data.theme.width - 32, height: 40 },
        fontSize: 24, color: "#FFFFFF"
    });
}
```

## 脚本与动画

```javascript
function render(context) {
    const v_alpha = Animation.pulse({ time: context.frame.time, period: 1200 });
    context.ctx.save({});
    context.ctx.setAlpha({ alpha: v_alpha });
    if (context.data.navigation.active) context.ctx.symbol({ name: context.data.navigation.direction || "location.fill",
        x: 40, y: 45, width: 110, height: 110, color: "#4AD9BA" });
    context.ctx.restore({});
    context.ctx.text({
        content: context.data.navigation.distanceText || context.data.navigation.title,
        box: { x: 175, y: 45, width: 565, height: 100, backgroundColor: "#172636", cornerRadius: 12 },
        offset: { x: 12, y: 8 },
        fontSize: 56, color: "#FFFFFF", align: "left", verticalAlign: "top"
    });
}
```

### 骑行数据与校准（Build 138）

使用新增字段请设置 `"minAppBuild": 138`。例如声明 `"sources": ["system", "gps", "motion", "navigation"]`，动态仪表建议设置 `"fps": 24`。只有声明 motion 并开始投屏才会启动手机运动采样，停止投屏后关闭。系统日期 `system.date` 为本地公历 yyyy.MM.dd，`system.weekday` 为周一至周日。

**压弯零点**：在平地停车，扶正车身并摆正车把，将手机牢固固定，屏幕朝向骑手，横竖屏均可，不可平放。在副屏的主题列表长按正在投屏且声明了 motion 的主题，点「校准压弯零点」，保持静止后确认。校准只在本次投屏有效，重新校准会清零左右峰值。支架位置改变需重新校准。手机未固定、车把转动或传感器漂移都会影响结果，不能当成车辆实测倾角。

| 字段（前缀为 data.） | 含义与单位 |
| --- | --- |
| gps.heading、timestamp | 地面行进方向（北为 0°，顺时针），不是手机朝向；定位时间为 Unix 秒 |
| gps.horizontalAccuracy、verticalAccuracy、speedAccuracy、courseAccuracy | 水平、垂直精度（米），速度精度（m/s），航向精度（度） |
| gps.acceleration、longitudinalG | 相邻原始地速之差除以采样间隔（m/s²），再除以 9.80665 得纵向 G，减速为负 |
| gps.turnRate、lateralAcceleration、lateralG、estimatedLean | 航向变化率（°/s），平均地速乘角速度（弧度/秒）得横向加速度（m/s²），换算为横向 G；理论倾角为 atan(横向 G) 的角度值，左负右正 |
| motion.available、calibrated | 有新鲜运动样本、已完成零点校准。校准状态不保证当前读数有效 |
| motion.lean、maxLeftLean、maxRightLean | 相对于零点的手机重力投影倾角（°，左负右正）；左右峰值均为正值或零，按主题读取频率统计 |
| motion.roll、pitch、yaw | 手机横滚、俯仰、偏航（°），偏航不是地理航向 |
| motion.gravityX/Y/Z、accelerationX/Y/Z、totalG | 手机坐标系各轴重力、去重力加速度、去重力合加速度大小（均为 G）；例如 motion.accelerationX |
| motion.rotationX/Y/Z | 手机各轴角速度（°/s） |

GPS 数据满 8 秒失效；导数要求相邻有效速度间隔 0.2–3 秒，最新样本不足 3 秒。转向计算还要求两次速度均至少 2 m/s 且航向有效。运动样本满 1 秒失效。无法获取的数值为 `null`，不要当零显示。未校准时 `motion.lean` 为空，可另行显示并标注 GPS 理论值，不能将其称为实测值。下例在转为数值变量前先检查空值：

```js
function render(context) {
    if (context.data.motion.lean !== null) context.ctx.text({ content: Animation.fixed({ value: context.data.motion.lean, digits: 1 }) + "°", box: { x: 20, y: 20, width: 240, height: 60 }, fontSize: 40, color: "#45FFDC" });
}
```

### 脚本语法与时间

frame.time 和 frame.timeSinceAction 以毫秒表示，frame.deltaTime 以秒表示。脚本可使用每条语句一个绘图调用、内联 if 条件、const v_ 开头的数值变量、有限的 Math 和 Animation 函数。对象可以跨行书写。脚本只读取表中字段，没有网络、系统 API、文件访问或循环。

`ctx`、`Animation` 和 `state` 的公开函数都接收一个 JavaScript 对象字面量。无参数的绘图操作传 `{}`。字段可以按任意顺序书写，值可以使用数据和表达式。同一个对象里的字段不能重复，也不能使用动态字段。对象参数需要 App Build 128 或更高版本。标准 `Math` 函数仍按 JavaScript 语法调用。

| 动画函数 | 参数字段 |
| --- | --- |
| `blink`、`pulse` | `time`、`period`，周期默认 1000 毫秒 |
| `lerp`、`colorLerp` | `from`、`to`、`progress` |
| `smooth` | `from`、`to`、`deltaTime`、`rate`，速率默认 8 |
| `easeInOut`、`easeOutBounce` | `progress` |
| `fixed` | `value`、`digits`，小数位默认 0 |

| 绘图函数 | 参数字段 |
| --- | --- |
| `rect` | `x`、`y`、`width`、`height`、`color`、`cornerRadius` |
| `line` | `x1`、`y1`、`x2`、`y2`、`color`、线宽 `width` |
| `circle` | 圆心 `x`、`y`、`radius`、`color` |
| `arc` | 圆心 `x`、`y`、`radius`、`startAngle`、`endAngle`、`color`、线宽 `width` |
| `path` | `points`、`color`、线宽 `width`，坐标串示例 `"10,20 30,40"` |
| `text` | `content`、`box`、`offset`、`fontSize`、`color`、`align`、`verticalAlign`、`font`、`fontWeight`、`bold` |
| `symbol` | `name`、`x`、`y`、`width`、`height`、`color` |
| `lanes` | `x`、`y`、`width`、`height`、高亮 `color` |
| `image` | `asset`、`x`、`y`、`width`、`height`、`fit` |
| `carplay` | `x`、`y`、`width`、`height`、`fit` |
| `carplayExpand` | `x`、`y`、`width`、`height`、`fit` |
| `linearGradient` | `x`、`y`、`width`、`height`、`startColor`、`endColor`、`angle` |
| `radialGradient` | `x`、`y`、`width`、`height`、`startColor`、`endColor` |
| `clear` | `color` |
| `save`、`restore` | 空对象 |
| `setAlpha` | `alpha` |
| `translate`、`scale` | `x`、`y` |
| `rotate` | `angle` |
| `clip` | `x`、`y`、`width`、`height` |
| `shadow` | `x`、`y`、`blur`、`color` |

坐标和尺寸使用主题逻辑画布的像素，原点在左上，向右和向下为正。角度使用度。画布随仪表输出等比缩放。文字框的 `box` 使用 `x`、`y`、`width`、`height`，可加背景 `backgroundColor` 和圆角 `cornerRadius`。省略背景色时文字框透明。文字先按 `align`（left、center、right，默认 left）和 `verticalAlign`（top、center、bottom，默认 top）对齐，再加 `offset.x`、`offset.y`。偏移只移动文字，超出文字框的部分会被裁切。`font` 可指定包内字体资源路径。

`frame.timeSinceAction` 是距最近一次已接收自定义操作经过的毫秒数。首次操作前为 0，每次自定义操作都会重新计时。启动动画可以用 `frame.time`。如果启动和操作都需要过渡动画，可以用 `context.data.event.sequence === 0 ? context.frame.time : context.frame.timeSinceAction` 选择计时来源。

使用 `frame.timeSinceAction` 的主题应将 `minAppBuild` 设为 134 或更高。旧脚本中的 `frame.pageTime` 可按用途改为 `frame.timeSinceAction` 或 `frame.time`。

系统字体默认使用半粗体（600）。`bold: true` 使用粗体（700），`bold: false` 使用常规（400）。`fontWeight` 可使用 100 至 900 的整百值，或 `ultralight`、`thin`、`light`、`regular`、`medium`、`semibold`、`bold`、`heavy`、`black`（`normal` 等同 `regular`）。有效的 `fontWeight` 优先于 `bold`。使用包内字体时，字重由所选字体文件决定，例如用 `font: "fonts/Inter-Bold.ttf"` 选择粗体文件。

### 实时 CarPlay 画面

此接口从 App Build 131 起可用。在 `manifest.json` 的 `sources` 中加入 `"carplay"`，将 `minAppBuild` 设为 131 或更高，再在 `render` 中加入以下指令。

```js
context.ctx.carplay({ x: 0, y: 0, width: 560, height: 384, fit: "contain" });
```

`contain` 是默认值，等比显示完整画面，留空处透出之前绘制的内容。`cover` 等比铺满矩形并裁切超出的边缘，`stretch` 拉伸到指定尺寸。绘图按脚本顺序执行。将视频矩形设成全画布，再用 `ctx.rect`、`ctx.text` 等指令绘制叠加内容。可通过 `ctx.setAlpha` 设置半透明效果。

Windows 主题编辑器及 App 的示例预览会在指定矩形中显示「等待 CarPlay 画面」。仪表投屏时，有实时视频便显示画面。省略 `fps` 或设为 0 时，主题每秒最多读取 30 次新视频帧，无新帧时按数据变化更新。

### CarPlay 独立导航地图

从 App Build 136 起，在 `manifest.json` 的 `sources` 中声明 `"carplayExpand"`，同时声明 `"navigation"` 可保留路线指引。地图来自独立的 AltScreen 111 视频通道。绘图参数和 `fit` 规则与 `ctx.carplay` 相同，视频解码、缩放和仪表输出由 App 处理。

```js
function render(context) {
    if (context.data.carPlay.expandVideoReady) context.ctx.carplayExpand({ x: 0, y: 0, width: 560, height: 384, fit: "contain" });
    if (!context.data.carPlay.expandVideoReady) context.ctx.text({ content: context.data.navigation.instruction || context.data.navigation.title, box: { x: 24, y: 40, width: 510, height: 90 }, fontSize: 36 });
}
```

主题中的 `expandVideoReady` 在收到可绘制的独立视频帧后变为 `true`。等待首帧、视频通道结束或连续 3 秒未解码到新帧时，主题可按示例绘制回退内容。直接调用 `ctx.carplayExpand` 时，无可用画面将显示等待地图的占位。

启动 CarPlay 前，先投屏地图主题，也可以在「副屏 → 切换编排」把它设为默认主题。已连接后再切入地图主题，若副屏提示重新连接 CarPlay，可保持豪爵仪表 Wi‑Fi 连接。上车验证时，先开启文件日志并观察是否出现「CarPlay 独立地图 111 已解码首帧」，再确认仪表显示独立地图、右侧导航卡仍更新，关闭地图或断开 CarPlay 时可回退。地图内容还取决于手机与导航应用提供的仪表地图场景。

### 导航图标

`ctx.symbol({ name, x, y, width, height, color })` 使用车机投屏所用 iPhone 的 iOS 系统符号。只要当前 iOS 支持该 SF Symbols 名称，主题即可使用。符号等比缩放并在指定矩形中居中，名称为空或系统找不到该符号时回退到 `location.fill`。Windows 主题编辑器以箭头近似显示，实际图形以 iPhone 为准。

主题可以用 `data.navigation.direction` 直接传入 App 根据导航动作生成的名称。目前 App 会输出这些名称：

| 名称 | 用途 |
| --- | --- |
| `arrow.turn.up.left` | 左转 |
| `arrow.turn.up.right` | 右转 |
| `arrow.up` | 直行 |
| `arrow.uturn.down` | 掉头 |
| `arrow.up.left` | 左前方 |
| `arrow.up.right` | 右前方 |
| `arrow.clockwise` | 环岛类动作 |
| `flag.checkered` | 到达目的地类动作 |

等待导航或 App 未识别转向时，`data.navigation.direction` 可能为空。使用自定义图标时，把图片放入 `assets/`，用 `ctx.image` 指定完整的包内路径。可在脚本中用转向名称选择相应图片，例如：

```javascript
if (context.data.navigation.direction === "arrow.turn.up.right") context.ctx.image({
    asset: "assets/turn-right.png", x: 40, y: 45, width: 110, height: 110, fit: "contain"
});
```

主题可通过副屏上传入 HTTPS URL 或导入本地包。同标识的新包会在脚本和资源通过校验后安装，正在投屏的主题在准备好首帧后切换。长按主题可恢复上一版或删除。

## 启动事件

`onStart(context)` 是可选函数。每次开启主题预览或开始一次主题投屏时，首次绘制前执行一次。安装时会单独用示例数据校验。启动时读取的是引擎已有的快照，GPS 和导航后续更新通过 `render` 提供。

```javascript
function onStart(context) {
context.state.set({ key: "v_delay", value: 180 });
if (context.data.system.instrumentConnected) context.state.set({ key: "v_page", value: 1 });
}

function render(context) {
const v_progress = Animation.easeInOut({ progress: (context.frame.time - (context.frame.state.v_delay || 0)) / 300 });
context.ctx.setAlpha({ alpha: v_progress });
context.ctx.text({ content: (context.frame.state.v_page || 0) === 0 ? "导航" : "仪表",
    box: { x: 24, y: 24, width: 200, height: 44 }, fontSize: 28, color: "#FFFFFF" });
}
```

主题可以在 `onStart` 通过 `context.state.set` 初始化页码，在 `onAction` 更新它。需要记录前一页时，用另一个主题状态值保存。

## 自定义按键与 CarPlay 操作

Build 133 起，`render`、`onStart` 和 `onAction` 各接收一个 `context` 对象。现有主题的 `render(ctx, data, frame)` 和 `onStart(state, data)` 仍可执行。

| 函数 | context 字段 |
| --- | --- |
| `render` | `ctx`、`data`、`frame` |
| `onStart` | `state`、`data`、`actions` |
| `onAction` | `state`、`data`、`frame.state`、`actions` |

在 `manifest.json` 的 `actions` 中声明自定义操作，每项填写 `id` 和显示用的 `title`。主题安装后，在蓝牙按键映射或音频按键映射中选择「主题名 · 操作名」。只有当前投屏主题的自定义操作会更新 `data.event` 并触发 `onAction`。App 和 CarPlay 的内置映射继续执行对应功能。

`data.event.key` 是清单中的操作 ID。`source` 是 `ble` 或 `mediaButton`，音频按键的 `gesture` 是 `single` 或 `double`。蓝牙按键的 `gesture` 为 `null`。`sequence` 每次自定义操作递增。

`onStart` 和 `onAction` 可通过 `context.state.set` 写入最多 16 个以 `v_` 开头的数值。`render` 通过 `context.frame.state` 读取最近提交的状态。按键完成后，即使静态主题也会重新绘制。状态在本次主题运行期间有效。

```javascript
function onAction(context) {
    if (context.data.event.key === "countPress") context.state.set({
        key: "v_count", value: (context.frame.state.v_count || 0) + 1
    });
}

function render(context) {
    context.ctx.text({ content: "按键次数 " + (context.frame.state.v_count || 0),
        box: { x: 24, y: 24, width: 260, height: 44 }, fontSize: 28, color: "#FFFFFF" });
}
```

这个示例的清单应包含 `"minAppBuild": 133` 及 `"actions": [{ "id": "countPress", "title": "按键计数" }]`。

### 在 onAction 中翻页

在清单填写 `"pageCount": 2`，并声明 `"actions": [{ "id": "previousPage", "title": "上一页" }, { "id": "nextPage", "title": "下一页" }]`。页码从 0 开始，翻页逻辑由脚本决定。

```javascript
function onAction(context) {
    const v_page = context.frame.state.v_page || 0;
    const v_total = context.data.theme.pageCount;
    if (context.data.event.key === "previousPage") context.state.set({ key: "v_page", value: (v_page + v_total - 1) % v_total });
    if (context.data.event.key === "nextPage") context.state.set({ key: "v_page", value: (v_page + 1) % v_total });
}

function render(context) {
    context.ctx.text({ content: "第 " + ((context.frame.state.v_page || 0) + 1) + " 页",
        box: { x: 24, y: 24, width: 260, height: 44 }, fontSize: 28, color: "#FFFFFF" });
}
```

Build 134 起，引擎忽略旧清单中的 `pageStep`，脚本校验也会拒绝 `state.setPage`、`data.event.page` 和 `data.event.previousPage`。旧主题可按上面的示例把翻页和页码迁移到主题状态。保留原有操作 ID 可以继续使用现有的按键映射。

### CarPlay 操作

从 Build 134 起，清单的 `permissions` 按 `context.actions` 的方法名声明。只填写脚本实际调用的方法，并将 `minAppBuild` 设为 134 或更高。App 执行请求前检查对应声明和用户授权。用户可以在副屏主题列表中授权或撤销，更新安装包后需要重新授权。

| 权限 | 调用 |
| --- | --- |
| `actions.carPlay` | 在 `onAction` 中发送 CarPlay 指令，或在 `onStart` 中打开地图或正在播放 |
| `actions.carplayExpand` | 从 Build 137 起，在 `onStart` 或 `onAction` 中控制独立地图 |
| `actions.startCarPlay` | 在 `onAction` 中调用 `context.actions.startCarPlay({})` 启动 CarPlay |
| `actions.stopCarPlay` | 在 `onAction` 中调用 `context.actions.stopCarPlay({})` 停止 CarPlay |

Build 133 主题仍可绘制和处理自定义按键。要恢复其中的 App 操作，请将旧的权限值换成上表中脚本实际调用的方法，更新最低构建号后重新导入和授权。

命令包括 `home`、`maps`、`nowPlaying`、`previousItem`、`select`、`nextItem`、`previousTrack`、`playPause`、`nextTrack`、`up`、`down`、`left`、`right`。每次回调最多提交一个操作。通过 `data.carPlay.commandReady` 可以读取当前能否发送指令。

要在 CarPlay 已连接时启动主题并打开地图，在清单声明 `"permissions": ["actions.carPlay"]`，并加入以下启动函数。主题首帧投屏后，App 会尝试执行请求。`whenReady: true` 允许在同一次 CarPlay 连接中等待命令通道，最多 5 秒。

```javascript
function onStart(context) {
    if (context.data.carPlay.state === "running") context.actions.carPlay({ command: "maps", whenReady: true });
}
```

`data.actionResult.status` 提供最近一次操作结果，可为 `accepted`、`waiting`、`notReady`、`denied`、`failed`、`busy`。编辑器预览可模拟 CarPlay 状态、主题按键和操作结果。

### 独立地图按键

将 `"carplayExpand"` 加入 `sources`，在 `permissions` 声明 `"actions.carplayExpand"`，并将 `minAppBuild` 设为 137 或更高。授权后可在 `onAction` 调用 `context.actions.carplayExpand({ command: "zoomIn" })`。

| `command` | 发给独立显示器的操作 |
| --- | --- |
| `zoomIn`、`zoomOut` | `changeMapZoomLevel`，原生地图分别放大或缩小一步 |
| `day`、`night` | `setNightMode`，请求日间或夜间外观 |
| `fullArea`、`insetArea` | `updateViewArea`，选用握手时声明的完整或内缩安全区，视频和主题绘制矩形尺寸保持原值 |
| `showMap` | `showUI`，请求手机已报告的独立地图场景 |

`onStart` 在主题激活时可提交一次同样的动作。省略 `whenReady` 时立即检查是否可发送。填 `whenReady: true` 可等待当次已启动的 CarPlay 连接最多 5 秒。若激活主题时 CarPlay 尚未启动，使用主题按键触发操作。绘制函数仅提供 `ctx.carplayExpand`。

主题可显示 `queued`（本机排队）、`sent`（本机写入完成）、`response`（收到对应的 RTSP 应答）、`noResponse`（5 秒内未见匹配应答）或 `disconnected`。文件日志按 `CSeq` 记录命令和应答的 RTSP 状态及已知数值字段。请在仪表上确认地图实际变化。应用可能收到动作但不呈现相应变化。

## 主题源

在「副屏 → 主题源」点右上角「＋」，在底部抽屉填写主题商店的 HTTPS JSON 地址。下拉列表可以重新读取索引。清空地址并保存即可移除主题源。索引支持顶层数组，或包含 `themes` 数组的对象：

```json
{
  "themes": [
    {
      "id": "example.navigation",
      "name": "导航仪表",
      "version": "1.2.0",
      "minAppBuild": 128,
      "url": "packages/navigation-1.2.0.dctheme",
      "description": "带速度与转向提示"
    }
  ]
}
```

下载地址可以使用 HTTPS 绝对地址，也可相对索引文件。索引的 `id` 和 `version` 须分别与包内的 `identifier` 和 `themeVersion` 一致。`description` 可省略。推荐版本号使用递增数字段。再次保存主题源地址可刷新索引。

`minAppBuild` 是可选的正整数，对应 App 的 `CFBundleVersion`。主题依赖新绘图或数据接口时，请将支持这些接口的第一个构建号同时填入索引和包内的 `manifest.json`。商店在下载前显示「需更新 App」，文件和 URL 导入则根据包内声明检查。省略时表示作者未声明最低构建号。

## 切换编排

在「切换编排」用右上角「＋」多选已安装主题，拖动右侧手柄可排序。长按主题可以设置或取消默认，也可从编排移除。移除编排项会保留安装包。CarPlay 固定在首位，列表只显示追加的主题。

仪表连通后从默认源投屏。未设置默认主题时使用 CarPlay。快捷指令中的「切换副屏」从当前投屏源前进一项，最后一项之后回到 CarPlay。该操作只切换仪表的视频源。
