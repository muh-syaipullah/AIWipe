"""Membuat test/fixtures. Butuh Pillow dan ffmpeg. Jalankan dari akar proyek."""
import os, struct, subprocess, zlib
from PIL import Image, ImageDraw, PngImagePlugin
from PIL.TiffImagePlugin import IFDRational

D = 'test/fixtures'
os.makedirs(D, exist_ok=True)
S = 'RAHASIA'
XMP = f'<x:xmpmeta xmlns:x="adobe:ns:meta/">{S}</x:xmpmeta>'.encode()
im = Image.linear_gradient('L').resize((160, 96)).convert('RGB')
ImageDraw.Draw(im).rectangle((10, 10, 60, 40), fill=(200, 30, 60))
ex = Image.Exif()
ex[0x010F] = S; ex[0x0131] = S; ex[0x0112] = 6
ex.get_ifd(0x8825)[29] = S
exif = ex.tobytes()

def seg(m, d): return bytes([0xFF, m]) + struct.pack('>H', len(d) + 2) + d
def rd(n): return open(f'{D}/{n}', 'rb').read()
def wr(n, b): open(f'{D}/{n}', 'wb').write(b)

for n, prog in (('foto.jpg', False), ('progresif.jpg', True)):
    im.save(f'{D}/{n}', exif=exif, xmp=XMP, comment=S, progressive=prog, quality=90)
    b = rd(n)
    extra = seg(0xEB, b'JP\0\1\0\0\0\1\0\0\0\x40jumbc2pa' + S.encode()) \
          + seg(0xED, b'Photoshop 3.0\0' + S.encode())
    wr(n, b[:2] + extra + b[2:] + S.encode())

i = PngImagePlugin.PngInfo(); i.add_text('parameters', S); i.add_itxt('XML:com.adobe.xmp', XMP.decode())
im.save(f'{D}/gambar.png', pnginfo=i, exif=exif)
b = rd('gambar.png'); d = b'caBX' + b'jumbc2pa' + S.encode()
wr('gambar.png', b[:33] + struct.pack('>I', len(d) - 4) + d + struct.pack('>I', zlib.crc32(d)) + b[33:])

im.save(f'{D}/gambar.webp', exif=exif, xmp=XMP)
b = rd('gambar.webp'); d = b'jumbc2pa' + S.encode(); c = b'C2PA' + struct.pack('<I', len(d)) + d + b'\0' * (len(d) & 1)
wr('gambar.webp', b[:4] + struct.pack('<I', len(b) - 8 + len(c)) + b[8:] + c)
im.save(f'{D}/animasi.webp', save_all=True, append_images=[im.rotate(90)], duration=100, exif=exif, xmp=XMP)
im.save(f'{D}/animasi.gif', save_all=True, append_images=[im.rotate(90)], loop=0, comment=S)
im.save(f'{D}/gambar.avif', exif=exif, xmp=XMP)

def ff(*a): subprocess.run(['ffmpeg', '-v', 'error', '-y', *a], check=True)
SRC = ['-f', 'lavfi', '-i', 'testsrc=s=160x96:r=10:d=2', '-f', 'lavfi', '-i', 'sine=d=2']
M = ['-metadata', f'title={S}', '-metadata', f'comment={S}', '-metadata', f'location=+01.0+002.0/{S}',
     '-metadata', 'creation_time=2026-01-02T03:04:05Z', '-metadata:s:v', f'handler_name={S}', '-metadata:s:v', f'title={S}']
X = ['-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac']
UUID = bytes.fromhex('d8fec3d61b0e483c92975828877ec481')
def box(t, d): return struct.pack('>I', 8 + len(d)) + t + d
def c2pa(n):  # setelah ftyp; hanya untuk file dengan moov di akhir atau terfragmentasi
    wr(n, rd(n) + box(b'uuid', UUID + b'jumbc2pa' + S.encode()))

ff(*SRC, *M, *X, f'{D}/video.mp4'); c2pa('video.mp4')
ff(*SRC, *M, *X, '-movflags', 'use_metadata_tags', f'{D}/video.mov')
ff(*SRC, *M, *X, '-movflags', 'frag_keyframe+empty_moov+default_base_moof', f'{D}/fragmen.mp4'); c2pa('fragmen.mp4')
# Trek teks yang diubah menjadi trek 'meta', meniru GPS iPhone/GoPro.
srt = f'{D}/t.srt'; open(srt, 'w').write(f'1\n00:00:00,000 --> 00:00:01,000\nGPS {S}\n\n2\n00:00:01,000 --> 00:00:02,000\nGPS {S}\n')
ff(*SRC, '-i', srt, '-map', '0', '-map', '1', '-map', '2', *X, '-c:s', 'mov_text', f'{D}/trekgps.mp4'); os.remove(srt)
b = rd('trekgps.mp4'); assert b.count(b'sbtl') == 1; wr('trekgps.mp4', b.replace(b'sbtl', b'meta'))
ff(*SRC, *M, '-c:v', 'libvpx', '-c:a', 'libopus', f'{D}/video.webm')
att = f'{D}/a.txt'; open(att, 'w').write(S)
ff(*SRC, *M, *X, '-attach', att, '-metadata:s:t', 'mimetype=text/plain', f'{D}/video.mkv'); os.remove(att)
ff(*SRC, *M, '-c:v', 'libvpx', '-c:a', 'libopus', '-live', '1', f'{D}/siaran.webm')

# Foto kamera: merek/model/pengaturan boleh dipertahankan, sisanya RAHASIA.
cam = Image.Exif()
cam[0x010F] = 'Motorola'; cam[0x0110] = 'moto uji'; cam[0x0131] = S; cam[0x0112] = 6
cam.get_ifd(0x8769).update({0x829A: IFDRational(1, 100), 0x829D: IFDRational(18, 10), 0x8827: 200, 0x9003: S, 0xA431: S, 0xA434: 'Lensa uji'})
cam.get_ifd(0x8825)[29] = S
for e in ('jpg', 'png', 'webp'):
    im.save(f'{D}/kamera.{e}', exif=cam)
