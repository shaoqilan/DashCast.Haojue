#!/usr/bin/env python3
"""Validate the app/Live Activity target graph without requiring Xcode."""
import json
import hashlib
import pathlib
import plistlib
import re

root = pathlib.Path(__file__).resolve().parents[1]
source = (root / 'TDSCarKit.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
pattern = re.compile(r'\s+|//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|[{}=;(),]|[^\s{}=;(),"]+')
tokens = []
offset = 0
while offset < len(source):
    match = pattern.match(source, offset)
    assert match, f'Invalid project syntax at {offset}'
    token = match.group()
    if not token.isspace() and not token.startswith(('//', '/*')):
        tokens.append(token)
    offset = match.end()

position = 0


def expect(token):
    global position
    assert tokens[position] == token, (tokens[position], token)
    position += 1


def value():
    global position
    token = tokens[position]
    position += 1
    if token == '{':
        result = {}
        while tokens[position] != '}':
            key = value()
            assert isinstance(key, str) and key not in result
            expect('=')
            result[key] = value()
            expect(';')
        expect('}')
        return result
    if token == '(':
        result = []
        while tokens[position] != ')':
            result.append(value())
            if tokens[position] != ')':
                expect(',')
        expect(')')
        return result
    assert token not in '}=;),'
    return json.loads(token) if token.startswith('"') else token


project = value()
assert position == len(tokens)
objects = project['objects']
for identifier in re.findall(r'\b[A-F0-9]{24}\b', source):
    assert identifier in objects, f'Unresolved project object {identifier}'
targets = {obj['name']: obj for obj in objects.values() if obj.get('isa') == 'PBXNativeTarget'}
app, widget = targets['TDSCarKit'], targets['TDSCarKitActivity']
assert widget['productType'] == 'com.apple.product-type.app-extension'


def source_paths(target):
    result = set()
    for phase_id in target['buildPhases']:
        phase = objects[phase_id]
        if phase['isa'] != 'PBXSourcesBuildPhase':
            continue
        for build_id in phase['files']:
            path = objects[objects[build_id]['fileRef']]['path']
            assert (root / path).is_file(), f'Missing source {path}'
            assert not {'私有文件', 'offline-mfi', 'demo-server', 'appfile'}.intersection(pathlib.Path(path).parts)
            result.add(path)
    return result


app_sources, widget_sources = source_paths(app), source_paths(widget)
shared = 'Shared/CarPlayActivityAttributes.swift'
assert shared in app_sources and shared in widget_sources
assert 'App/AppDelegate.swift' in app_sources
assert {'App/MediaButtonTestSession.swift', 'App/MediaButtonTestViewController.swift'} <= app_sources
assert not {'App/DashCastExperimentViewController.swift', 'App/MediaRemoteCommandProbe.m'}.intersection(app_sources)
assert {'App/DashCastAutomation.swift', 'App/DashCastAppIntents.swift'} <= app_sources
assert {'App/InstrumentWeatherService.swift', 'Sources/TDSCarKitCore/InstrumentWeather.swift'} <= app_sources
assert {'App/InstrumentVideoTranscoder.swift', 'Sources/TDSCarKitCore/InstrumentVideoProfile.swift'} <= app_sources
assert 'Activity/CarPlayLiveActivity.swift' not in app_sources
assert widget_sources == {shared, 'Activity/CarPlayLiveActivity.swift'}
widget_id = next(key for key, obj in objects.items() if obj is widget)
assert any(objects[dep]['target'] == widget_id for dep in app['dependencies'])
assert any(phase.get('dstSubfolderSpec') == '13' and
           any(objects[build]['fileRef'] == widget['productReference'] for build in phase['files'])
           for phase in (objects[key] for key in app['buildPhases']) if phase['isa'] == 'PBXCopyFilesBuildPhase')
info = plistlib.loads((root / 'App/Info.plist').read_bytes())
widget_info = plistlib.loads((root / 'Activity/Info.plist').read_bytes())
assert info['NSSupportsLiveActivities'] is True
assert 'audio' in info['UIBackgroundModes']
assert 'bluetooth-central' in info['UIBackgroundModes']
assert widget_info['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.widgetkit-extension'
for config in objects[widget['buildConfigurationList']]['buildConfigurations']:
    settings = objects[config]['buildSettings']
    assert settings['CURRENT_PROJECT_VERSION'] == info['CFBundleVersion']
    assert settings['PRODUCT_BUNDLE_IDENTIFIER'] == 'local.tds.carkit.Activity'
    assert settings['APPLICATION_EXTENSION_API_ONLY'] == 'YES'
print('PASS: project syntax, source files, shared attributes, extension dependency/embedding, bundle version and Live Activity/BLE declarations')

assert not any("ButtonLearning" in path or "MediaControlDiagnostics" in path or "LocalAudioControl" in path for path in app_sources)

# 播放器单独编译，防止上游 @main、场景代理和宿主类型混入同一个 Swift 模块。
music = targets['SanshuaiPlayer']
assert music['productType'] == 'com.apple.product-type.library.static'
music_sources = source_paths(music)
music_root = root / 'ThirdParty/SanshuaiPlayer'
excluded = {'App/MusicPlayerApp.swift', 'App/CarPlaySceneDelegate.swift'}
expected_music_sources = {
    path.relative_to(root).as_posix() for path in (music_root / 'Source').rglob('*.swift')
    if path.relative_to(music_root / 'Source').as_posix() not in excluded
} | {path.relative_to(root).as_posix() for path in (music_root / 'Integration').glob('*.swift')}
assert music_sources == expected_music_sources, 'Missing or unexpected music module sources'
assert not music_sources.intersection(app_sources), 'Player Swift sources leaked into host module'
assert not any('@main' in (root / path).read_text(encoding='utf-8') for path in music_sources)
assert not any('UpstreamTests' in path for path in music_sources)
music_id = next(key for key, obj in objects.items() if obj is music)
assert any(objects[dep]['target'] == music_id for dep in app['dependencies'])
linked_products = {
    objects[build]['fileRef']
    for phase in (objects[key] for key in app['buildPhases'])
    if phase['isa'] == 'PBXFrameworksBuildPhase' for build in phase['files']
}
assert music['productReference'] in linked_products, 'Player static library is not linked'
for target, swift_version in [(app, '5.0'), (music, '6.0')]:
    for config in objects[target['buildConfigurationList']]['buildConfigurations']:
        settings = objects[config]['buildSettings']
        assert settings['SWIFT_VERSION'] == swift_version
        assert settings['IPHONEOS_DEPLOYMENT_TARGET'] == '17.0'

resources = {
    objects[objects[build]['fileRef']]['path']
    for phase in (objects[key] for key in app['buildPhases'])
    if phase['isa'] == 'PBXResourcesBuildPhase' for build in phase['files']
}
assert {
    'ThirdParty/SanshuaiPlayer/Resources/SanshuaiPlayer.xcassets',
    'ThirdParty/SanshuaiPlayer/Resources/Localizable.xcstrings',
    'ThirdParty/SanshuaiPlayer/Resources/PrivacyInfo.xcprivacy',
    'ThirdParty/SanshuaiPlayer/LICENSE',
    'ThirdParty/SanshuaiPlayer/ASSET_LICENSES.md',
    'ThirdParty/SanshuaiPlayer/THIRD_PARTY_NOTICES.md',
} <= resources
assert 'ThirdParty/SanshuaiPlayer/Source/UI/ReactiveVisualShaders.metal' in app_sources
assert not any(path.endswith(('/Info.plist', '.entitlements')) for path in resources)
catalog = music_root / 'Resources/SanshuaiPlayer.xcassets'
assert not (catalog / 'AppIcon.appiconset').exists(), 'Music icon replaces host AppIcon'
icon_set = catalog / 'SanshuaiMusicIcon.imageset'
icon = json.loads((icon_set / 'Contents.json').read_text(encoding='utf-8'))['images'][0]['filename']
assert (icon_set / icon).read_bytes() == (music_root / 'Source/Resources/Assets.xcassets/AppIcon.appiconset' / icon).read_bytes()
assert json.loads((music_root / 'Resources/Localizable.xcstrings').read_text(encoding='utf-8'))['sourceLanguage'] == 'zh-Hans'
plistlib.loads((music_root / 'Resources/PrivacyInfo.xcprivacy').read_bytes())
upstream = json.loads((music_root / 'UPSTREAM.json').read_text(encoding='utf-8'))
modified = set()
for name, digest in upstream['files_lf_sha256'].items():
    path = music_root / 'Source' / name
    assert path.is_file(), f'Missing upstream file: {name}'
    # Git 在 Windows 和 macOS 检出时可能转换换行，先统一 LF 再验证源码内容。
    if hashlib.sha256(path.read_bytes().replace(b'\r\n', b'\n')).hexdigest() != digest:
        modified.add(name)
assert modified == {
    'Playback/UnifiedPlaybackController.swift', 'UI/UniversalAppView.swift',
    'UI/HomeExperienceView.swift', 'UI/Connection/MusicSourcesView.swift',
    'UI/Settings/UniversalSettingsView.swift', 'UI/ImmersiveVisualStage.swift',
    'State/MusicSourceStore.swift', 'Networking/MusicAPIClient.swift',
}, modified
assert info['NSAppTransportSecurity']['NSAllowsArbitraryLoads'] is True, 'HTTP music sources are blocked by ATS'
print('PASS: isolated SanshuaiPlayer Swift module, complete sources, dependency/linkage, host resources, original icon and upstream integrity')
