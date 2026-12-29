# OpenSign 0.3 · iPhone 本地签名工具

独立 SwiftUI 客户端，面向 iOS 17+。仅处理自己开发或获得授权的可信、未加密 IPA。无账户、后端或证书上传。当前为开发预览版。

## 构建与安装

在安装 Xcode 16 或更新版本的 Mac 解压源码，进入包含 project.yml 的目录。

```sh
brew install xcodegen
xcodegen generate
open OpenSign.xcodeproj
```

首次构建需联网解析 Swift Package 依赖。选择 OpenSign target → Signing & Capabilities，填写自己的唯一 Bundle Identifier 和 Team，选择已配对且启用开发者模式的 iPhone，按 ⌘R。项目文件由配置生成，重新生成前请把需要保留的设置写入 project.yml。

仓库含 GitHub Actions 工作流。推送至你自己的仓库后，Build 会测试核心并尝试生成未签名 IPA。未签名产物不能直接安装。请勿提交真实证书、描述文件或密码。

## 工作区与导航

- 项目保留原始 IPA、名称、标识、导出名与压缩选项。退出详情时自动保存配置，再次打开从原包生成临时副本。删除项目会删除原包副本，已签名输出独立保留。
- 项目与应用支持搜索、按时间或名称排序、多选删除。应用页展示本工具生成的 IPA，不枚举系统已安装应用。重签会创建独立项目。
- 文件页管理单独导入的本机资料，支持文件夹、分享、排序、隐藏文件和左滑删除。设置可切换强调色和启动页，指南针打开使用指南。
- 项目原包和导入文件可能进入系统备份。请避免导入敏感资料，导入前预留原包、解压副本和输出包的空间。

## 使用

1. 在“项目”中导入一个仅含单一主应用的 IPA，可编辑显示名称与 Bundle ID。本地化 InfoPlist.strings 可能覆盖名称。
2. 选择 P12、输入密码，导入对应的 .mobileprovision。建议使用明确匹配的 App ID，确保目标设备在授权范围内。
3. 保持前台，点击“签名并保存”。“应用”页点按查看导出信息，长按分享、重签或删除。更换证书时点“清除本次签名身份”。
4. 安装：在「应用」页点已签名应用，详情里点「安装到本机」。OpenSign 会在本机 8765 端口起 HTTP 服务托管 IPA 与 manifest.plist，并生成 itms-services 安装链接。
5. 也可以使用 Mac 验收导出的包，再通过 Xcode Devices and Simulators 安装到获授权的测试机。

### 安装的 HTTPS 限制（如实说明）

iOS 系统规则：itms-services 的 manifest 地址必须是 HTTPS 且证书可信，局域网 HTTP 地址会被系统拒绝，点安装大概率装不上，这不是签名的问题。本地 HTTP 服务能验证托管与链接生成；真正装通需要把自己的 HTTPS 域名反向代理到手机的 8765 端口（手机与代理在同一局域网），在安装页填入 `https://域名` 后再点安装。安装下载期间保持 OpenSign 在前台，服务停止下载就会断。

```sh
unzip signed.ipa -d verify
codesign --verify --deep --strict --verbose=2 verify/Payload/*.app
codesign -d --entitlements :- verify/Payload/*.app
security cms -D -i verify/Payload/*.app/embedded.mobileprovision
```

核对标识、权限、有效期和设备，确认应用能启动、访问预期资源。另测错误密码、过期文件、错误 ID、重置和重复导出。首次测试使用专用开发证书及最小示例应用。

## 数据与限制

- P12 和描述文件复制到受保护的临时目录。成功、退出项目或下次冷启动时尝试删除。失败后保留输入供重试，请及时退出项目。密码只用于当前会话。导出包包含描述文件，分享前请注意其设备信息。已签名文件保留在 Documents，可能进入系统备份。
- 检查描述文件内容、过期时间、标识、证书日期及证书列表。未验证 Apple 信任链、撤销状态和设备注册，无法保证安装成功。未对不可信压缩包和原生解析器完成安全审计。
- 只重打包 Payload，限制 4 GiB 和 8 万条目，不支持符号链接、扩展、多描述文件、Watch 应用、图标替换或长期保管证书。在线安装受 iOS 的 HTTPS 规则限制，见上。无 App Store 发布配置。
- Linux 上用 bash test.sh 测试 C++ 桥接、临时证书和 CMS。可设置 SAMPLE 为自有 arm64 Mach-O 测试文件绝对路径，额外测试写入签名。需要 g++、OpenSSL 3 开发包、zlib 和 Python 3。测试证书只用于本地测试。GitHub Actions 已通过首版 Xcode 构建，尚未真机验证。

## 开源

原创部分采用 MIT。第三方保留各自版权，许可文本随包附带。

- [zsign](https://github.com/zhlynn/zsign/tree/9299685bab7ef99827e06e5dfda93af747386590) MIT，Engine 为签名核心子集，关闭桌面 csreq 调用，增加证书日期、列表校验和资源释放。
- [ZIPFoundation 0.9.19](https://github.com/weichsel/ZIPFoundation) MIT。
- [OpenSSL 3.6.5000 Swift 包](https://github.com/krzyzanowskim/OpenSSL) 提供预编译框架，[OpenSSL 源码](https://github.com/openssl/openssl) 采用 Apache 2.0。

## 文件导入与匹配

参考 [FileImportFix 的说明](https://github.com/huami1314/FileImportFix) 独立实现 UIKit 复制式文件选择器，未集成插件。导入大包需预留临时副本空间。系统选择器返回后会尝试清理应用临时目录中的选择器副本。应用标识支持精确匹配、全局通配符和以 .* 结尾的前缀。修改标识仅作用于待签名副本。标识匹配不代表证书或权限已通过校验。

### Bundle ID 不匹配时

导入有效的签名材料后，如当前 Bundle ID 格式正确但与描述文件不匹配，可以点「强制签名」→「仍然签名」，保留当前标识尝试导出。确认仅对本次操作生效。仍会检查密码、证书有效期、证书归属和描述文件有效期。iOS 可能拒绝安装或启动。需要正常安装时，优先使用匹配的描述文件。
