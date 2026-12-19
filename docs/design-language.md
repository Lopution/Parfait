# Parfait 设计语言

> 让作品做主角：界面安静，回应及时，浏览始终连贯。

这份文档讲 Parfait 的界面往哪个方向走、为什么这样取舍。新页面、视觉或交互改动，以及评审别人的设计建议，都先对照这里。

具体怎么做、怎么验，写在 [`.trellis/spec/frontend/`](../.trellis/spec/frontend/index.md) 的逐条规则里，大多带测试。两者分工：本文定方向，规则管落地。下文每条原则后面列出对应的规则编号。

## 速记

1. 作品是主角，界面只做底座。
2. 一眼看出最重要的东西：先用颜色和字重分层，再用字号。
3. 从列表到详情再到大图，来回不断开、不丢位置。
4. 加载、进度、失败、排队，用户随时知道发生了什么、能做什么。
5. 每次操作立刻有回应，动画随时能被打断。
6. 弹一下、振一下，只留给用户刚改变的状态。
7. 一个区域只有一个最强的操作，同一个动作只出现一次。
8. 选择控件按场景选，禁用原始 Material 分段按钮，仅 2～4 项紧凑设置可用无描边 `ParfaitSegmented`。
9. 四种语言、大字号、读屏和鼠标下都能顺畅使用。
10. 跟随系统的字体、颜色和返回方式，不另起一套。

## 一、定位

Parfait 是天天用的看图工具，不是展示型应用。用户一天在信息流、详情和大图之间来回几百次，所以每个设计都按"第一百次用时还舒不舒服"来衡量，而不是第一眼够不够惊艳。

三个关键词：

- **安静**：界面让位给作品，不抢注意力，也不打扰：没有广告和统计，提示短暂停留。
- **及时**：每次操作立刻有回应，加载和动画不挡路。
- **连贯**：从列表到详情再到大图，是同一段连续的动作，来回不断开、不丢位置。

## 二、核心原则

### 1. 作品是主角

- 作品图不变形，不裁成异形，缩略图与封面采用无边框纯圆角裁切，不加灰框或阴影。压在作品主体上的图标按钮只用带描边的图标加一层柔光，不加圆盘底或渐变遮罩；仅个人主页背景横幅展开期间，顶栏返回与菜单按钮使用悬浮中性/液态玻璃圆胶囊（`ProfileHeaderDelegate` 在 `overArtwork` 为真时以 `floating: true` 保持高对比可读性，收起至工具栏后自动还原为无底色图标）。页码、「收起」这类胶囊和角标统一用同一种半透明深色底，不靠颜色区分含义。只有必须压在图上的文字（如热门标签名）才在底部加一层渐变托住文字。
- 画布、容器与结构边框（`neutralHairline`）保持纯中性（零偏色），避免大面积染色底干扰画作色彩。强调色（默认圣园未花樱粉）收束在约 10% 预算内，只给主操作、选中状态、指示器和聚焦描边，不做装饰。危险色只用于删除一类的破坏性操作和错误状态，不拿来"提醒注意"。
- 设置首页与「我的」入口图标保持 22dp 单色线性图标，不加彩色圆盘底；选中态切到对应的实心图标，库入口行尾展示实时数量。
- 层次先靠中性表面色阶和留白。阴影只表示两件事：内容滚到了栏的下面，或者有一层东西浮在页面上方（详情页的胶囊，菜单、对话框、底部面板和提示）。阴影保持克制中性，不做装饰。
- 框回应作品：作品周围的空白（短图上方的色带、宽屏详情的舞台）可以铺一层作品自己的色调。这层色调经过模糊，明度锁定到页面，只留一部分颜色，从不压在作品上。没有背景图的个人主页用头像的色调，欢迎页和登录页用应用图标的色调，不拿 pixiv 作品当装饰。
- 表现力（形状变化、颜色强调、弹性）放在控件和状态上，不放在作品缩略图上。
- 列表里的卡片没有入场动画，只有图片第一次加载时淡入。

