#!/usr/bin/env python3
"""Record the watch demo tour and composite it into the Apple Watch Ultra bezel that ships with Xcode.

    ml/.venv/bin/python tools/record_watch_demo.py <watch-udid> [output.mp4]

Needs ffmpeg and Pillow, a booted watch simulator and a built watch app.
"""
import json
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
BUNDLE = "com.cardiosense.research.watchkitapp"
CHROME = Path("/Library/Developer/DeviceKit/Chrome/watch6.devicechrome/Contents/Resources")
TYPE = Path("/Library/Developer/CoreSimulator/Profiles/DeviceTypes/Apple Watch Ultra 4 (49mm).simdevicetype/Contents/Resources")
W, H = 1080, 1350
SCALE = 1.45                       # bezel units (= screen pixels) to video pixels
SCREEN = (62, 33.5, 422, 514)      # glass rectangle inside WatchComposite.pdf


def run(*args):
    subprocess.run(args, check=True, capture_output=True)


def pdf(path, scale, work):
    """Rasterise one PDF page with CoreGraphics, keeping transparency."""
    tool = work / "pdfrender"
    if not tool.exists():
        (work / "r.swift").write_text('''import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers
let a = CommandLine.arguments
let page = CGPDFDocument(URL(fileURLWithPath: a[1]) as CFURL)!.page(at: 1)!
let box = page.getBoxRect(.mediaBox)
let s = CGFloat(Double(a[3])!)
let ctx = CGContext(data: nil, width: Int((box.width * s).rounded()), height: Int((box.height * s).rounded()), bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.scaleBy(x: s, y: s)
ctx.drawPDFPage(page)
let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[2]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d, ctx.makeImage()!, nil)
CGImageDestinationFinalize(d)
''')
        run("swiftc", "-O", str(work / "r.swift"), "-o", str(tool))
    out = work / (path.stem.replace(" ", "_") + ".png")
    run(str(tool), str(path), str(out), str(scale))
    return Image.open(out).convert("RGBA")


def font(size, bold=False):
    f = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", size)
    f.set_variation_by_name("Bold" if bold else "Regular")
    return f


def strap(draw_on, x0, y0, x1, y1):
    """A simple woven band so the frame reads as a worn watch."""
    band = Image.new("RGBA", draw_on.size)
    d = ImageDraw.Draw(band)
    d.rounded_rectangle((x0, y0, x1, y1), 46, fill=(214, 96, 34, 255))
    for y in range(int(y0) + 16, int(y1) - 10, 18):
        d.line((x0 + 14, y, x1 - 14, y), fill=(176, 74, 22, 255), width=5)
    for x in (x0 + 34, x1 - 34):
        d.line((x, y0 + 8, x, y1 - 8), fill=(240, 138, 70, 255), width=6)
    draw_on.alpha_composite(band)


def background(work):
    canvas = Image.new("RGBA", (W, H))
    d = ImageDraw.Draw(canvas)
    for y in range(H):
        v = int(30 - 18 * y / H)
        d.line((0, y, W, y), fill=(v, v, v + 6, 255))
    comp = pdf(CHROME / "WatchComposite.pdf", SCALE, work)
    ox, oy = (W - comp.width) // 2, 235
    strap(canvas, ox + comp.width * 0.19, -80, ox + comp.width * 0.81, oy + 60)
    strap(canvas, ox + comp.width * 0.19, oy + comp.height - 60, ox + comp.width * 0.81, oy + comp.height + 190)
    for name, x, y in (("DigitalCrown", 508, 180), ("SideButton", 515, 318)):
        canvas.alpha_composite(pdf(CHROME / f"{name}.pdf", SCALE, work), (ox + int(x * SCALE), oy + int(y * SCALE)))
    canvas.alpha_composite(comp, (ox, oy))
    action = pdf(CHROME / "StingButton.pdf", SCALE, work)
    canvas.alpha_composite(action, (ox + int(24 * SCALE), oy + int(215 * SCALE)))
    d = ImageDraw.Draw(canvas)
    d.text((W / 2, 58), "CardioSense AI", font=font(54, True), fill="white", anchor="mm")
    d.text((W / 2, 112), "Apple Watch · hypertension research demonstrator", font=font(30), fill=(190, 190, 200), anchor="mm")
    d.text((W / 2, H - 44), "Simulator recording · synthetic data · research use only · not a medical device",
           font=font(25), fill=(255, 170, 70), anchor="mm")
    path = work / "background.png"
    canvas.save(path)
    glass = (ox + round(SCREEN[0] * SCALE), oy + round(SCREEN[1] * SCALE), round(SCREEN[2] * SCALE), round(SCREEN[3] * SCALE))
    return path, glass


def caption(text, work, i):
    img = Image.new("RGBA", (W, 96))
    d = ImageDraw.Draw(img)
    f = font(36, True)
    width = d.textlength(text, font=f) + 64
    d.rounded_rectangle(((W - width) / 2, 10, (W + width) / 2, 86), 38, fill=(255, 45, 85, 235))
    d.text((W / 2, 48), text, font=f, fill="white", anchor="mm")
    path = work / f"caption{i}.png"
    img.save(path)
    return path


