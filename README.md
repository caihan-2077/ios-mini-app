# ios-unsigned-ipa

三个 target，一套 XcodeGen 工程：

| scheme | 主屏名 | 内容 |
|---|---|---|
| `LittleApp` | 服务器状态探测 | WKWebView 内嵌状态页 |
| `Upscale` | 画质放大 | Swift 版 upscale.py（Accelerate） |
| `StatusProbe` | 服务器状态 | 原生单次查询：输入地址 → 握手 + status → 显示人数/版本/延迟 |
| `NeuralUpscale` | AI 超分 | ESRGAN(Core ML) + Anime4K Metal 双引擎，2/3/4×，液态玻璃 UI |

在 GitHub Actions 的 macOS runner 上构建**未签名 ipa**（不上架 App Store，随后用 Sideloadly / AltStore / 自有证书重签安装）。

## 结构

```
project.yml                      XcodeGen 工程描述（改名字、Bundle ID、部署目标都在这）
Sources/LittleApp.swift          App 入口
Sources/ContentView.swift        界面
Sources/Assets.xcassets          图标与主题色
.github/workflows/ios.yml        构建 → 打包 ipa → 上传 artifact
```

## 流水线做了什么

1. `actions/checkout` 拉代码
2. `brew install xcodegen` + `xcodegen generate` 生成 `LittleApp.xcodeproj`
3. `xcodebuild build`，带 `CODE_SIGNING_ALLOWED=NO`（完全不碰证书）
4. 把 `Release-iphoneos/LittleApp.app` 放进 `Payload/`，zip 成 `LittleApp-unsigned.ipa`
5. `actions/upload-artifact` 上传，14 天有效

## 改成自己的 App

- `project.yml` → `targets.LittleApp.info.properties.CFBundleDisplayName`：主屏名字
- `project.yml` → `PRODUCT_BUNDLE_IDENTIFIER`：改成你自己的，如 `com.yourname.tool`
- `project.yml` → `options.deploymentTarget.iOS`：最低系统版本
- 图标：替换 `Sources/Assets.xcassets/AppIcon.appiconset/icon-1024.png`（1024×1024，无透明通道）
- 新文件直接放进 `Sources/`，XcodeGen 会自动收进 target，不用改工程文件

## 下载产物

- 网页：仓库 → Actions → 选一次运行 → 底部 Artifacts
- 命令行：`gh run download -n LittleApp-unsigned-ipa`

## 拿到 ipa 之后

未签名 ipa 不能直接装进未越狱设备，需要重签：

- 免费 Apple ID：Sideloadly（Win/Mac）或 AltStore，7 天到期重签
- 付费开发者证书 `.p12` + `.mobileprovision`：签一次管一年，可在 Windows 上用 Sideloadly/爱思完成
