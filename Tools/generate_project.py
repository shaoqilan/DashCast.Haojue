#!/usr/bin/env python3
"""Generate a dependency-free Xcode project for the native iPad/Catalyst app."""
import pathlib, hashlib, json, plistlib
root = pathlib.Path(__file__).resolve().parents[1]
project = root / 'TDSCarKit.xcodeproj'; project.mkdir(exist_ok=True)
def uid(name): return hashlib.sha1(name.encode()).hexdigest()[:24].upper()
def q(value): return json.dumps(str(value))
objects = []
def add(key, value): objects.append(f'{uid(key)} = {{ {value} }};'); return uid(key)
sources = sorted([*root.glob('App/*.swift'), *root.glob('App/*.m'), *root.glob('Shared/*.swift'), *root.rglob('Sources/TDSCarKitCore/**/*.swift'), *root.glob('Sources/CTDSCarKitCrypto/*.c')])
refs = []; builds = []
for path in sources:
    relative = path.relative_to(root).as_posix()
    filetype = {'.c':'sourcecode.c.c', '.m':'sourcecode.c.objc', '.swift':'sourcecode.swift'}[path.suffix]
    ref = add('ref:'+relative, f'isa = PBXFileReference; lastKnownFileType = {filetype}; path = {q(relative)}; sourceTree = "<group>";')
    refs.append(ref)
    builds.append(add('build:'+relative, f'isa = PBXBuildFile; fileRef = {ref};'))