落地：THEME-07、THEME-14、THEME-15、THEME-19、THEME-20、TRANS-11、MOTION-07、SET-08（[theme](../.trellis/spec/frontend/theme.md)、[transitions](../.trellis/spec/frontend/transitions.md)、[motion](../.trellis/spec/frontend/motion.md)、[settings](../.trellis/spec/frontend/settings.md)）

### 2. 层级清楚，一眼看出最重要的

- 先用颜色和字重区分主次，再动字号。文字颜色分三档：主要内容用 `textPrimary`，次要信息（日期、计数、作者）用 `textSecondary`，彩色底上用与底色配套的 `onAccent` / `onDanger` 颜色，不用灰字。字重一般两档就够。
- 字号只用主题的字阶。说明文字（小号）尽量少用，拿不准时用正文。相邻两级标题拉开差距，不要只差一点。
- 分组先靠间距：关系越近，间距越小；同一组内的间距明显小于组与组之间。其次靠底色（独立的卡片）。分隔线是最后的手段，设置和"我的"页面不用分隔线。
- 一个页面一个水平边距，所有文字、行和卡片对齐到同一条边。

落地：THEME-06、THEME-11、THEME-12、SET-01、LAYOUT-14、DETAIL-15（[theme](../.trellis/spec/frontend/theme.md)、[settings](../.trellis/spec/frontend/settings.md)、[layout](../.trellis/spec/frontend/layout.md)、[artwork-detail](../.trellis/spec/frontend/artwork-detail.md)）

### 3. 浏览不断开

- 卡片 → 详情 → 大图用共享元素飞行。飞行时下层页面保持静止，而且可以操作；返回时图片飞回原来的卡片，卡片已经不在屏幕上时就不飞。
- 打开作品从不等图片：详情页第一帧直接用卡片已有的数据和预览图。换更高画质时保留旧画面，直到新图准备好，中间不闪白。
- 从列表进入详情后，可以按原列表顺序左右切换作品。
- 返回时保留滚动位置和各标签页的页面栈；旋转、折叠、拖动窗口大小都不丢当前页面。

落地：TRANS-08、TRANS-09、TRANS-15、TRANS-18、NAV-21（[transitions](../.trellis/spec/frontend/transitions.md)、[navigation](../.trellis/spec/frontend/navigation.md)）

### 4. 状态看得见

- 用户随时知道正在发生什么：第一次加载显示和真实布局同形的骨架屏；下载显示进度和结果；离线时的收藏、关注先排队，联网后自动补发。
- 失败时说清楚哪里没成功、知道原因就附上原因，并给出下一步（重试、去设置）。网络恢复后，因断网失败的内容自动重试一次。
- 空状态只给能起作用的动作：内容本来就没有时，不放"刷新"。
- 当前生效的条件直接显示出来，不让用户回忆：设置行末尾显示当前值，搜索的筛选条件显示为标签。

落地：FEED-01、FEED-02、FEED-03、FEED-14、DETAIL-08、DETAIL-10、SET-02（[feeds](../.trellis/spec/frontend/feeds.md)、[artwork-detail](../.trellis/spec/frontend/artwork-detail.md)、[settings](../.trellis/spec/frontend/settings.md)）

### 5. 回应及时，动画不挡路

- 每个可点的元素都有按压反馈，而且只有一种：形状合适的用状态层高亮（或涟漪），卡片和胶囊用轻微缩小。
- 动画要说明空间关系（从哪来、到哪去），不为好看而动。时长按"动的是什么"来定（小元素淡变、栏的显隐、表面位移、共享元素……），不按"快一点慢一点"来定；淡变一类的效果短于位移。高频操作不额外加动画。
- 手势随时能接管动画：返回手势可以中途拖动，松手后从手指的位置继续完成，不会先跳回原处。用户不需要等动画播完才能做下一件事。
- 刷新和加载更多时保留已有列表，不清空重来。
- 提示条短暂停留后自动消失，新的提示替换旧的，切换页面不会把提示弄丢。

