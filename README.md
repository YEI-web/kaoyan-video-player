# 视频播放器 · kaoyan-video-player

一个给「看长课 / 看网课」用的 Android 本地视频播放器，用 Flutter 写的。

最特别的一点：**手机上只放 zip 压缩包，不用解压就能直接播放**，不占双份空间。

## 功能

- **选择视频文件夹**：授权一次后记住路径，下次打开直接进入，随时可换
- **压缩包直接播放**：文件夹里的 `.zip` 会单独列出来，点进去就是「章节 → 课时」
  - 自带 zip 解析（支持 ZIP64、store / deflate），配合应用内的本地 HTTP 服务做 Range 读取
  - 视频不解压到磁盘，边读边播
- **课程目录**：按文件夹自然排序（第 2 讲不会排到第 10 讲后面），章节显示已学进度
- **播放控制**：0.5–3.0 倍速（音调不变）、上一讲 / 下一讲、目录跳转、拖动进度
- **手势**：单击显隐控制条，双击左边退 10 秒 / 右边进 30 秒，长按临时 3 倍速
- **断点续播**：每节课单独记位置，重新进来接着看；看到 90% 自动标记为已学完
- **外挂字幕**：同目录同名的 `.srt` / `.ass` / `.ssa` / `.vtt` 自动加载，兼容 GBK 编码，字号可调
- **书签**：一键记录时间点并写备注，复习时直接跳回去
- **后台听 / 锁屏**：切到「后台听」后只播声音，通知栏和锁屏都能控制（audio_service + just_audio）
- 屏幕常亮、横屏自适应、深色主题

## 安装

到 [Releases](https://github.com/YEI-web/kaoyan-video-player/releases) 下载最新的 APK 安装即可。

- 支持 Android 7.0（API 24）及以上
- 首次打开需要授予 **「所有文件访问权限」**，否则读不到视频文件夹
- APK 使用调试证书签名，仅供自行安装，不适合上架应用商店

## 压缩包怎么打包

视频本身就是压缩格式，再压几乎不会变小，所以推荐：

| 打包方式 | 播放体验 |
| --- | --- |
| **仅存储（不压缩）** 7-Zip / WinRAR 里选「存储」 | 和普通文件一样，拖动进度秒响应 |
| deflate（系统右键「压缩到 zip」） | 能播，但跳到还没读到的地方要现解压，会等几秒 |

不支持 rar / 7z：7z 的固实压缩没法随机读取，硬做体验会很差。

## 从源码编译

环境：Flutter 3.47+ / Dart 3.13+、JDK 17、Android SDK 36。

```bash
flutter pub get
flutter test          # zip 解析、自然排序等单元测试
flutter build apk --release
```

产物在 `build/app/outputs/flutter-apk/app-release.apk`。

几个踩过的坑，改环境时注意：

- **Gradle 下载**：`android/gradle/wrapper/gradle-wrapper.properties` 里的 `distributionUrl` 指向了腾讯镜像，如果 `services.gradle.org` 的证书链在你机器上能过，可以改回官方地址
- **跨盘符**：依赖缓存和工程不在同一个盘时，Kotlin 增量编译会报 `this and base files have different roots`，所以在 `android/gradle.properties` 里关了 `kotlin.incremental`
- **应用名**：改 `android/app/src/main/AndroidManifest.xml` 的 `android:label`
- **权限**：`MANAGE_EXTERNAL_STORAGE` 需要用户手动在系统设置里打开

## 代码结构

```
lib/
  main.dart           应用入口，启动本地服务与音频后台
  models.dart         数据模型（视频、章节、进度、书签）与自然排序
  scanner.dart        文件夹 / 压缩包扫描
  store.dart          进度、书签、设置的持久化
  player_page.dart    播放页（倍速、手势、字幕、书签、目录）
  audio_page.dart     后台听 / 锁屏播放页
  audio_handler.dart  audio_service + just_audio 的后台播放实现
  subtitle.dart       srt / ass / vtt 解析（含 GBK）
  zip_source.dart     只读 zip 解析与区间读取
  media_server.dart   本地 HTTP 服务，按 Range 把压缩包内容喂给播放器
```

## 已知限制

- 只有 Android 版
- 视频内核是 ExoPlayer：mp4 最稳，mkv / avi 能否播放取决于机型编解码支持
- 只支持 zip，不支持 rar / 7z
