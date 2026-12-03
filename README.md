# XianyuPad

适用于 **iOS / iPadOS 15.0 及以上**（支持 iPad 分屏/台前调度自由窗口、横竖屏与 iPhone 通用设备）的闲鱼客户端（`Runner` v7.29.30）运行时插件与本地重打包工具链。通过注入轻量动态库 `libXianyuPad.dylib`（`-miphoneos-version-min=15.0`）与修改 `Info.plist`，在保持原版功能完整的同时实现大屏多列适配、私信宽屏分栏、首页双指捏合调列、广告去重与「我的」居中卡片流优化。

> **免责声明**：本仓库**仅包含自研源码与构建脚本**，不包含任何第三方应用安装包（`.ipa`）或商业资源。请仅用于学习与个人设备自用研究，并自行提供合规获取的未加密原版 `.ipa`。

---

## 系统与设备支持

- **最低系统版本**：`iOS / iPadOS 15.0`（支持 iOS 15 / 16 / 17 / 18+）
  - **iOS 15–16**：为 `FMRootViewController` 与 `FMSplitHostViewController` 提供 `overrideTraitCollectionForChildViewController:` / `traitCollection` 运行时回退，避免调用仅 iOS 16+/17+/26+ 才提供的几何与自适应 TabBar API。
  - **iOS 17–18+**：使用 `UITraitOverrides` 与完整 `UIWindowScene` 几何变更同步，同时屏蔽高版本 SDK 引入的私有系统特征接口防止旧系统闪退。
- **设备形态**：
  - **iPad**：解锁通用设备家族、全四向旋转、iPadOS 15 分屏/侧拉及 iPadOS 16+ 台前调度自由调节、宽屏私信双栏与「我的」760pt 居中卡片流；
  - **iPhone**：自动按设备类型隔离 iPad 专属分栏/屏幕/自适应配置覆写，修正 DinamicX 卡片 `AP/NP` 比例换算以保留原汁原味的单手双列布局，同时可用广告屏蔽、「我的」精简与首页双指调列（1–3 列，与 iPad 独立记忆）。

---

## 核心特性

### 1. 台前调度与窗口自适应
- **`Info.plist` 解锁**：启用通用设备支持（`UIDeviceFamily = [1, 2]`）、取消全屏锁定（`UIRequiresFullScreen = 0`）并支持 iPad 四向旋转。
- **动态窗口度量劫持**：在主线程安全缓存当前前景 `UIWindowScene` / `UIWindow` 尺寸，统一覆盖 `UIScreen.bounds`、`FMSceneDelegate`、`TBIPadConfig`、`TBIPadAdaptiveConfig`、`FMDXIPadInterfaceIMP`、`AliUIAdaptiveConfig`、`TBDGlobalConfig` 与 `DXGlobalConfig`，确保任意拖放台前调度窗口大小都能实时重排。

### 2. 首页瀑布流 & 双指捏合调节列数
- **自适应基础列数**：`< 540pt` 为 2 列，`540–900pt` 为 3 列，`>= 900pt` 为 4 列，覆盖首页与搜索多套瀑布流布局（`FMHomeTabPageLayout`、`DXWaterfallCollectionViewLayout`、`NCWaterfallFlowLayout`、`XSearchWaterfallLayout`、`FY26HomeInnerPageViewAdapter`、`HomeTabPageLayoutConfig`）。
- **双指捏合缩放列数**：在首页瀑布流支持双指张开/捏合手势实时切换商品列数并弹出列数 HUD 提示（宽屏支持 `2–6` 列、窄屏支持 `1–3` 列，iPad 与 iPhone 各自独立持久化至 `NSUserDefaults`），自动清除 DinamicX / 组件缓存尺寸；iPhone 默认保持原版双列不干预。

### 3. 私信双栏比例与独立 Flutter 居中适配
- **消息分栏（Scheme A）**：当窗口宽度 `>= 860pt` 时启用双栏布局，左侧会话列表收敛在约 **28%**（`300–370pt`），右侧聊天详情占据主体（`>= 540pt`）；窗口缩小到 `< 860pt` 时自动退回单栏。
- **独立页面居中阅读**：针对独立弹出且不透明的 `FlutterViewController` 页面，在大屏下以 `600pt` 最大宽度居中呈现并自动补充细分隔线（处于双栏模式内时自动放开全宽）。

