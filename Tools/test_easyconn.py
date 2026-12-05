"""Exercise the actual Swift sender over TCP using the Windows receiver's wire layout."""
import json
import socket
import struct
import subprocess
import sys
import time
from pathlib import Path

root = Path(sys.argv[2])
route = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
route.connect(('192.0.2.1', 9))  # selects local interface without sending a datagram
host = route.getsockname()[0]
route.close()
listener = socket.socket()
listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
listener.bind((host, 10930))
listener.listen()
listener.settimeout(20)
process = subprocess.Popen([sys.argv[1], host, str(root / 'command')])
connections = []
def exact(s, n):
    assert 0 <= n <= 4 * 1024 * 1024
    data = bytearray()
    while len(data) < n:
        part = s.recv(n - len(data))
        if not part:
            raise EOFError('truncated packet')
        data.extend(part)
    return bytes(data)
def business(command, body=b''):
    n = len(body) + 16
    return struct.pack('<4I', command, n, command ^ n, 0) + body
def read_business(s):
    command, n, check, reserved = struct.unpack('<4I', exact(s, 16))
    assert n >= 16 and check == command ^ n and reserved == 0
    return command, exact(s, n - 16)
def request(s, command, body=b'', fragmented=False):
    data = business(command, body)
    if fragmented:
        for part in data:
            s.sendall(bytes([part]))
    else:
        s.sendall(data)
    response, result = read_business(s)
    assert response == command + 1
    return result
def control(s, command, body=b''):
    s.sendall(struct.pack('<HHI', command, len(body), 0) + body)
    response, n, reserved = struct.unpack('<HHI', exact(s, 8))
    assert response == command + 1 and reserved == 0
    return exact(s, n)
def connect(port):
    s = socket.create_connection((host, port), timeout=8)
    s.settimeout(8)
    connections.append(s)
    return s
def invitation():
    s, _ = listener.accept()
    with s:
        s.settimeout(5)
        command, body = read_business(s)
        assert command == 0x70000010 and json.loads(body)['phoneType'] == 'iPhone'
        s.sendall(business(0x70000011, b'{"status":true}'))
def close_all():
    for s in connections:
        s.close()
    connections.clear()