落地：MOTION-01、MOTION-06、TRANS-02、TRANS-06、FEED-14、FB-05（[motion](../.trellis/spec/frontend/motion.md)、[transitions](../.trellis/spec/frontend/transitions.md)、[feeds](../.trellis/spec/frontend/feeds.md)、[feedback](../.trellis/spec/frontend/feedback.md)）

### 6. 弹性只留给用户刚做的事

- 只有用户刚切换的状态（收藏、关注等）才弹一下。按压、展开、尺寸变化用几乎不回弹的标准弹簧；刷新和首次显示不弹。
- 触感同理：只确认用户自己造成的状态变化。切换标签、打开页面、返回、滚到边缘、后台任务完成都不振动。不开振动时，视觉反馈也是完整的。

落地：MOTION-03、FB-09、FB-10（[motion](../.trellis/spec/frontend/motion.md)、[feedback](../.trellis/spec/frontend/feedback.md)）

### 7. 一处只有一个最强操作，同一动作只出现一次

- 按钮按重要性分三级：主操作用实心按钮，一个区域最多一个；次要操作用色调按钮或描边按钮；不常用的用文字按钮或放进菜单。按钮的颜色表达重要性，不表达"好坏"。
- 窄屏单列作品详情底部的居中胶囊只放下载和收藏；宽屏双栏与桌面右侧常驻详情栏则将该操作栏固定在作者栏下方（含收藏数、下载、分享与 ⋮），评论从页面里的评论预览进入；其余次级动作放进 ⋮ 菜单，并带文字标签。
- 菜单不重复屏幕上已有的操作。长按只是捷径，不应该是某个功能唯一的入口。
- 可以撤销的操作立刻执行，并给出撤销；只有不可逆的操作（删除文件、清空历史、取消下载）才先确认。取消收藏不给撤销：再点一次心形就是撤销。

落地：THEME-07、THEME-13、DETAIL-09、FB-03、FB-06（[theme](../.trellis/spec/frontend/theme.md)、[artwork-detail](../.trellis/spec/frontend/artwork-detail.md)、[feedback](../.trellis/spec/frontend/feedback.md)）

### 8. 选择控件按场景选，禁用原始 Material 分段按钮

| 场景 | 控件 |
|---|---|
| 平级的几个视图 | 标签页（`ParfaitTabBar`） |
| 有 2～4 个值的设置 | 菜单行（行尾显示当前值）或紧凑无描边 `ParfaitSegmented` 胶囊选择 |
| 值更多的设置 | 选项列表，选中项打勾 |
| 开或关 | 开关（`ParfaitSwitch`） |
| 几个不同的动作 | 每个动作一个按钮 |
| 列表筛选、桌面画廊密度与详情模式 | "当前值 ▾"加菜单 |

原始带描边的 Material `SegmentedButton` 与以分段按钮替代页级标签的做法已全面禁止；仅在 2～4 项紧凑内联设置选择（如主题色彩风格）中允许使用无描边 `ParfaitSegmented`。

落地：NAV-17、SET-02（[navigation](../.trellis/spec/frontend/navigation.md)、[settings](../.trellis/spec/frontend/settings.md)）

### 9. 每个人都能顺畅使用

- 四种界面语言、320dp 宽、1.3 倍字号下，界面文字不截断、不裁切、不缩到 0.8 倍以下。布局放不下时依次换行、滚动、共用缩放、缩短译文，不为某一种语言单独打补丁。
- 触控目标至少 48dp，看得见的形状不必跟着放大。只有图标的按钮都有文字说明；菜单项和不常见的操作要带文字，不只放一个图标。
- 选中、成功、失败都不只靠颜色表达，同时有图标或文字。正文在每一级表面上的对比度不低于 4.5:1。
- 读屏把一张作品卡片当成一个对象来读。长期开着无障碍服务时的流畅度，也算性能基线的一部分。
- 开启"减少动态效果"后，状态照样到位，只是不飞、不弹。
- 有鼠标时，能长按的地方都能右键，卡片有悬停反馈，列表显示滚动条。

