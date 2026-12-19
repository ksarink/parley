"""Sound-quality bots for the Parley test servers.

Every bot loops the same audio at a different Opus quality, each in its own
channel under "Sound quality", so you can hop between channels and compare.

Audio: every file in /audio (mounted from ./audio), played in name order.
With none there, a synthetic track is generated (sweep, chord, pink noise).

Environment:
  MUMBLE_HOST, MUMBLE_PORT   server to join (default: current:64738)
  SUPERUSER_PASSWORD         used once, to create the channels
  PARENT_CHANNEL             default "Sound quality"
"""

import glob
import os
import subprocess
import sys
import threading
import time

from pymumble_py3 import Mumble, soundoutput
from pymumble_py3.constants import PYMUMBLE_CONN_STATE_CONNECTED
from pymumble_py3.errors import UnknownChannelError

HOST = os.environ.get("MUMBLE_HOST", "current")
PORT = int(os.environ.get("MUMBLE_PORT", "64738"))
SUPERUSER_PASSWORD = os.environ.get("SUPERUSER_PASSWORD", "parley-dev")
PARENT = os.environ.get("PARENT_CHANNEL", "Sound quality")

# (Opus bitrate in bit/s, frame length in ms, Opus application)
TIERS = [
    (8_000, 60, "voip"),
    (16_000, 40, "voip"),
    (24_000, 20, "voip"),
    (40_000, 20, "audio"),   # Mumble's default quality
    (64_000, 20, "audio"),
    (96_000, 10, "audio"),
    (128_000, 10, "audio"),
]


# The servers' default name rules: no "·" in channel names, no spaces in user names.
def channel_name(bitrate, frame_ms):
    return f"{bitrate // 1000:03d} kbps - {frame_ms} ms"


def bot_name(bitrate, frame_ms):
    return f"Opus-{bitrate // 1000}k-{frame_ms}ms"

RATE = 48_000          # pymumble always sends 48 kHz, 16-bit, mono
BYTES_PER_SEC = RATE * 2

# pymumble derives the encoder bitrate from the server's bandwidth limit, and
# fixes the frame length at 20 ms. Pin both to the bot's tier instead.
_orig_init = soundoutput.SoundOutput.__init__
_orig_set_bandwidth = soundoutput.SoundOutput._set_bandwidth


def _init(self, mumble_object, audio_per_packet, *args, **kwargs):
    frame = getattr(mumble_object, "parley_frame", None)
    _orig_init(self, mumble_object, frame or audio_per_packet, *args, **kwargs)


def _set_bandwidth(self):
    bitrate = getattr(self.mumble_object, "parley_bitrate", None)
    if self.encoder and bitrate:
        self.encoder.bitrate = bitrate
    else:
        _orig_set_bandwidth(self)


soundoutput.SoundOutput.__init__ = _init
soundoutput.SoundOutput._set_bandwidth = _set_bandwidth


def log(*parts):
    print(time.strftime("%H:%M:%S"), *parts, flush=True)


def decode(args):
    cmd = ["ffmpeg", "-loglevel", "error", *args, "-f", "s16le", "-ac", "1", "-ar", str(RATE), "-"]
    return subprocess.run(cmd, check=True, capture_output=True).stdout


def synthetic_track():
    sweep = "aevalsrc='0.3*sin(2*PI*(60*t+(18000-60)/20*t*t))':d=10:s=48000"   # 60 Hz → 18 kHz
    chord = ("aevalsrc='0.08*(sin(2*PI*220*t)+sin(2*PI*277.18*t)+sin(2*PI*329.63*t)"
             "+0.5*sin(2*PI*440*t)+0.25*sin(2*PI*880*t)+0.12*sin(2*PI*1760*t))"
             "*(0.6+0.4*sin(2*PI*2*t))':d=6:s=48000")
    noise = "anoisesrc=color=pink:amplitude=0.25:d=4:r=48000"
    return decode(["-f", "lavfi", "-i", sweep, "-f", "lavfi", "-i", chord, "-f", "lavfi", "-i", noise,
                   "-filter_complex", "[0][1][2]concat=n=3:v=0:a=1"])