### 4. 广告拦截与首页空白卡片修复
- **全链路屏蔽**：覆盖开屏广告（`FMSplashModule`、`XAdSplashManager`、`FishSplashAd*`、`FTSplashAd`）、第三方聚合广告 SDK（穿山甲/GroMore、优量汇/GDT、快手、百度、BeiZi、讯飞）及 `FishAds` / `Munion` / 浮窗广告，并对 `FMPopLayerAdapter` 采用核心链路白名单策略（保留登录、支付、交易、聊天、发布等弹窗）。
- **零空白卡片根治**：在 `FMCollectionViewAdapter`、`FY26HomeInnerPageViewAdapter`、`FY26HomeCrowdPageViewAdapter`、`FMHomeDXCell` 与 `FMHomeAwesomeCardCell` 数据/尺寸层递归检测广告节点（`XPIsAdBeanWithDepth`），直接剔除广告数据源并归零遗留卡片高度，消除大屏瀑布流间隔几个商品出现空白坑位的问题。

### 5. 「我的」页面精简与 iPad 居中卡片流
- **按条目精准过滤**：作用域限定于 `XAccountView` / `XAccountViewController` 下的 `_TtC8IFMatrix15SPNNewContainer` Section `0`（不触碰详情页等复用容器）：
  - **完整保留**：顶部用户信息、官方客服、设置、快捷入口（我的收藏 / 历史浏览 / 我的关注 / 红包卡券）、我的交易（发闲置 / 我发布的 / 我卖出的 / 我买到的 / 我可卖的）及底部「猜你喜欢」瀑布流；
  - **干净移除**：`闲鱼回收`、5 图标推广功能条及 `MyCommunityView`（闲鱼币 / 神奇鱼塘 / 免费短剧 / 闲鱼游戏 / 公益宝贝 / 闲鱼圈子 / 现金签到 / 邀好友赚现金 / 闲鱼给物社），同时把含移除项的 Section `0` 行间距清零以消除残余空白。
- **760pt 居中卡片流**：在 `> 820pt` 的宽窗 iPad 环境下，联动过滤 `DinamicXEngine`（仅限 `bizType == @"xAccount"`）与 Section `0` 内边距，将顶部信息与「我的交易」居中收敛为最大 `760pt` 的 `16pt` 圆角卡片流（匹配浅灰/深色分组背景），下方「猜你喜欢」维持全宽多列瀑布流；小窗（`<= 820pt`）自动恢复紧凑自适应。

---

## 目录结构

```text
XianyuPad/
├── build_ipa.sh                 # 一键编译 dylib、注入 Mach-O 并重新打包 IPA
├── scripts/
│   └── patch_ipa.py             # 移除旧签名、注入 @rpath/libXianyuPad.dylib、更新 Info.plist 与 ad-hoc 签名
└── Tweak/
    ├── XianyuPadCommon.h        # 公共头文件、Swizzle 工具函数与共享声明
    ├── TweakMain.m              # Dylib 入口与延迟 Hook 安装（Application/DidFinishLaunching）
    ├── StageManagerLayout.m     # 台前调度窗口适配、瀑布流调列、双栏比例、我的居中卡片流与 DinamicXEngine 拦截
    └── AdBlocker.m              # 开屏/信息流去广告、「我的」按条目过滤与 PopLayer 过滤
```

---

## 本地构建方法

### 环境要求
- macOS（已安装 Xcode 或 Xcode Command Line Tools，提供 `xcrun --sdk iphoneos clang` 与 `codesign`）
- Python 3
- 自行准备已脱壳的原版闲鱼 `.ipa`（脚本默认文件名：`闲鱼 - 上闲鱼赚一笔_7.29.30.ipa`，适配 v7.29.30）

### 构建步骤
1. 将未加密的原版 `.ipa` 放到项目根目录，命名为 `闲鱼 - 上闲鱼赚一笔_7.29.30.ipa`（或按需调整 `build_ipa.sh` 中 `SRC_IPA` 路径）。
2. 执行构建脚本：
   ```bash
   bash build_ipa.sh
   ```
3. 构建完成后，可在 `dist/` 目录下找到重打包产物 `闲鱼_7.29.30_iPadOS台前调度_无广告.ipa`。
4. 使用 AltStore、SideStore、Sideloadly、TrollStore 等工具自签名并安装到 iPad。