落地：LAYOUT-01、LAYOUT-02、LAYOUT-13、THEME-06、THEME-08、THEME-17、MOTION-02、MOTION-06、MOTION-10、MOTION-13、PAGE-18（[layout](../.trellis/spec/frontend/layout.md)、[theme](../.trellis/spec/frontend/theme.md)、[motion](../.trellis/spec/frontend/motion.md)、[pages](../.trellis/spec/frontend/pages.md)）

### 10. 跟随系统，不另起一套

- 文字用系统字体，不内置字体。"跟随系统颜色"只替换强调色；中性色和表面层级保持 Parfait 自己的，保证每一层上的文字对比度。类别色也固定不变，否则系统取色会和同色相的类别撞色。
- 普通页面转场按平台保持克制：移动端滑动（Cupertino），桌面端轻量淡入微移，不手写花哨转场。带共享元素的页面例外，用固定的淡入淡出配合图片飞行。
- 触感按"角色"调用（选择、开、关、成功、错误……），具体效果在 Android 端统一映射。各家 ROM 用标准接口加能力探测来适配，不针对某个品牌写特例。

落地：THEME-02、THEME-05、TRANS-01、FB-11（[theme](../.trellis/spec/frontend/theme.md)、[transitions](../.trellis/spec/frontend/transitions.md)、[feedback](../.trellis/spec/frontend/feedback.md)）

## 三、设计依据

- **Parfait 自主非 Material UI 基座（`lib/app/ui/`）**：全部组件、表面层级（`SurfaceScope`）、色板引擎（`ParfaitColorEngine`）、排版（`ParfaitTypography`）、弹层与动效均自研并归口于 `lib/app/ui/`；彻底移除 `forui`、`smooth_sheets`、`uses-material-design` 与 `MaterialIcons-Regular.otf`，`package:material_ui` 导入严格锁死在 5 个终端宿主/文本输入文件（`lib/features/` 与 `lib/core/` 零导入）。
- **Android / Apple / 桌面平台规范**：预测性返回、触感反馈原则、大屏自适应双栏与桌面原生窗体（Windows/macOS/Linux）、无障碍。
- **其它优秀客户端与应用**只作对照：学习其解决问题的交互范式与层级节奏，再用 Parfait 自己的令牌、配色和超椭圆形状做洁净室原创实现，不照搬外观。
- **不参考国产定制 ROM 的设计风格。** 兼容是另一回事：触感、动效与刷新率要在各家 ROM 上按设备原生最高刷新率顺滑表现。

### M3 Expressive 用到什么程度

Google 的研究发现，有表现力的设计能让人更快找到关键元素；但打破熟悉的交互方式（比如去掉操作的文字标签、把列表改成散排）会让可用性下降，也有相当一部分人更喜欢平静的版本。Parfait 因此默认安静，表现力只用在三处：

- 主操作：更大、更醒目、更靠近拇指；
- 用户刚改变的状态：收藏、关注时弹一下，选中的控件换成强调色的容器底色；
- 需要被找到的入口：当前所在的位置、生效的筛选。

作品缩略图、列表结构、返回方式这些熟悉的东西不改。

## 四、已定案的方案

以下方案已经试过或讨论过，结论如下。要重新提出，需要给出新的理由，并由维护者决定。

