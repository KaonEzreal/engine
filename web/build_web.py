"""web/src 의 소스를 합쳐 저장소 루트 index.html 을 만든다.  사용: python web/build_web.py"""
import base64
import io
import pathlib

root = pathlib.Path(__file__).resolve().parent
src = root / "src"


def cut(s):
    return s[:s.index("if (typeof module")] if "if (typeof module" in s else s


def read(name):
    return (src / name).read_text(encoding="utf-8")


js = cut(read("synth.js")) + "\n" + cut(read("imu.js")) + "\n" + read("app.js")

icon = ""
try:
    from PIL import Image, ImageDraw
    im = Image.new("RGB", (180, 180), "#0e1014")
    d = ImageDraw.Draw(im)
    d.arc((25, 35, 155, 165), 150, 390, fill="#2a2f38", width=14)
    d.arc((25, 35, 155, 165), 150, 300, fill="#ff453a", width=14)
    d.line((90, 100, 128, 62), fill="#ffffff", width=8)
    d.ellipse((80, 90, 100, 110), fill="#ffffff")
    b = io.BytesIO()
    im.save(b, "PNG")
    icon = "data:image/png;base64," + base64.b64encode(b.getvalue()).decode()
except ImportError:
    pass

t = read("template.html")
t = t.replace("<script>\n__SCRIPT__", '<script type="text/worklet" id="wk">\n__WORKLET__\n</script>\n<script>\n__SCRIPT__')
html = t.replace("__ICON__", icon).replace("__WORKLET__", read("worklet.js")).replace("__SCRIPT__", js)
(root.parent / "index.html").write_text(html, encoding="utf-8")
print("index.html 생성 완료")
