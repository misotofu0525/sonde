import ProjectDescription

let developmentTeam = Environment.developmentTeam.getString(default: "")
let bundleId = Environment.bundleId.getString(default: "com.misotofu.sonde")
var projectBaseSettings: SettingsDictionary = [
    "CODE_SIGN_STYLE": "Automatic",
]
if !developmentTeam.isEmpty {
    projectBaseSettings["DEVELOPMENT_TEAM"] = .string(developmentTeam)
}

let project = Project(
    name: "Sonde",
    options: .options(
        automaticSchemesOptions: .disabled,
        defaultKnownRegions: ["zh-Hans", "en", "Base"],
        developmentRegion: "zh-Hans"
    ),
    packages: [
        .remote(url: "https://github.com/orlandos-nl/Citadel.git", requirement: .upToNextMinor(from: "0.12.1")),
        .remote(url: "https://github.com/migueldeicaza/SwiftTerm.git", requirement: .exact("1.20.0")),
    ],
    settings: .settings(
        base: projectBaseSettings
    ),
    targets: [
        .target(
            name: "Sonde",
            destinations: [.iPhone, .iPad],
            product: .app,
            bundleId: bundleId,
            deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(
                with: [
                    "CFBundleDisplayName": "Sonde",
                    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                    "ITSAppUsesNonExemptEncryption": false,
                    "NSPhotoLibraryUsageDescription": "Sonde 从相册选择图片并通过 SFTP 发送到你的远程开发机。",
                    "NSPhotoLibraryAddUsageDescription": "Sonde 保存你在终端预览中查看的远程图片到相册。",
                    "NSCameraUsageDescription": "Sonde 使用相机拍摄照片并通过 SFTP 发送到你的远程开发机。",
                    "NSLocalNetworkUsageDescription": "Sonde 需要通过局域网或 Tailscale 直连你的远程开发机。",
                    "NSAppTransportSecurity": [
                        "NSAllowsArbitraryLoads": true,
                    ],
                    "CFBundleURLTypes": [
                        [
                            "CFBundleTypeRole": "Editor",
                            "CFBundleURLName": .string(bundleId),
                            "CFBundleURLSchemes": ["sonde"],
                        ],
                    ],
                    "UILaunchScreen": [:],
                    "UISupportedInterfaceOrientations": [
                        "UIInterfaceOrientationPortrait",
                        "UIInterfaceOrientationLandscapeLeft",
                        "UIInterfaceOrientationLandscapeRight",
                    ],
                    "UISupportedInterfaceOrientations~ipad": [
                        "UIInterfaceOrientationPortrait",
                        "UIInterfaceOrientationPortraitUpsideDown",
                        "UIInterfaceOrientationLandscapeLeft",
                        "UIInterfaceOrientationLandscapeRight",
                    ],
                ]
            ),
            sources: ["Sonde/Sources/**"],
            resources: ["Sonde/Resources/**"],
            dependencies: [
                .package(product: "Citadel"),
                .package(product: "SwiftTerm"),
            ],
            settings: .settings(
                base: [
                    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
                    "CURRENT_PROJECT_VERSION": "21",
                    "MARKETING_VERSION": "0.1.0",
                    "SWIFT_VERSION": "6.0",
                    "TARGETED_DEVICE_FAMILY": "1,2",
                ]
            )
        ),
        .target(
            name: "SondeTests",
            destinations: [.iPhone, .iPad],
            product: .unitTests,
            bundleId: "\(bundleId).tests",
            deploymentTargets: .iOS("26.0"),
            infoPlist: .default,
            sources: ["Sonde/Tests/**"],
            dependencies: [.target(name: "Sonde")],
            settings: .settings(base: ["SWIFT_VERSION": "6.0"])
        ),
    ],
    schemes: [
        .scheme(
            name: "Sonde",
            shared: true,
            buildAction: .buildAction(targets: ["Sonde"]),
            testAction: .targets(["SondeTests"], options: .options(language: "zh-Hans", region: "CN")),
            runAction: .runAction(executable: .executable("Sonde"))
        ),
    ]
)