| 方案 | 结论 |
|---|---|
| 详情页改成 M3 浮动工具栏加独立的收藏 FAB | 试过后否决，保留居中胶囊 |
| 原始 Material 描边分段按钮 | 全应用禁用（仅 2～4 项紧凑设置允许无描边 `ParfaitSegmented`） |
| 底栏换成 Material 粉色图标胶囊的原生 `NavigationBar` | 否决；移动端统一为悬浮/贴底中性胶囊栏（默认 `none` 不透明零 `BackdropFilterLayer`，显式开启 `standard`/`ultra` 时启用 `BackdropGroup` 批处理的 GPU 级 `LiquidGlassSurface`）配全格滑动透镜与完整弹性触摸物理，不给图标套粉色块 |
| 惯性滚动改成很快停下的原生手感 | 保留现在的长尾回弹 |
| 共享轴、缩放、fade-through 页面转场 | 移除，移动端用滑动、桌面端用轻量淡入微移 |
| 作品上的控件加圆盘底或渐变遮罩 | 否决，会遮挡作品主体（仅个人主页展开态背景横幅上的顶栏返回与菜单按钮例外，使用悬浮中性/液态玻璃圆胶囊以保证任意明亮横幅下的导航可读性，收起至工具栏后自动还原） |
| 关注按钮从实心粉色改成色调按钮 | 不改，各处保持实心粉色 |
| 普通导航点击、滚动边缘、后台事件的振动 | 不做（仅底栏透镜横向搓滑跨格时触发一次轻量刻度反馈） |

## 五、视觉基础

这里只讲用途，具体数值以代码为准。

- **颜色与主题工作室**（`lib/app/ui/tokens/parfait_color_engine.dart`、`lib/features/settings/pages/theme_settings_page.dart`）：6 组精选强调色（默认重新标定的未花樱粉）+ 自定义取色器（网格/光谱/HSV + `#HEX` + 深浅色对比预览）+ 跟随系统颜色，配合 4 种色彩风格（`vivid` 纯中性零偏色基底、`tinted` 严格限制 `HCT C <= 8`、`soft`、`monochrome`）与可选深色纯黑 OLED 基底，全部经求解器强制满足 WCAG AA 对比度，并在主题页顶部提供 9:17 实时交互手机预览（画廊/设置双态实时切换）。设置与「我的」入口图标统一为单色线性图标（`SET-08`），不再使用彩色圆盘底。状态色画在图标上，不画在文字上；提示条用反色表面。
- **文字**：一套自主字阶（`ParfaitTypography`），用主题文字角色，不在局部另定字号，不内置字体。
- **间距与圆角**（`ParfaitSpacing`、`ParfaitShape`）：采用 Scheme A 统一令牌，不手填数值；核心卡片、悬浮底板、弹窗、菜单与作品缩略图统一采用硬件 `ClipRSuperellipse` / `RoundedSuperellipseBorder` 连续超椭圆。列表、卡片和设置页的水平边距 16dp，作品网格 8dp。
- **层次与玻璃**：浅色设置页与「我的」页采用柔和中性灰纸面托起无边框纯白超椭圆卡片；深色与一般页面靠拉开的四级中性表面色阶与 `1dp` `neutralHairline` 区分，深色弹层自动 `+1` 提阶（`SurfaceScope(elevated: true)`），桌面侧栏与主画布保持克制的色调分离。高交互表单类 `ParfaitSheet` 贴底停靠，不留底部悬浮缝隙；紧凑两段式面板保留悬浮岛到贴底停靠的形态过渡。移动端底部栏、个人主页展开态悬浮胶囊（`floating: true`）与详情页居中操作胶囊默认采用不透明中性浮层（零 `BackdropFilterLayer`）；用户显式开启「玻璃效果」后仅对 `<= 12%` 视口面积悬浮胶囊启用 `LiquidGlassSurface`（`standard` 为柔和模糊，`ultra` 使用 `shaders/liquid_glass.frag` 实现连续超椭圆凸透镜折射与仅限边缘斜面的微弱 RGB 色散，并以更高的核心磨砂保障文字锐利；滚动与动效期间保持背景滤镜连续渲染、不卸载 `BackdropFilterLayer`，以 `BackdropGroup` 批处理 `<= 3` 个离屏层、零每帧 `toImageSync`、零 `ShaderMaskLayer`，紧跟设备原生最高刷新率；无障碍减弱动效时降级为静态 `standard` 磨砂而非纯不透明，覆盖路由与离屏快照期间自动抑制，Hero 飞行避开孤立 `BackdropFilterLayer` 抓拍以杜绝黑边）。作品卡片与缩略图不加阴影、不加静态描边，保持纯净圆角裁切。
- **图标**：全部图标统一由 `assets/icon.ttf`（`AppIcons` / `UiIcons`）承载，操作和目的地用线性图标，实心图标只表示状态（已开启、已加入），一个图形只对应一个含义。
- **动效与交互控件**（`lib/app/motion/motion_tokens.dart`、`lib/app/ui/`）：时长令牌按"动的是什么"命名；弹簧分两类，位移类管位置和大小，效果类管透明度和颜色，不能混用。高初速弹簧路由转场（Android/iOS 对等画布跟手侧滑返回与静态虚化长按菜单）、两段悬浮→吸顶 `ParfaitSheet`、液滴展开 `ParfaitMenu`、弹性拉长 `ParfaitSwitch`、断点轨道 `ParfaitSlider`、连续几何变形 `ParfaitSpinner`，以及单树双通道 `DockLensComposite` 滑动透镜。
- **桌面端与大屏布局**（`lib/app/ui/chrome/parfait_desktop_shell.dart`、`lib/app/layout/`）：五端顶栏统一使用纯净画布基底；600dp 起触控平板将底栏换成可折叠侧栏（在「我的」和「设置」自动收起），PC 桌面端由统一的 `ParfaitDesktopSidebarSurface` 承载常驻 204dp 侧栏、顶部命令栏与各平台原生窗口控制（Windows 自定义非客户区与 Snap、macOS 11+ `.unified` 工具栏红绿灯与优雅退出、Linux 原生标题栏），宽屏「我」与「设置」共享左目录右详情无边框双栏工作区。横向空间足够时详情页分成图片和信息两栏，桌面端还可在弹窗舞台与右侧常驻完整详情分栏之间切换；大窗阅读页子页遵循正文栏宽并与顶栏操作对齐。无标题居中引导/登录表单在桌面端将返回按钮锚定于窗口左上角，有标题阅读页则保持与正文栏对齐。作品瀑布流按可用宽度自动加列；小说、用户等卡片列表每 400dp 一列，最多三列；纯文字列表限制最大宽度。

