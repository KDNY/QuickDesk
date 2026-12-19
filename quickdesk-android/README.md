# quickdesk_android

QuickDesk Android 客户端（Flutter）：主控（控制桌面端/其它设备）与被控（被桌面端控制）双向。
代码覆盖 M1（主控跑通）、M2（主控完善）、M3（被控镜像）、M4（被控输入），待真机联调。

技术方案见 [`docs/dev/Android客户端技术方案.md`](../docs/dev/Android客户端技术方案.md)。

## 目录结构

```
lib/
├── main.dart                    # 入口（WebRTC field trial 注入 + 主题/语言）
├── core/                        # 公共工具：app_settings（服务器配置）/ rand_id / geometry
├── api/
│   ├── signaling_http.dart      # REST 公共层（ws→http、鉴权头、请求模板、ICE 解析）
│   ├── signaling_api.dart       # 主控 REST（access-code:verify / ice-config）
│   └── host_api.dart            # 被控 REST（provision / heartbeat / signal-tokens / access-code）
├── protocol/                    # 纯 Dart 协议栈（与 WebClient/js 对齐，可独立单测）
│   ├── auth/                    #   SPAKE2（edwards25519 + 认证状态机，Alice/Bob 双角色）
│   ├── proto/                   #   wire（protobuf 原语）+ Chromium Remoting 消息编解码
│   ├── signaling/               #   Jingle XML builder/parser + WS 传输（{client_id,payload} 封装）
│   ├── peer/                    #   会话公共构件：串行队列 / candidate 缓冲 / PC 工厂
│   ├── client_session.dart      #   主控端会话状态机（flutter_webrtc）
│   ├── host_session.dart        #   被控端会话状态机（Jingle responder + SPAKE2 Bob，两次协商）
│   ├── datachannel_handler.dart #   event/control DataChannel（client/host 角色共用）
│   ├── file_transfer.dart       #   文件传输（file_transfer.proto，独立 DataChannel）
│   └── host_input.dart          #   被控端输入事件模型
├── account/                     # 账户会话与设备登记（account_hub 为全局唯一入口）、名称缓存、连接记录
├── controller/                  # UI：连接页/被控页/首页 + 触控/键码/剪贴板/统计/历史
│   ├── clients/                 #   远程支持：设备列表/收藏/记录 + 添加/编辑/删除
│   ├── wall/                    #   「设备」页：多设备只读预览
│   └── remote/                  #   远程桌面页（主页面/工具条/重连与空闲策略/统计/传输弹层/光标）
├── host/                        # 被控端桥接：屏幕采集 / 输入注入 / 凭据 / 总控
├── l10n/                        # 轻量中英 i18n
└── theme/                       # Fluent 风格主题
```

被控端原生（Kotlin，`android/app/src/main/kotlin/...`）：屏幕采集前台服务、无障碍输入注入、
Shizuku 增强档（AIDL UserService + `injectInputEvent` 反射）、USB→Android 键码映射。

## 开发环境

- Flutter SDK stable **3.44.0**（与 CI 一致；3.50 要求不同的 Gradle 工具链）
- **JDK 17**：GraalVM / JDK 21 与 AGP 的 jlink 变换不兼容，需 `flutter config --jdk-dir "<jdk17>"` 指定
- Android SDK：platform-tools + platforms;android-36 + build-tools;36.0.0（NDK 由 Gradle 自动安装）
- 已内置 `compileSdk 36` / `minSdk 24`（插件依赖与被控输入 API 要求）

常用命令（在本目录执行）：

```bash
flutter pub get
flutter analyze            # 静态分析
flutter test               # 协议层单元测试（SPAKE2 / protobuf / Jingle）
flutter build apk --debug  # 构建 APK（产物在 build/app/outputs/flutter-apk/）
```

官方信令服务器 API Key 可在构建时注入，未注入时默认为空：

```bash
flutter build apk --release --dart-define=QUICKDESK_API_KEY=your-secret-key
```

> 注意：本工程不要放在网络映射盘（SMB/UNC 路径）上构建，Gradle/ninja/Kotlin
> 增量编译均无法在网络盘上正常工作。请将仓库克隆/复制到本地磁盘再构建。

## 使用

首页底部四个页签：

- **远程支持**：登录后显示账户下的设备（与 Windows 端同一账户、同一设备登记），按商家分组，
  可搜索、连接、编辑名称、删除、收藏，并查看连接记录；「添加客户端」和「用设备 ID 连接」
  都需要对方的访问码。未登录时仍可用设备 ID + 访问码连接。
- **设备**：在线设备的只读预览（最多同时 4 个，10 分钟后自动停止），点按画面进入远程控制。
- **接受支持**：点「开启被控」，依次引导开启无障碍服务、授权屏幕采集，随后展示本机
  设备 ID + 访问码供其他端连入。输入默认走无障碍档；装并授权 Shizuku 后自动切增强档。

被控端画面静止时，Android 不再产生新帧；有人观看期间每秒重发最后一帧（`IdleFrames.kt`），
否则后加入的主控端会一直黑屏到画面变化。该文件用反射访问 flutter_webrtc 内部字段，升级插件后需复测。

远程会话：短时断网后自动重新验证访问码并重连（约 2 分钟内多次尝试）；对方设备主动结束、
访问码错误或设备已从账户移除时不重连。15 分钟无操作自动结束。

服务器地址与「API Key」在「账户」页的「服务器设置」里配置，默认 `wss://desk.dialpos.com`，
必须使用可信证书的 `wss://`；API Key 不对时 REST 校验返回 FORBIDDEN。

安全存储：账户令牌与本机访问码存于 Android Keystore 加密存储；离线显示用的设备名称缓存
不含访问码与在线状态，退出登录即删除；收藏不再向服务器提交访问码；应用数据不参与系统备份。

## 真机联调关注点（尚未验证）

- 被控端与 Qt 桌面端 / WebClient 的两次协商互通
- Android 14 MediaProjection 前台服务时序、锁屏终止投影
- Shizuku `injectInputEvent` 在不同 ROM/版本的兼容性
- 旋转后主控端坐标对齐

## 账户、设备与收藏

「账户」页：服务器设置、密码/SMS 登录、注册、会话恢复及绑定本机。修改服务器配置后需点「保存」；账户令牌
使用安全存储并按服务器配置隔离，不会转移到另一台服务器。

请配置 `wss://` / `https://`；Release 构建不允许明文服务器。账户登录不等于
绑定本机：需开启被控完成注册后，在账户页明确确认本机 ID、账户、服务器及归属转移。
Host 凭据按服务器/API key 隔离；旧无来源凭据不迁移，升级后首次开启被控会生成新 ID。
退出时本地账户缓存立即清空；网络不可达时会提示服务端撤销未确认。

三端设备/收藏排序规则及尚未对齐项见
[App 账户设备功能对齐](../docs/dev/App账户设备功能对齐.md) 和
[排序契约](../docs/dev/Device-list-ordering.md)。

连接尝试会按当前账户/服务器记录成功、失败及已连接时长；未登录不写云记录。
后端不支持幂等键，网络/5xx 的不确定提交不自动重试，离线或进程退出可能丢记录。
忘记密码沿用服务器 preset 配置的 WebClient 页面，确认地址后由外部浏览器打开。
