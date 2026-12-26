"""Prepares the generated Flutter platform folders: Java, permissions and icons."""
import pathlib, re, shutil, sys
from PIL import Image, ImageDraw

root = pathlib.Path(__file__).resolve().parent.parent
logo = Image.open(root / "assets/logo.jpg").convert("RGBA").resize((512, 512))
mask = Image.new("L", logo.size, 0)
ImageDraw.Draw(mask).rounded_rectangle((0, 0, 511, 511), 110, fill=255)
logo.putalpha(mask)
target = sys.argv[1]

if target == "android":
    main = root / "android/app/src/main"
    for old in main.rglob("MainActivity.kt"):
        old.unlink()
    java = main / "java/com/bughead/stin"
    java.mkdir(parents=True, exist_ok=True)
    shutil.copy(root / "android_src/MainActivity.java", java)
    manifest = main / "AndroidManifest.xml"
    text = manifest.read_text()
    names = ["INTERNET", "ACCESS_NETWORK_STATE", "ACCESS_WIFI_STATE", "CHANGE_WIFI_MULTICAST_STATE",
             "CAMERA", "BLUETOOTH", "BLUETOOTH_CONNECT", "MANAGE_EXTERNAL_STORAGE",
             "READ_EXTERNAL_STORAGE", "WRITE_EXTERNAL_STORAGE"]
    perms = "".join(f'    <uses-permission android:name="android.permission.{n}"/>\n' for n in names)
    text = text.replace("<application", perms + "    <application", 1)
    text = re.sub(r'android:label="[^"]*"', 'android:label="STin"', text)
    manifest.write_text(text)
    for folder, size in dict(mdpi=48, hdpi=72, xhdpi=96, xxhdpi=144, xxxhdpi=192).items():
        logo.resize((size, size)).save(main / f"res/mipmap-{folder}/ic_launcher.png")
elif target == "windows":
    logo.save(root / "windows/runner/resources/app_icon.ico",
              sizes=[(16, 16), (32, 32), (48, 48), (256, 256)])