class Dropped(Exception):
    """The simulator recorder produced no frame for some segments."""


def record(udid, work):
    subprocess.run(["xcrun", "simctl", "terminate", udid, BUNDLE], capture_output=True)
    run("xcrun", "simctl", "install", udid, str(ROOT / "build/Build/Products/Debug-watchsimulator/CardioSenseWatch.app"))
    data = Path(subprocess.run(["xcrun", "simctl", "get_app_container", udid, BUNDLE, "data"],
                               check=True, capture_output=True, text=True).stdout.strip())
    marks_file = data / "Documents/tour.json"
    marks_file.unlink(missing_ok=True)
    raw = work / "screen.mov"
    recorder = subprocess.Popen(["xcrun", "simctl", "io", udid, "recordVideo", "--codec", "h264", "--force", str(raw)],
                                stderr=subprocess.PIPE, text=True)
    while "Recording started" not in (line := recorder.stderr.readline()):
        if not line:
            raise SystemExit("recording did not start")
    try:
        run("xcrun", "simctl", "launch", udid, BUNDLE, "-demoTour", "YES", "-consented", "NO", "-page", "0")
        deadline = time.time() + 600
        while time.time() < deadline:
            time.sleep(2)
            if marks_file.exists() and '"end"' in marks_file.read_text():
                break
        else:
            raise SystemExit("demo tour did not finish")
        time.sleep(1)
    finally:
        recorder.send_signal(signal.SIGINT)
        recorder.wait(timeout=120)
    # The simulator recorder is variable-rate; make it constant before reading or compositing.
    steady = work / "steady.mp4"
    run("ffmpeg", "-y", "-i", str(raw), "-vf", "fps=30", "-c:v", "libx264", "-crf", "16", "-pix_fmt", "yuv420p", str(steady))
    return steady, segments(steady, json.loads(marks_file.read_text()), work)


def segments(video, captions, work):
    """Read the five binary squares of every frame. Returns [(start, end, caption)]."""
    bits = work / "marker.gray"
    run("ffmpeg", "-y", "-i", str(video), "-vf", "crop=40:8:0:0,scale=5:1:flags=area,format=gray", "-f", "rawvideo", str(bits))
    data = bits.read_bytes()
    starts = {}
    for frame in range(len(data) // 5):
        number = sum(1 << k for k in range(5) if data[frame * 5 + k] > 128)
        last = max(starts, default=0)
        if last < number <= min(last + 2, len(captions)):  # a stray bright frame cannot jump ahead
            starts[number] = frame / 30
    missing = [captions[n - 1] for n in range(1, len(captions) + 1) if n not in starts]
    if missing:
        raise Dropped(missing)
    order = sorted(starts)
    return [(starts[n], starts[m], captions[n - 1]) for n, m in zip(order, order[1:])]


def main():
    udid = sys.argv[1]
    output = Path(sys.argv[2] if len(sys.argv) > 2 else Path.home() / "Desktop/CardioSense_Watch_Demo.mp4")
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        bg, (gx, gy, gw, gh) = background(work)
        for attempt in range(1, 5):
            try:
                raw, marks = record(udid, work)
                break
            except Dropped as e:
                print(f"attempt {attempt}: recorder skipped {e.args[0]}", flush=True)
        else:
            raise SystemExit("could not capture every segment; close other heavy apps and retry")
        mask_rgba = pdf(next(TYPE.glob("*-*.pdf")), 1, work)
        mask = work / "mask.png"
        mask_rgba.getchannel("A").resize((gw, gh)).save(mask)
        start, end = marks[0][0], marks[-1][1]
        inputs = ["-loop", "1", "-framerate", "30", "-i", str(bg), "-i", str(raw), "-loop", "1", "-framerate", "30", "-i", str(mask)]
        chain = [f"[1:v]scale={gw}:{gh}:flags=lanczos,tpad=stop_mode=clone:stop_duration=600,format=rgba[s]",
                 "[2:v]format=gray[m]", "[s][m]alphamerge[glass]", f"[0:v][glass]overlay={gx}:{gy}[v0]"]
        for i, (a, b, text) in enumerate(marks):
            inputs += ["-loop", "1", "-framerate", "30", "-i", str(caption(text, work, i))]
            chain.append(f"[v{i}][{3 + i}:v]overlay=0:150:enable='between(t,{a:.2f},{b - 0.01:.2f})'[v{i + 1}]")
        chain.append(f"[v{len(marks)}]trim=start={start:.2f}:end={end:.2f},setpts=PTS-STARTPTS,format=yuv420p[out]")
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", *inputs, "-filter_complex", ";".join(chain), "-map", "[out]",
                        "-c:v", "libx264", "-preset", "medium", "-crf", "21", "-movflags", "+faststart", str(output)], check=True)
    print(f"{output}  {end - start:.1f} s  {len(marks)} segments")
    for a, b, text in marks:
        print(f"{(a + b) / 2 - start:6.1f}  {text}")


if __name__ == "__main__":
    main()
