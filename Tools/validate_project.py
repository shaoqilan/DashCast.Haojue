#!/usr/bin/env python3
"""Validate the app/Live Activity target graph without requiring Xcode."""
import json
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
app_files = {p.relative_to(root).as_posix() for extension in ('*.swift', '*.m') for p in (root / 'App').rglob(extension)}
core_files = {p.relative_to(root).as_posix() for p in (root / 'Sources/TDSCarKitCore').rglob('*.swift')}
assert app_files == {p for p in app_sources if p.startswith('App/')}, 'App source membership differs from its files'
assert core_files == {p for p in app_sources if p.startswith('Sources/TDSCarKitCore/')}, 'Core source membership differs from its files'
assert all(len(pathlib.PurePosixPath(p).parts) >= 3 for p in app_files), 'Place App source files in a module directory'
assert all(len(pathlib.PurePosixPath(p).parts) >= 4 for p in core_files), 'Place Core source files in a module directory'
for config in objects[app['buildConfigurationList']]['buildConfigurations']:
    assert (root / objects[config]['buildSettings']['SWIFT_OBJC_BRIDGING_HEADER']).is_file(), 'Missing bridging header'
shared = 'Shared/CarPlayActivityAttributes.swift'
assert shared in app_sources and shared in widget_sources
assert 'App/Lifecycle/AppDelegate.swift' in app_sources
assert {'App/Input/MediaButtons/CarPlayButtonListener.swift', 'App/Experiments/ExperimentViewController.swift', 'Sources/TDSCarKitCore/CarPlay/CarPlayButtonMapping.swift'} <= app_sources
assert not {'App/DashCastExperimentViewController.swift', 'App/MediaRemoteCommandProbe.m'}.intersection(app_sources)
assert {'App/Automation/DashCastAutomation.swift', 'App/Automation/DashCastAppIntents.swift'} <= app_sources
assert {'App/Instrument/Weather/InstrumentWeatherService.swift', 'Sources/TDSCarKitCore/Instrument/InstrumentWeather.swift'} <= app_sources
assert {'App/KeepAlive/KeepAliveContext.swift', 'App/KeepAlive/KeepAliveCoordinator.swift', 'App/KeepAlive/LocationKeepAlive.swift', 'App/KeepAlive/SilentAudioKeepAlive.swift'} <= app_sources
assert {'App/Instrument/Video/InstrumentVideoTranscoder.swift', 'Sources/TDSCarKitCore/Instrument/InstrumentVideoProfile.swift'} <= app_sources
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
assert 'location' in info['UIBackgroundModes'] and info['NSLocationWhenInUseUsageDescription']
assert info['NSLocationAlwaysAndWhenInUseUsageDescription']
assert widget_info['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.widgetkit-extension'
for config in objects[widget['buildConfigurationList']]['buildConfigurations']:
    settings = objects[config]['buildSettings']
    assert settings['CURRENT_PROJECT_VERSION'] == info['CFBundleVersion']
    assert settings['PRODUCT_BUNDLE_IDENTIFIER'] == 'local.tds.carkit.Activity'
    assert settings['APPLICATION_EXTENSION_API_ONLY'] == 'YES'
print('PASS: project syntax, source files, shared attributes, extension dependency/embedding, bundle version and Live Activity/BLE declarations')

assert not any("ButtonLearning" in path or "MediaControlDiagnostics" in path or "LocalAudioControl" in path for path in app_sources)
