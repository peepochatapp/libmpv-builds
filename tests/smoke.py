#!/usr/bin/env python3
"""Play a clip through a built libmpv the way Peepochat Desktop does.

Uses the software render API with hwdec=auto-copy and prints the decoder mpv
picked. Fails if no frame is rendered or the expected captions do not appear.
"""
import argparse
import ctypes as c
import os
import sys
import time
from pathlib import Path

EVENT_NONE, EVENT_END_FILE = 0, 7
END_FILE_REASON_ERROR = 4
ERROR_AO_INIT_FAILED = -14
PARAM_API_TYPE, PARAM_BLOCK, PARAM_SW_SIZE, PARAM_SW_FORMAT, PARAM_SW_STRIDE, PARAM_SW_POINTER = 1, 12, 17, 18, 19, 20
UPDATE_FRAME = 1

OPTIONS = {
    "vo": "libmpv",
    "config": "no",
    "terminal": "no",
    "idle": "yes",
    "vd-lavc-threads": "0",
    "cache": "yes",
    "video-sync": "audio",
    "video-timing-offset": "0.05",
    "framedrop": "vo",
    "sws-scaler": "fast-bilinear",
    "sid": "no",
    "sub-auto": "no",
    "sub-visibility": "no",
}


class Event(c.Structure):
    _fields_ = [("id", c.c_int), ("error", c.c_int), ("userdata", c.c_uint64), ("data", c.c_void_p)]


class EndFile(c.Structure):
    _fields_ = [("reason", c.c_int), ("error", c.c_int)]


class RenderParam(c.Structure):
    _fields_ = [("type", c.c_int), ("data", c.c_void_p)]


def load(path):
    lib = c.CDLL(str(path))
    handle, text = c.c_void_p, c.c_char_p
    signatures = {
        "mpv_create": (handle, []),
        "mpv_initialize": (c.c_int, [handle]),
        "mpv_terminate_destroy": (None, [handle]),
        "mpv_error_string": (text, [c.c_int]),
        "mpv_free": (None, [c.c_void_p]),
        "mpv_set_option_string": (c.c_int, [handle, text, text]),
        "mpv_set_property_string": (c.c_int, [handle, text, text]),
        "mpv_get_property_string": (c.c_void_p, [handle, text]),
        "mpv_command": (c.c_int, [handle, c.POINTER(text)]),
        "mpv_wait_event": (c.POINTER(Event), [handle, c.c_double]),
        "mpv_render_context_create": (c.c_int, [c.POINTER(handle), handle, c.POINTER(RenderParam)]),
        "mpv_render_context_update": (c.c_uint64, [handle]),
        "mpv_render_context_render": (c.c_int, [handle, c.POINTER(RenderParam)]),
        "mpv_render_context_report_swap": (None, [handle]),
        "mpv_render_context_free": (None, [handle]),
    }
    for name, (result, arguments) in signatures.items():
        function = getattr(lib, name)
        function.restype, function.argtypes = result, arguments
    return lib


def render_params(*pairs):
    array = (RenderParam * (len(pairs) + 1))()
    for slot, (kind, value) in zip(array, pairs):
        slot.type, slot.data = kind, c.cast(value, c.c_void_p)
    return array