identity = add('identity', 'isa = PBXFileReference; lastKnownFileType = folder; name = Identity; path = .local/Identity; sourceTree = "<group>";')
refs.append(identity)
resource = add('identity-build', f'isa = PBXBuildFile; fileRef = {identity};')
assets = add('assets', 'isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = App/Assets.xcassets; sourceTree = "<group>";')
refs.append(assets)
assets_build = add('assets-build', f'isa = PBXBuildFile; fileRef = {assets};')
carplay_icons = add('carplay-icons', 'isa = PBXFileReference; lastKnownFileType = folder; path = App/CarPlayIcons; sourceTree = "<group>";')
refs.append(carplay_icons)
carplay_icons_build = add('carplay-icons-build', f'isa = PBXBuildFile; fileRef = {carplay_icons};')
# 播放器以独立 Swift 静态模块编译，宿主只链接公开入口；上游 App/CarPlay 场景不参与启动。
music_root = root / 'ThirdParty/SanshuaiPlayer'
music_refs = []; music_builds = []; music_resources = []
excluded_music_sources = {'App/MusicPlayerApp.swift', 'App/CarPlaySceneDelegate.swift'}
music_sources = sorted([
    *(path for path in (music_root/'Source').rglob('*.swift')
      if path.relative_to(music_root/'Source').as_posix() not in excluded_music_sources),
    *(music_root/'Integration').glob('*.swift'),
])
for path in music_sources:
    relative = path.relative_to(root).as_posix()
    ref = add('ref:'+relative, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {q(relative)}; sourceTree = "<group>";')
    music_refs.append(ref)
    music_builds.append(add('build:'+relative, f'isa = PBXBuildFile; fileRef = {ref};'))
# 上游 SwiftUI/Metal 使用主 bundle 查找资源；统一在宿主打包，不重命名内部资源。
for relative, filetype in [
    ('ThirdParty/SanshuaiPlayer/Resources/SanshuaiPlayer.xcassets', 'folder.assetcatalog'),
    ('ThirdParty/SanshuaiPlayer/Resources/Localizable.xcstrings', 'text.json.xcstrings'),
    ('ThirdParty/SanshuaiPlayer/Resources/PrivacyInfo.xcprivacy', 'text.xml'),
    ('ThirdParty/SanshuaiPlayer/LICENSE', 'text'),
    ('ThirdParty/SanshuaiPlayer/ASSET_LICENSES.md', 'text'),
    ('ThirdParty/SanshuaiPlayer/THIRD_PARTY_NOTICES.md', 'text'),
    ('ThirdParty/SanshuaiPlayer/Source/UI/ReactiveVisualShaders.metal', 'sourcecode.metal'),
]:
    ref = add('ref:'+relative, f'isa = PBXFileReference; lastKnownFileType = {filetype}; path = {q(relative)}; sourceTree = "<group>";')
    music_refs.append(ref)
    build = add('build:'+relative, f'isa = PBXBuildFile; fileRef = {ref};')
    if filetype == 'sourcecode.metal':
        builds.append(build)
    else:
        music_resources.append(build)
refs.append(add('music-group', f'isa = PBXGroup; name = SanshuaiPlayer; children = ({",".join(music_refs)},); sourceTree = "<group>";'))
music_product = add('music-product', 'isa = PBXFileReference; explicitFileType = archive.ar; path = libSanshuaiPlayer.a; sourceTree = BUILT_PRODUCTS_DIR;')
music_link = add('music-link', f'isa = PBXBuildFile; fileRef = {music_product};')
add('music-sources', f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(music_builds)},); runOnlyForDeploymentPostprocessing = 0;')
add('music-frameworks', 'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
add('music-proxy', f'isa = PBXContainerItemProxy; containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {uid("music-target")}; remoteInfo = SanshuaiPlayer;')
add('music-dependency', f'isa = PBXTargetDependency; target = {uid("music-target")}; targetProxy = {uid("music-proxy")};')
# Live Activity has its own executable and shares only the ActivityAttributes type.
widget_sources = []
for path in [root/'Shared/CarPlayActivityAttributes.swift', root/'Activity/CarPlayLiveActivity.swift']:
    relative = path.relative_to(root).as_posix()
    ref = uid('ref:'+relative)
    if path.parent.name == 'Activity':
        add('ref:'+relative, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {q(relative)}; sourceTree = "<group>";')
        refs.append(ref)
    widget_sources.append(add('widget-build:'+relative, f'isa = PBXBuildFile; fileRef = {ref};'))
widget_info = add('widget-info', 'isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Activity/Info.plist; sourceTree = "<group>";')
refs.append(widget_info)
widget_product = add('widget-product', 'isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; path = TDSCarKitActivity.appex; sourceTree = BUILT_PRODUCTS_DIR;')
embed_widget = add('widget-embed', f'isa = PBXBuildFile; fileRef = {widget_product}; platformFilter = ios; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
add('embed-extensions', f'isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 13; files = ({embed_widget},); name = "Embed App Extensions"; runOnlyForDeploymentPostprocessing = 0;')
add('widget-sources', f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(widget_sources)},); runOnlyForDeploymentPostprocessing = 0;')
add('widget-frameworks', 'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
add('widget-resources', 'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
add('widget-proxy', f'isa = PBXContainerItemProxy; containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {uid("widget-target")}; remoteInfo = TDSCarKitActivity;')
add('widget-dependency', f'isa = PBXTargetDependency; platformFilter = ios; target = {uid("widget-target")}; targetProxy = {uid("widget-proxy")};')
product = add('product', 'isa = PBXFileReference; explicitFileType = wrapper.application; path = TDSCarKit.app; sourceTree = BUILT_PRODUCTS_DIR;')
products = add('products', f'isa = PBXGroup; name = Products; children = ({product},{widget_product},{music_product},); sourceTree = "<group>";')
add('group', f'isa = PBXGroup; children = ({",".join(refs + [products])},); sourceTree = "<group>";')
add('sources', f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(builds)},); runOnlyForDeploymentPostprocessing = 0;')
add('resources', f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({resource},{assets_build},{carplay_icons_build},{",".join(music_resources)},); runOnlyForDeploymentPostprocessing = 0;')
add('frameworks', f'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = ({music_link},); runOnlyForDeploymentPostprocessing = 0;')
common = {
'PRODUCT_NAME':'TDSCarKit', 'PRODUCT_BUNDLE_IDENTIFIER':'local.tds.carkit', 'SWIFT_VERSION':'5.0',
'ASSETCATALOG_COMPILER_APPICON_NAME':'AppIcon',
'IPHONEOS_DEPLOYMENT_TARGET':'17.0', 'MACOSX_DEPLOYMENT_TARGET':'14.0', 'TARGETED_DEVICE_FAMILY':'1,2',
'SDKROOT':'iphoneos','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator macosx', 'SUPPORTS_MACCATALYST':'YES',
'SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD':'YES', 'DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER':'NO',
'INFOPLIST_FILE':'App/Info.plist', 'GENERATE_INFOPLIST_FILE':'NO', 'CODE_SIGN_STYLE':'Automatic', 'CODE_SIGN_ENTITLEMENTS':'$(TDS_WIFI_ENTITLEMENTS)', 'TDS_WIFI_NAME_DETECTION':'NO',
'SWIFT_OBJC_BRIDGING_HEADER':'App/TDSCarKit-Bridging-Header.h',
'HEADER_SEARCH_PATHS':'$(SRCROOT)/Sources/CTDSCarKitCrypto/include', 'CLANG_ENABLE_MODULES':'YES',
'CLANG_ENABLE_OBJC_ARC':'YES',
'ENABLE_DEBUG_DYLIB':'NO', 'ENABLE_USER_SCRIPT_SANDBOXING':'YES', 'ENABLE_APP_SANDBOX':'NO',
'LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks',
}
for scope in ['project','target','widget','music']:
    configs=[]
    for name in ['Debug','Release']:
        settings = dict(common) if scope=='target' else {'CLANG_ENABLE_MODULES':'YES'}
        if scope=='widget':
            settings = {
                'PRODUCT_NAME':'TDSCarKitActivity', 'PRODUCT_BUNDLE_IDENTIFIER':'local.tds.carkit.Activity',
                'SWIFT_VERSION':'5.0', 'IPHONEOS_DEPLOYMENT_TARGET':'16.4', 'TARGETED_DEVICE_FAMILY':'1,2',
                'SDKROOT':'iphoneos', 'SUPPORTED_PLATFORMS':'iphoneos iphonesimulator', 'SUPPORTS_MACCATALYST':'NO',
                'INFOPLIST_FILE':'Activity/Info.plist', 'GENERATE_INFOPLIST_FILE':'NO',
                'CURRENT_PROJECT_VERSION':str(plistlib.loads((root/'App/Info.plist').read_bytes())['CFBundleVersion']),
                'CODE_SIGN_STYLE':'Automatic', 'SKIP_INSTALL':'YES', 'APPLICATION_EXTENSION_API_ONLY':'YES',
                'CLANG_ENABLE_MODULES':'YES', 'SWIFT_OPTIMIZATION_LEVEL':'-O',
                'LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks',
            }
        if scope=='target': settings.update({'SWIFT_OPTIMIZATION_LEVEL':'-O','DEBUG_INFORMATION_FORMAT':'dwarf','SWIFT_ACTIVE_COMPILATION_CONDITIONS':'DEBUG' if name=='Debug' else ''})
        if scope=='music':
            settings = {
                'PRODUCT_NAME':'SanshuaiPlayer', 'PRODUCT_MODULE_NAME':'SanshuaiPlayer',
                'SWIFT_VERSION':'6.0', 'DEFINES_MODULE':'YES', 'SKIP_INSTALL':'YES',
                'IPHONEOS_DEPLOYMENT_TARGET':'17.0', 'MACOSX_DEPLOYMENT_TARGET':'14.0',
                'SDKROOT':'iphoneos', 'SUPPORTED_PLATFORMS':'iphoneos iphonesimulator macosx',
                'TARGETED_DEVICE_FAMILY':'1,2', 'SUPPORTS_MACCATALYST':'YES',
                'CLANG_ENABLE_MODULES':'YES', 'CODE_SIGNING_ALLOWED':'NO',
                'SWIFT_OPTIMIZATION_LEVEL':'-Onone' if name=='Debug' else '-O',
                'SWIFT_ACTIVE_COMPILATION_CONDITIONS':'DEBUG' if name=='Debug' else '',
                'ENABLE_TESTABILITY':'YES' if name=='Debug' else 'NO',
            }
        configs.append(add(scope+name, 'isa = XCBuildConfiguration; name = '+name+'; buildSettings = {'+' '.join(f'{k} = {q(v)};' for k,v in settings.items())+'};'))
    add(scope+'configs', f'isa = XCConfigurationList; buildConfigurations = ({",".join(configs)},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
add('target',f'isa = PBXNativeTarget; name = TDSCarKit; productName = TDSCarKit; productReference = {product}; productType = "com.apple.product-type.application"; buildConfigurationList = {uid("targetconfigs")}; buildPhases = ({uid("sources")},{uid("frameworks")},{uid("resources")},{uid("embed-extensions")},); buildRules = (); dependencies = ({uid("widget-dependency")},{uid("music-dependency")},);')
add('music-target', f'isa = PBXNativeTarget; name = SanshuaiPlayer; productName = SanshuaiPlayer; productReference = {music_product}; productType = "com.apple.product-type.library.static"; buildConfigurationList = {uid("musicconfigs")}; buildPhases = ({uid("music-sources")},{uid("music-frameworks")},); buildRules = (); dependencies = ();')
add('widget-target', f'isa = PBXNativeTarget; name = TDSCarKitActivity; productName = TDSCarKitActivity; productReference = {widget_product}; productType = "com.apple.product-type.app-extension"; buildConfigurationList = {uid("widgetconfigs")}; buildPhases = ({uid("widget-sources")},{uid("widget-frameworks")},{uid("widget-resources")},); buildRules = (); dependencies = ();')
add('project',f'isa = PBXProject; attributes = {{ LastUpgradeCheck = 1600; }}; buildConfigurationList = {uid("projectconfigs")}; compatibilityVersion = "Xcode 14.0"; developmentRegion = "zh-Hans"; knownRegions = ("zh-Hans", en, Base); mainGroup = {uid("group")}; productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = ({uid("target")},{uid("widget-target")},{uid("music-target")},);')
(project/'project.pbxproj').write_text('// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(objects)+f'\n}}; rootObject = {uid("project")}; }}\n')
schemes=project/'xcshareddata/xcschemes';schemes.mkdir(parents=True,exist_ok=True)
reference=f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid("target")}" BuildableName="TDSCarKit.app" BlueprintName="TDSCarKit" ReferencedContainer="container:TDSCarKit.xcodeproj"/>'
(schemes/'TDSCarKit.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{reference}</BuildActionEntry></BuildActionEntries></BuildAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></ProfileAction>
<AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>''')
print(project)