## 六、文案

- **说结果，给下一步。** 失败写"哪件事没成功"，知道原因就附上原因，能做什么就给按钮（重试、去设置）。确认框写后果："将删除……，之后需要……"。
- **按钮用动词**，说清会发生什么：「移除」「重试」「放弃修改」，不用「确定」「是」。
- **用用户的词，不用实现的词。** 界面上说「下载这位作者的作品」，不说「枚举」；技术名词只留在网络、开发者这类高级设置里，并配一句解释。
- **一个概念一个词**，和图标一一对应：「收藏」是 pixiv 收藏（心形），「稍后再看」是本地书签，「屏蔽」「追更」各自固定。
- **写短。** 一行能说完不写两行；对一行设置的补充放在副标题，对整组的补充放在分组脚注。
- **格式跟随语言。** 中文用全角标点，中文和英文、数字之间加空格；日期和数字按地区格式显示。

落地：LAYOUT-03、LAYOUT-06、SET-01、THEME-16（[layout](../.trellis/spec/frontend/layout.md)、[settings](../.trellis/spec/frontend/settings.md)、[theme](../.trellis/spec/frontend/theme.md)）

## 七、页面配方

新页面先从最接近的配方开始，组件都已经有了。

- **信息流页**：顶栏（需要分类时加标签页）→ 作品瀑布流，下拉刷新。第一次加载用骨架屏，空、失败、到底用统一的状态视图。底栏随用户自己的滚动隐藏。
- **作品详情**：作品图（共享元素的落点）→ 系列 → 作品信息（标题、日期等事实行、统计、作者整行、简介、标签）→ 评论预览 → 作者的其他作品 → 相关作品。下方各分区滚到时才加载，用同一种分区标题。窄屏底部是居中胶囊、顶栏只有 ⋮；横屏双栏与桌面常驻详情栏则将收藏、下载与 ⋮ 固定在作者栏下方的内联操作行。
- **管理列表**（历史、屏蔽、下载任务等）：每组一张表面上的行。顶栏的「管理」文字按钮进入多选，多选栏标题只显示数量；桌面端宽屏画廊的多选栏置顶展示。删除先播退出动画再提交，可撤销的给撤销。
- **设置页**：同一分组放进一张统一的 `SettingsGroup` 卡片，行间以 1dp 细发丝线分隔，不用原生 `Divider`。值的数量决定用哪种行（见原则 8）。每个设置只出现在一个页面，并且能被设置搜索找到；宽屏下由左目录右详情双栏工作区统一承载个人面板与深链设置页。移动端设置页底部悬浮搜索栏下方垫一层纸面渐变遮罩（paper-fade scrim），避免正文硬切穿过搜索栏底缘。
- **表单**：字段和保存按钮放在同一张卡片里，保存在卡片末尾。字段用统一的描边样式和外部静态顶置标签（`ParfaitTextField`，不使用浮动标签）。
- **弹层**：菜单、对话框、底部面板和提示条都走统一入口：点外面关闭，返回先关弹层。

