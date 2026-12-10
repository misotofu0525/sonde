import ProjectDescription

let developmentTeam = Environment.developmentTeam.getString(default: "")
var projectBaseSettings: SettingsDictionary = [
    "CODE_SIGN_STYLE": "Automatic",
]
if !developmentTeam.isEmpty {
    projectBaseSettings["DEVELOPMENT_TEAM"] = .string(developmentTeam)
}

let project = Project(
    name: "Collie",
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
            name: "Collie",
            destinations: [.iPhone, .iPad],
            product: .app,
            bundleId: "com.misotofu.collie",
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
                            "CFBundleURLName": "com.misotofu.collie",
                            "CFBundleURLSchemes": ["collie", "sonde"],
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
            sources: ["Collie/Sources/**"],
            resources: ["Collie/Resources/**"],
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
            name: "CollieTests",
            destinations: [.iPhone, .iPad],
            product: .unitTests,
            bundleId: "com.misotofu.collie.tests",
            deploymentTargets: .iOS("26.0"),
            infoPlist: .default,
            sources: ["Collie/Tests/**"],
            dependencies: [.target(name: "Collie")],
            settings: .settings(base: ["SWIFT_VERSION": "6.0"])
        ),
    ],
    schemes: [
        .scheme(
            name: "Collie",
            shared: true,
            buildAction: .buildAction(targets: ["Collie"]),
            testAction: .targets(["CollieTests"], options: .options(language: "zh-Hans", region: "CN")),
            runAction: .runAction(executable: .executable("Collie"))
        ),
    ]
)
