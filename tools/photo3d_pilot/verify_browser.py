from pathlib import Path
import os, subprocess, sys, time, urllib.request, struct, zipfile
from playwright.sync_api import sync_playwright
ROOT=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT/"runtime/extras"))
from PIL import Image, ImageOps
from pillow_heif import register_heif_opener
register_heif_opener()
PORT=8792
url=f"http://127.0.0.1:{PORT}/"
server=subprocess.Popen([sys.executable,str(ROOT/"pilot_web.py"),str(PORT)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
try:
    for _ in range(50):
        try:
            with urllib.request.urlopen(url,timeout=1) as r:assert r.status==200
            break
        except OSError:time.sleep(.12)
    with sync_playwright() as pw:
        browser=pw.chromium.launch(executable_path=os.environ.get("CHROMIUM"),args=["--no-sandbox","--use-gl=angle","--use-angle=swiftshader","--enable-unsafe-swiftshader"])
        page=browser.new_page(viewport={"width":412,"height":892},has_touch=True)
        errors=[];offsite=[]
        page.on("pageerror",lambda e: errors.append(str(e)))
        page.on("request",lambda req: offsite.append(req.url) if not req.url.startswith(url) else None)
        page.goto(url)
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        assert page.locator("#camera").get_attribute("capture")=="environment"
        page.get_by_role("button",name="Genera modello").click()
        page.get_by_text("Scegli o scatta una foto",exact=False).wait_for()
        deny=page.request.post(url+"api/foto3d",headers={"Origin":"http://elsewhere.test","Content-Type":"image/jpeg"},data=b"abc")
        assert deny.status==403
        page.locator("#source").set_input_files({"name":"broken.jpg","mimeType":"image/jpeg","buffer":b"not an image"})
        page.get_by_role("button",name="Genera modello").click()
        page.get_by_text("Impossibile elaborare:",exact=False).wait_for(timeout=20000)
        from io import BytesIO
        photo=ImageOps.exif_transpose(Image.open(ROOT/"runtime/code/examples/captured.jpeg")).convert("RGB")
        photo.thumbnail((800,800))
        heic=BytesIO()
        photo.save(heic,format="HEIF",quality=75)
        page.evaluate("""() => {
          window.stages = [];
          new MutationObserver(() => window.stages.push(document.getElementById('status').textContent))
            .observe(document.getElementById('status'), {childList:true});
        }""")
        page.locator("#source").set_input_files({"name":"scatto-s24.heic","mimeType":"","buffer":heic.getvalue()})
        page.locator("#mm").fill("75")
        page.get_by_role("button",name="Genera modello").click()
        page.get_by_text("Bozza 3D pronta",exact=False).wait_for(timeout=120000)
        assert "75 mm" in page.locator("#status").inner_text()
        assert page.locator("#steps").evaluate("(e) => e.value === 4")
        assert any("/4" in value for value in page.evaluate("window.stages"))
        assert page.locator("#cropped").evaluate("(img) => img.complete && img.naturalWidth>0")
        c=page.locator("canvas")
        old=c.screenshot()
        c.press("ArrowRight")
        assert c.screenshot()!=old
        page.locator("canvas").scroll_into_view_if_needed()
        box=c.bounding_box()
        x,y=box["x"]+box["width"]/2,box["y"]+box["height"]/2
        pointer=page.context.new_cdp_session(page)
        old=c.screenshot()
        pointer.send("Input.dispatchTouchEvent",{"type":"touchStart","touchPoints":[{"x":x,"y":y}]})
        pointer.send("Input.dispatchTouchEvent",{"type":"touchMove","touchPoints":[{"x":x+50,"y":y+22}]})
        pointer.send("Input.dispatchTouchEvent",{"type":"touchEnd","touchPoints":[]})
        assert c.screenshot()!=old
        assert not page.get_by_role("link",name="Scarica STL").is_visible()
        page.locator("#reviewed").check()
        with page.expect_download() as ev:page.get_by_role("link",name="Scarica STL").click()
        stl=ev.value.path().read_bytes()
        count=struct.unpack_from("<I",stl,80)[0]
        assert count>100 and len(stl)==84+50*count
        zs=[struct.unpack_from("<f",stl,84+50*i+24+12*j-4)[0] for i in range(count) for j in range(3)]
        assert abs(min(zs))<1e-4 and abs(max(zs)-75)<1e-4,(min(zs),max(zs))
        with page.expect_download() as ev:page.get_by_role("link",name="Scarica GLB a colori").click()
        assert ev.value.path().read_bytes()[:4]==b"glTF"
        with page.expect_download() as ev:page.get_by_role("link",name="Scarica tutto (ZIP)").click()
        with zipfile.ZipFile(ev.value.path()) as archive:
            assert set(archive.namelist())=={"modello.stl","modello-colore.glb","risultato.json","LEGGIMI.txt"}
            assert archive.read("modello.stl")==stl
        assert not errors and not offsite,(errors,offsite)
        page.screenshot(path="Foto3D-HEIC-test.png",full_page=True)
        print(f"PASS: HEIC with no MIME hint, auto mask, progress, responsive upload, WebGL preview, touch and keyboard rotation, STL {count} triangles at 75 mm, GLB, invalid JPEG, origin guard, zero external requests")
finally:
    server.terminate()
    server.wait(timeout=10)