def load_audio():
    files = sorted(f for f in glob.glob("/audio/*") if os.path.isfile(f) and not os.path.basename(f).startswith("."))
    gap = bytes(BYTES_PER_SEC)  # 1 s of silence between tracks
    if not files:
        log("no files in audio/, using the synthetic track")
        return synthetic_track() + gap
    pcm = b""
    for f in files:
        log("loading", os.path.basename(f))
        pcm += decode(["-i", f]) + gap
    return pcm


def connect(user, password="", bitrate=None, frame_ms=None, profile=None):
    m = Mumble(HOST, user, port=PORT, password=password, reconnect=True)
    m.parley_bitrate = bitrate
    m.parley_frame = frame_ms / 1000 if frame_ms else None
    if profile:
        m.set_codec_profile(profile)
    m.set_receive_sound(False)
    m.set_loop_rate(0.002)  # the 10 ms default can't keep up with 10 ms frames
    m.start()
    # is_ready() also returns when a connection attempt fails; wait for a real one.
    while True:
        m.is_ready()
        if m.connected == PYMUMBLE_CONN_STATE_CONNECTED:
            return m
        time.sleep(1)


def find(m, name):
    try:
        return m.channels.find_by_name(name)
    except UnknownChannelError:
        return None


def wait_for(m, name, timeout=15):
    deadline = time.time() + timeout
    while time.time() < deadline:
        ch = find(m, name)
        if ch is not None:
            return ch
        time.sleep(0.2)
    sys.exit(f"channel {name!r} did not appear; wrong SuperUser password, or a name the server refuses?")


def ensure_channels():
    admin = connect("SuperUser", SUPERUSER_PASSWORD)
    parent = find(admin, PARENT)
    if parent is None:
        log("creating channel", PARENT)
        admin.channels.new_channel(0, PARENT)
        parent = wait_for(admin, PARENT)
        parent.set_channel_description(
            "Bots looping the same audio at different Opus qualities. "
            "Channel name: bitrate - frame length.")
    for bitrate, frame_ms, profile in TIERS:
        name = channel_name(bitrate, frame_ms)
        if find(admin, name) is None:
            log("creating channel", name)
            time.sleep(1.2)  # the servers' message limit: a burst of 5, then 1 per second
            admin.channels.new_channel(parent["channel_id"], name)
            ch = wait_for(admin, name)
            ch.set_channel_description(
                f"Opus {bitrate // 1000} kbit/s, {frame_ms} ms frames, "
                f"application '{profile}', mono 48 kHz.")
    admin.stop()
    time.sleep(1)


def run_bot(tier, pcm):
    bitrate, frame_ms, profile = tier
    name = channel_name(bitrate, frame_ms)
    m = connect(bot_name(bitrate, frame_ms), bitrate=bitrate, frame_ms=frame_ms, profile=profile)
    wait_for(m, name).move_in()
    log("playing in", repr(name))
    chunk = BYTES_PER_SEC // 5  # 200 ms
    pos = 0
    while True:
        if m.sound_output.get_buffer_size() < 0.5:
            m.sound_output.add_sound(pcm[pos:pos + chunk])
            pos += chunk
            if pos >= len(pcm):
                pos = 0
        else:
            time.sleep(0.05)


def main():
    log(f"server {HOST}:{PORT}")
    pcm = load_audio()
    log(f"audio loop: {len(pcm) / BYTES_PER_SEC:.1f} s")
    ensure_channels()
    for tier in TIERS:
        threading.Thread(target=run_bot, args=(tier, pcm), daemon=True).start()
        time.sleep(0.3)
    while True:
        time.sleep(3600)


if __name__ == "__main__":
    main()