落地：FEED-01、FEED-14、NAV-09、DETAIL-06、DETAIL-15、DETAIL-16、PAGE-11、PAGE-14、LAYOUT-05、MOTION-08、SET-01、SET-05、SET-06、SET-09、THEME-13、FB-01、FB-02、FB-04（[feeds](../.trellis/spec/frontend/feeds.md)、[artwork-detail](../.trellis/spec/frontend/artwork-detail.md)、[pages](../.trellis/spec/frontend/pages.md)、[settings](../.trellis/spec/frontend/settings.md)、[feedback](../.trellis/spec/frontend/feedback.md)）

## 八、检查清单

新页面或界面改动，提交前过一遍：

1. 作品是不是视觉中心？强调色是否只用在主操作、选中状态和指示器上？
2. 眯起眼看，最重要的东西是不是最先跳出来？分组是不是一眼就能看出？
3. 这个区域最强的操作是哪一个？有没有同一个动作出现两次，或者只能靠长按才能用的功能？
4. 加载、失败、离线、为空时，用户知道发生了什么、接下来能做什么吗？
5. 打开、返回、旋转之后，用户还在原来的位置吗？
6. 每个可点的元素是否有且只有一种按压反馈？触控目标够 48dp 吗？
7. 动画能被手势打断吗？开启减少动态效果后，状态还在吗？
8. 四种语言、320dp 宽、1.3 倍字号下，文字完整吗？读屏怎么读这一页？
9. 浅色、深色和"跟随系统颜色"下，对比度都够吗？
10. 平板、横屏和鼠标下怎么排、怎么操作？
11. 振动是否只在用户造成状态变化时出现？
12. 按钮是动词吗？失败提示给出下一步了吗？

## 九、维护方式

- 原则和"已定案的方案"由维护者决定；想改，先在 issue 或 PR 里说明理由。
- 细则写在 `.trellis/spec/frontend/`，每条尽量带测试。新增的细则应该能对应到本文的某条原则；对应不上，说明要么原则缺了一条，要么这条细则多余。
- 本文只写方向和取舍，不写具体数值，也不记录历史，历史看 git。

## 延伸阅读

- [Material 3](https://m3.material.io/) 官方规范，以及 Google 的研究文章 [Expressive Design: Google's UX Research](https://design.google/library/expressive-material-design-google-research)
- [Android 设计指南](https://developer.android.com/design)
- pixiv 官方设计系统 [Charcoal](https://github.com/pixiv/charcoal)（Android 版 [charcoal-android](https://github.com/pixiv/charcoal-android)）：同样把作品放在第一位，可以对照它的信息层级和间距用法
- [Nielsen Norman Group 的十条可用性原则](https://www.nngroup.com/articles/ten-usability-heuristics/)：评审交互时的通用清单
