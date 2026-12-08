#!/usr/bin/env python3
"""Generate a dependency-free Xcode project for the native iPad/Catalyst app."""
import pathlib, hashlib, json, plistlib
from collections import defaultdict
root = pathlib.Path(__file__).resolve().parents[1]
project = root / 'TDSCarKit.xcodeproj'; project.mkdir(exist_ok=True)
def uid(name): return hashlib.sha1(name.encode()).hexdigest()[:24].upper()
def q(value): return json.dumps(str(value))
objects = []
def add(key, value): objects.append(f'{uid(key)} = {{ {value} }};'); return uid(key)
sources = sorted([*(root/'App').rglob('*.swift'), *(root/'App').rglob('*.m'), *root.glob('Shared/*.swift'), *(root/'Sources/TDSCarKitCore').rglob('*.swift'), *root.glob('Sources/CTDSCarKitCrypto/*.c')])
refs = defaultdict(list)
builds = []

def add_ref(key, relative, filetype):
    path = pathlib.PurePosixPath(relative)
    ref = add(key, f'isa = PBXFileReference; lastKnownFileType = {filetype}; name = {q(path.name)}; path = {q(path)}; sourceTree = SOURCE_ROOT;')
    refs[path.parent].append(ref)
    return ref

def add_module_groups():
    parents = set(refs)
    for path in tuple(parents):
        parents.update(path.parents)
    for folder in sorted(parents - {pathlib.PurePosixPath('.')}, key=lambda path: (-len(path.parts), path.as_posix())):
        group = add('group:'+folder.as_posix(), f'isa = PBXGroup; name = {q(folder.name)}; children = ({",".join(refs[folder])},); sourceTree = "<group>";')
        refs[folder.parent].append(group)

for path in sources:
    relative = path.relative_to(root).as_posix()
    filetype = {'.c':'sourcecode.c.c', '.m':'sourcecode.c.objc', '.swift':'sourcecode.swift'}[path.suffix]
    ref = add_ref('ref:'+relative, relative, filetype)
    builds.append(add('build:'+relative, f'isa = PBXBuildFile; fileRef = {ref};'))
for header in sorted([*(root/'App').rglob('*.h'), *root.glob('Sources/CTDSCarKitCrypto/include/*.h')]):
    relative = header.relative_to(root).as_posix()
    add_ref('ref:'+relative, relative, 'sourcecode.c.h')
add_ref('app-info', 'App/Info.plist', 'text.plist.xml')
add_ref('app-entitlements', 'App/TDSCarKit.entitlements', 'text.plist.entitlements')
identity = add('identity', 'isa = PBXFileReference; lastKnownFileType = folder; name = Identity; path = .local/Identity; sourceTree = SOURCE_ROOT;')
refs[pathlib.PurePosixPath('.')].append(identity)
resource = add('identity-build', f'isa = PBXBuildFile; fileRef = {identity};')
assets = add_ref('assets', 'App/Assets.xcassets', 'folder.assetcatalog')
assets_build = add('assets-build', f'isa = PBXBuildFile; fileRef = {assets};')
carplay_icons = add_ref('carplay-icons', 'App/CarPlayIcons', 'folder')
carplay_icons_build = add('carplay-icons-build', f'isa = PBXBuildFile; fileRef = {carplay_icons};')
# Live Activity has its own executable and shares only the ActivityAttributes type.
widget_sources = []
for path in [root/'Shared/CarPlayActivityAttributes.swift', root/'Activity/CarPlayLiveActivity.swift']:
    relative = path.relative_to(root).as_posix()
    ref = uid('ref:'+relative)
    if path.parent.name == 'Activity':
        add_ref('ref:'+relative, relative, 'sourcecode.swift')
    widget_sources.append(add('widget-build:'+relative, f'isa = PBXBuildFile; fileRef = {ref};'))
