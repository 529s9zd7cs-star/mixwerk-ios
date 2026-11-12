# Creates the MIXWERK app icon and splash screen (club look: pink vinyl, cyan accent)
import os
from PIL import Image, ImageDraw, ImageFilter

os.makedirs("assets", exist_ok=True)
S = 1024
img = Image.new("RGB", (S, S), (10, 10, 14))
glow = Image.new("RGB", (S, S), (0, 0, 0))
ImageDraw.Draw(glow).ellipse((150, 150, 874, 874), fill=(255, 46, 136))
img = Image.blend(img, glow.filter(ImageFilter.GaussianBlur(90)), 0.35)
d = ImageDraw.Draw(img)
d.ellipse((200, 200, 824, 824), fill=(18, 18, 24), outline=(255, 46, 136), width=18)
for r in range(250, 400, 28):
    d.ellipse((512 - r, 512 - r, 512 + r, 512 + r), outline=(40, 40, 52), width=4)
d.ellipse((392, 392, 632, 632), fill=(255, 46, 136))
d.ellipse((492, 492, 532, 532), fill=(10, 10, 14))
d.arc((170, 170, 854, 854), start=200, end=290, fill=(46, 230, 255), width=14)
img.save("assets/icon-only.png")
img.save("assets/icon.png")
splash = Image.new("RGB", (2732, 2732), (10, 10, 14))
splash.paste(img.resize((900, 900)), (916, 916))
splash.save("assets/splash.png")
splash.save("assets/splash-dark.png")
print("icons ok")