def play(lib, clip, hwdec, size, timeout, log_file, audio):
    def check(code, action):
        if code < 0:
            sys.exit(f"{action} failed: {lib.mpv_error_string(code).decode()}")

    def get(name):
        pointer = lib.mpv_get_property_string(mpv, name.encode())
        if not pointer:
            return None
        value = c.string_at(pointer).decode(errors="replace")
        lib.mpv_free(pointer)
        return value

    mpv = lib.mpv_create()
    if not mpv:
        sys.exit("mpv_create returned null")
    options = {**OPTIONS, "hwdec": hwdec}
    if not audio:
        options["ao"] = "null"
    if log_file:
        options["log-file"] = str(log_file)
    for name, value in options.items():
        check(lib.mpv_set_option_string(mpv, name.encode(), value.encode()), f"option {name}={value}")
    check(lib.mpv_initialize(mpv), "mpv_initialize")

    context = c.c_void_p()
    check(
        lib.mpv_render_context_create(c.byref(context), mpv, render_params((PARAM_API_TYPE, c.c_char_p(b"sw")))),
        "mpv_render_context_create",
    )
    width, height = size
    pixels = c.create_string_buffer(width * height * 4)
    dimensions, stride, block = (c.c_int * 2)(width, height), c.c_size_t(width * 4), c.c_int(1)
    frame = render_params(
        (PARAM_SW_SIZE, dimensions),
        (PARAM_SW_FORMAT, c.c_char_p(b"bgr0")),
        (PARAM_SW_STRIDE, c.pointer(stride)),
        (PARAM_SW_POINTER, pixels),
        (PARAM_BLOCK, c.pointer(block)),
    )

    command = (c.c_char_p * 3)(b"loadfile", os.fsencode(clip), None)
    check(lib.mpv_command(mpv, command), "loadfile")

    frames, decoders, captions, outputs, finished = 0, [], [], [], False
    images = set()
    caption_track = None
    deadline = time.monotonic() + timeout
    while not finished and time.monotonic() < deadline:
        while (event := lib.mpv_wait_event(mpv, 0.005).contents).id != EVENT_NONE:
            if event.id == EVENT_END_FILE:
                end = c.cast(event.data, c.POINTER(EndFile)).contents
                # Without a usable audio output mpv plays the video to its end, then reports this.
                if end.reason == END_FILE_REASON_ERROR and end.error != ERROR_AO_INIT_FAILED:
                    check(end.error, "playback")
                finished = True
        if caption_track is None:
            # mpv only adds the caption track once it has decoded a frame carrying captions.
            for index in range(int(get("track-list/count") or 0)):
                if get(f"track-list/{index}/type") == "sub":
                    caption_track = get(f"track-list/{index}/id")
                    lib.mpv_set_property_string(mpv, b"sid", caption_track.encode())
        if lib.mpv_render_context_update(context) & UPDATE_FRAME:
            check(lib.mpv_render_context_render(context, frame), "render")
            lib.mpv_render_context_report_swap(context)
            frames += 1
            images.add(hash(pixels.raw))
        for seen, name in ((decoders, "hwdec-current"), (captions, "sub-text"), (outputs, "current-ao")):
            value = get(name)
            if value and value not in seen:
                seen.append(value)
    lib.mpv_render_context_free(context)
    lib.mpv_terminate_destroy(mpv)
    if not finished:
        sys.exit(f"playback did not finish within {timeout}s ({frames} frames)")
    return frames, len(images), decoders, captions, outputs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("library", type=Path)
    parser.add_argument("clip", type=Path, nargs="?", default=Path(__file__).with_name("captions.ts"))
    parser.add_argument("--hwdec", default="auto-copy")
    parser.add_argument("--size", default="320x180")
    parser.add_argument("--timeout", type=float, default=30)
    parser.add_argument("--caption", default="HELLO CHAT", help="caption text to require, empty for none")
    parser.add_argument("--expect-decoder", help="required hwdec-current value, 'no' for software")
    parser.add_argument("--audio", action="store_true", help="use the system's audio output instead of none")
    parser.add_argument("--expect-audio", help="audio output mpv must use, 'none' if it must find none")
    parser.add_argument("--log-file", type=Path)
    args = parser.parse_args()

    size = tuple(int(part) for part in args.size.split("x"))
    lib = load(args.library.resolve())
    audio = args.audio or args.expect_audio is not None
    frames, images, decoders, captions, outputs = play(
        lib, args.clip.resolve(), args.hwdec, size, args.timeout, args.log_file, audio
    )
    print(f"frames={frames} distinct={images} hwdec-current={decoders} captions={captions} audio={outputs}")
    if frames == 0:
        sys.exit("no frame was rendered")
    if args.caption and not any(args.caption in text for text in captions):
        sys.exit(f"caption {args.caption!r} was not decoded")
    if args.expect_decoder and decoders[-1:] != [args.expect_decoder]:
        sys.exit(f"expected decoder {args.expect_decoder}, mpv used {decoders}")
    if args.expect_audio and (outputs[-1:] or ["none"]) != [args.expect_audio]:
        sys.exit(f"expected audio output {args.expect_audio}, mpv used {outputs}")


if __name__ == "__main__":
    main()