try:
    for run in range(3):
        width, height = [(800, 384), (1024, 600), (1280, 720)][run]
        if run:
            time.sleep(.5)
            (root / 'command').write_text('restart')
        invitation()
        forward = connect(10922)
        request(forward, 0x10000, fragmented=True)
        info = request(forward, 0x10010, b'{"HUID":"DOTNET-RECEIVER-DEMO"}')
        device = json.loads(info)
        assert device['phoneType'] == 'iPhone' and device['token'] == 0
        assert device.get('phoneOs') != 'iOS', 'TDS uses standard ports, not official RV ports'
        reverse = connect(10922)
        request(reverse, 0x20000)
        # 实机在天气确认之后才继续控制协商；停用查询不能省略这个协议确认。
        forward.sendall(business(0x10630, b'invalid'))
        command, body = read_business(forward)
        assert command == 0x80000020 and json.loads(body)['errCode'] == -2147483647
        for _ in range(2):
            assert request(forward, 0x10630) == b'', 'Weather receipt must ACK without starting a query'
        assert request(forward, 0x70000000) == b''
        reverse.sendall(business(0x20341))
        assert request(reverse, 0x70000000) == b'', 'Disabled weather must not emit result messages'
        print('PASS: weather ACK precedes control setup; no weather result; both business channels remain responsive')
        control_stream = connect(10921)
        assert control(control_stream, 64) == b'', 'Control heartbeat must not advance the capture phase'
        if run != 2:
            assert len(control(control_stream, 48)) == 8
        # Cycle 3 reproduces the real Haojue cluster: 0x0010 is the first
        # control packet, with no preceding 0x0030 version query.

        config = bytearray(32)
        struct.pack_into('<HHI', config, 0, width, height, (0, 30, 60)[run])
        struct.pack_into('<I', config, 8, 2)
        struct.pack_into('<HHI', config, 16, 40, 60000, (4_194_304, 6_000_000, 0xFFFFFFFF)[run])
        if run == 2:
            struct.pack_into('<I', config, 12, 2)
            config[24:32] = bytes([9, 1, 1, 0, 0, 1, 7, 0])
        actual = control(control_stream, 16, config)
        assert struct.unpack('<IHH', actual[:8]) == (2, width, height)
        assert actual[8:] == (b'\x00' if run == 2 else b''), 'Only base protocol support may be advertised'
        assert control(control_stream, 64) == b'', 'Heartbeat must preserve configured phase'
        if run == 2:
            print(f'PASS: {width}x{height} H264 request with nonzero capabilities and explicit base-protocol reply')
        print(f'PASS: cycle {run + 1}: capture quality accepted; reply preserves actual source dimensions, standard ports and raw payload')
        if run == 2:
            print('PASS: direct 0x0010 capture negotiation without optional version query')
        control(control_stream, 112)
        assert control(control_stream, 64) == b'', 'Heartbeat must preserve started state'
        data = connect(10920)
        # 音乐测试只发送标准元数据，不改变视频、音频能力或恢复按键执行。
        for status in (1, 2, 3):
            (root / 'command').write_text(f'music{status}')
            for attempt in range(10):
                command, payload = read_business(reverse)
                if command == 0x202B0:
                    break
                assert command == 0x70000000
                reverse.sendall(business(0x70000001))
            else:
                raise AssertionError('Missing music metadata on reverse business channel')
            music = json.loads(payload)
            assert music['title'] == 'DashCast 测试歌曲'
            assert music['page'] == 14 and music['status'] == status
            assert set(music) == {'title', 'artist', 'album', 'albumArtist', 'status', 'page'}
            reverse.sendall(business(0x202B1))
            assert request(forward, 0x70000000) == b''
        print('PASS: music metadata on reverse business channel, ACK handling and heartbeat without audio/key control')
        # 按键仅采集；未支持的请求明确拒绝，但必须保留当前视频和心跳会话。
        for command, payload, expected in [
            (0x10350, b'{"code":4359,"type":2}', 0x10351),
            (0x10350, b'{"code":4359,"type":4}', 0x10351),
            (0x10350, b'{"code":true,"type":2}', 0x80000020),
            (0x105F0, b'{"code":99,"type":2}', 0x80000010),
        ]:
            forward.sendall(business(command, payload))
            response, result = read_business(forward)
            assert response == expected
            if expected == 0x80000020:
                assert json.loads(result)['errCode'] == -2147483647
        for command, payload in [(0x40010, bytes(10)), (0x10351, b''), (0x80000010, b'')]:
            forward.sendall(business(command, payload))
        request(forward, 0x70000000)  # no extra replies to one-way/response/error packets
        print('PASS: button capture, bad JSON, unknown commands and one-way input preserve video connection and heartbeat')
        # 源画面已在连接仪表之前产生，此时没有任何新帧，IDR 请求也不会制造新帧。
        # 首次拉取必须直接取得完整可解码的现有画面，不能依赖后续滑动或动画。
        data.sendall(struct.pack('<HHI', 114, 0, 0))
        startup = exact(data, struct.unpack('<I', exact(data, 4))[0])
        assert startup, 'Static CarPlay source did not supply its first frame to a late receiver'
        preview_path = root / 'command.preview'
        preview_deadline = time.monotonic() + 3
        while not preview_path.exists() and time.monotonic() < preview_deadline:
            time.sleep(.02)
        assert preview_path.exists(), 'Instrument output preview did not receive the transmitted frame'
        assert preview_path.read_bytes() == startup, 'Preview differs from the exact H264 payload sent to the instrument'
        print(f'PASS: cycle {run + 1}: output preview exactly matches transmitted H264 frame')
        startup_path = root / f'startup-{run}.h264'
        startup_path.write_bytes(startup)
        subprocess.run([sys.argv[1], '--decode', str(startup_path), str(width), str(height)], check=True, timeout=20)
        assert (root / 'command.size').read_text() == f'{width}x{height}'
        print(f'PASS: cycle {run + 1}: cached placeholder rescaled to {width}x{height}, connected-size callback matched')
        data.sendall(struct.pack('<HHI', 114, 0, 0))
        assert struct.unpack('<I', exact(data, 4))[0] == 0, 'Placeholder must only be sent once'

        (root / 'received.h264').write_bytes(startup)
        (root / 'command').write_text('animate')
        frames = 0
        deadline = time.monotonic() + 8
        while frames < 3:
            assert time.monotonic() < deadline
            data.sendall(struct.pack('<HHI', 114, 0, 0))
            frame = exact(data, struct.unpack('<I', exact(data, 4))[0])
            if frame:
                assert frame.startswith(b'\x00\x00\x00\x01')
                types = [nal[0] & 31 for nal in frame.split(b'\x00\x00\x00\x01') if nal]
                assert types.count(9) == 1, 'One pull must contain exactly one access unit'
                assert any(t in (1, 5) for t in types)
                if 5 in types:
                    assert 7 in types and 8 in types
                frames += 1
                with (root / 'received.h264').open('ab') as output:
                    output.write(frame)
            time.sleep(.1)
        idle_ready = root / 'command.idle-ready'
        idle_ready.unlink(missing_ok=True)
        (root / 'command').write_text('idle')
        transition_deadline = time.monotonic() + 15
        while not idle_ready.exists():
            assert time.monotonic() < transition_deadline, 'Timed out waiting for completed placeholder transition'
            time.sleep(.02)
        data.sendall(struct.pack('<HHI', 114, 0, 0))
        idle = exact(data, struct.unpack('<I', exact(data, 4))[0])
        assert idle, 'Stopping the source must supply a newly encoded placeholder'
        idle_path = root / f'idle-{run}.h264'
        idle_path.write_bytes(idle)
        subprocess.run([sys.argv[1], '--decode', str(idle_path), str(width), str(height)], check=True, timeout=20)
        data.sendall(struct.pack('<HHI', 114, 0, 0))
        assert struct.unpack('<I', exact(data, 4))[0] == 0, 'Idle frame was repeated'
        print(f'PASS: cycle {run + 1}: placeholder -> live keyframes -> single placeholder on the same connection')
        if run == 0:
            (root / 'command').write_text('media')
            deadline = time.monotonic() + 15
            while not (root / 'command.media-ready').exists():
                assert time.monotonic() < deadline, 'Media did not start'
                time.sleep(.02)
            data.sendall(struct.pack('<HHI', 114, 0, 0))
            media = exact(data, struct.unpack('<I', exact(data, 4))[0])
            types = [nal[0] & 31 for nal in media.split(b'\x00\x00\x00\x01') if nal]
            assert {5, 7, 8}.issubset(types) and media != idle
            deadline = time.monotonic() + 5
            while not preview_path.exists() or preview_path.read_bytes() != media:
                assert time.monotonic() < deadline, 'Preview did not receive the transmitted media frame'
                time.sleep(.02)
            (root / 'command').write_text('preview-off')
            deadline = time.monotonic() + 5
            while preview_path.exists():
                assert time.monotonic() < deadline, 'Preview did not clear when switched off'
                time.sleep(.02)
            (root / 'command').write_text('preview-on')
            deadline = time.monotonic() + 5
            while not preview_path.exists():
                assert time.monotonic() < deadline, 'Preview could not replay the last sent frame without another pull'
                time.sleep(.02)
            assert preview_path.read_bytes() == media
            data.sendall(struct.pack('<HHI', 114, 0, 0))
            assert struct.unpack('<I', exact(data, 4))[0] == 0, 'Starting CarPlay or reopening preview disturbed the held media image'
            print('PASS: preview replays the actual held media frame without pulling or encoding another instrument frame')
            (root / 'command').write_text('media-next')
            deadline = time.monotonic() + 5
            while True:
                assert time.monotonic() < deadline, 'Next media frame did not reach the instrument'
                data.sendall(struct.pack('<HHI', 114, 0, 0))
                next_media = exact(data, struct.unpack('<I', exact(data, 4))[0])
                if next_media:
                    break
                time.sleep(.03)
            deadline = time.monotonic() + 5
            while preview_path.read_bytes() != next_media:
                assert time.monotonic() < deadline, 'Preview did not follow the next transmitted media frame'
                time.sleep(.02)
            assert next_media != media
            (root / 'command').write_text('media-stop')
            deadline = time.monotonic() + 8
            while True:
                assert time.monotonic() < deadline, 'CarPlay did not resume after media stopped'
                data.sendall(struct.pack('<HHI', 114, 0, 0))
                restored = exact(data, struct.unpack('<I', exact(data, 4))[0])
                if restored:
                    break
                time.sleep(.03)
            types = [nal[0] & 31 for nal in restored.split(b'\x00\x00\x00\x01') if nal]
            assert {5, 7, 8}.issubset(types) and restored != media and restored != idle
            print('PASS: media holds its picture when CarPlay starts and resumes CarPlay with a keyframe on the same connection')
        request(forward, 0x70000000)
        reverse.settimeout(6)
        command, body = read_business(reverse)
        assert command == 0x70000000 and body == b''
        reverse.sendall(business(0x70000001))
        print(f'PASS: cycle {run + 1}: invitation, two business streams, control, H264 SPS/PPS/IDR, pull frames, both heartbeat directions')
        if run == 0:
            # Invalid checksum must end the session and release every listener.
            forward.sendall(struct.pack('<4I', 1, 16, 0, 0))
            assert data.recv(1) == b''
        close_all()
    print('PASS: malformed request disconnect, cleanup and explicit restart/reconnect')
    # A real receiver may send a control command in an unexpected phase. Keep
    # rejecting it, but retain command/phase metadata and omit payload contents.
    time.sleep(.5)
    (root / 'command').write_text('restart')
    invitation()
    diagnostic_control = connect(10921)
    private_marker = b'PRIVATE_BODY_MUST_NOT_BE_LOGGED_123'
    diagnostic_control.sendall(struct.pack('<HHI', 112, len(private_marker), 0) + private_marker)
    assert diagnostic_control.recv(1) == b''
    log_path = Path((root / 'command.logpath').read_text())
    diagnostic_text = log_path.read_text(encoding='utf-8')
    assert '控制命令或配置顺序不支持：cmd=0x0070' in diagnostic_text
    assert 'phase=0 expected=0x0030' in diagnostic_text
    assert '断开快照：' in diagnostic_text and 'lastCmd=0x00000070' in diagnostic_text
    assert '仪表未查询版本，直接发送视频配置' in diagnostic_text
    assert 'supportCodec=2' in diagnostic_text and 'supportExtendProtocol=1' in diagnostic_text
    assert '本端应答 supportExtendProtocol=0' in diagnostic_text
    assert '已发送请求确认 0x00010631' in diagnostic_text
    assert '天气结果已提交反向业务通道' not in diagnostic_text
    assert private_marker.decode() not in diagnostic_text
    close_all()
    print('PASS: out-of-order control rejection retains command/phase snapshot without logging payload')

    subprocess.run([sys.argv[1], '--decode', str(root / 'received.h264'), str(width), str(height)], check=True, timeout=20)
finally:
    close_all()
    listener.close()
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