add_ref('widget-info', 'Activity/Info.plist', 'text.plist.xml')
widget_product = add('widget-product', 'isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; path = TDSCarKitActivity.appex; sourceTree = BUILT_PRODUCTS_DIR;')
embed_widget = add('widget-embed', f'isa = PBXBuildFile; fileRef = {widget_product}; platformFilter = ios; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
add('embed-extensions', f'isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 13; files = ({embed_widget},); name = "Embed App Extensions"; runOnlyForDeploymentPostprocessing = 0;')
add('widget-sources', f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(widget_sources)},); runOnlyForDeploymentPostprocessing = 0;')
add('widget-frameworks', 'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
add('widget-resources', 'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
add('widget-proxy', f'isa = PBXContainerItemProxy; containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {uid("widget-target")}; remoteInfo = TDSCarKitActivity;')
add('widget-dependency', f'isa = PBXTargetDependency; platformFilter = ios; target = {uid("widget-target")}; targetProxy = {uid("widget-proxy")};')
product = add('product', 'isa = PBXFileReference; explicitFileType = wrapper.application; path = TDSCarKit.app; sourceTree = BUILT_PRODUCTS_DIR;')
products = add('products', f'isa = PBXGroup; name = Products; children = ({product},{widget_product},); sourceTree = "<group>";')
add_module_groups()
add('group', f'isa = PBXGroup; children = ({",".join(refs[pathlib.PurePosixPath(".")] + [products])},); sourceTree = "<group>";')
add('sources', f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(builds)},); runOnlyForDeploymentPostprocessing = 0;')
add('resources', f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({resource},{assets_build},{carplay_icons_build},); runOnlyForDeploymentPostprocessing = 0;')
add('frameworks', 'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
common = {
'PRODUCT_NAME':'TDSCarKit', 'PRODUCT_BUNDLE_IDENTIFIER':'local.tds.carkit', 'SWIFT_VERSION':'5.0',
'ASSETCATALOG_COMPILER_APPICON_NAME':'AppIcon',
'IPHONEOS_DEPLOYMENT_TARGET':'16.4', 'MACOSX_DEPLOYMENT_TARGET':'13.3', 'TARGETED_DEVICE_FAMILY':'1,2',
'SDKROOT':'iphoneos','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator macosx', 'SUPPORTS_MACCATALYST':'YES',
'SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD':'YES', 'DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER':'NO',
'INFOPLIST_FILE':'App/Info.plist', 'GENERATE_INFOPLIST_FILE':'NO', 'CODE_SIGN_STYLE':'Automatic', 'CODE_SIGN_ENTITLEMENTS':'$(TDS_WIFI_ENTITLEMENTS)', 'TDS_WIFI_NAME_DETECTION':'NO',
'SWIFT_OBJC_BRIDGING_HEADER':'App/CarPlay/Accessory/TDSCarKit-Bridging-Header.h',
'HEADER_SEARCH_PATHS':'$(SRCROOT)/Sources/CTDSCarKitCrypto/include', 'CLANG_ENABLE_MODULES':'YES',
'CLANG_ENABLE_OBJC_ARC':'YES',
'ENABLE_DEBUG_DYLIB':'NO', 'ENABLE_USER_SCRIPT_SANDBOXING':'YES', 'ENABLE_APP_SANDBOX':'NO',
'LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks',
}
for scope in ['project','target','widget']:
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
        configs.append(add(scope+name, 'isa = XCBuildConfiguration; name = '+name+'; buildSettings = {'+' '.join(f'{k} = {q(v)};' for k,v in settings.items())+'};'))
    add(scope+'configs', f'isa = XCConfigurationList; buildConfigurations = ({",".join(configs)},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
add('target',f'isa = PBXNativeTarget; name = TDSCarKit; productName = TDSCarKit; productReference = {product}; productType = "com.apple.product-type.application"; buildConfigurationList = {uid("targetconfigs")}; buildPhases = ({uid("sources")},{uid("frameworks")},{uid("resources")},{uid("embed-extensions")},); buildRules = (); dependencies = ({uid("widget-dependency")},);')
add('widget-target', f'isa = PBXNativeTarget; name = TDSCarKitActivity; productName = TDSCarKitActivity; productReference = {widget_product}; productType = "com.apple.product-type.app-extension"; buildConfigurationList = {uid("widgetconfigs")}; buildPhases = ({uid("widget-sources")},{uid("widget-frameworks")},{uid("widget-resources")},); buildRules = (); dependencies = ();')
add('project',f'isa = PBXProject; attributes = {{ LastUpgradeCheck = 1600; }}; buildConfigurationList = {uid("projectconfigs")}; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en, Base); mainGroup = {uid("group")}; productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = ({uid("target")},{uid("widget-target")},);')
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
