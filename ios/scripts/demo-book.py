"""Writes a small EPUB with one chapter, for the photograph of the reader."""
import sys, zipfile

lines = ["The harbor was quiet before sunrise, and only the gulls were awake.",
         "Mara untied the small boat and listened to the water against the wood.",
         "Far out, a single light moved along the horizon. She counted to ten and it was gone.",
         "Nobody in the village would believe her, so she decided to write it down."] * 10
page = "<html xmlns='http://www.w3.org/1999/xhtml'><head><title>x</title></head><body><h1>The Light</h1>%s</body></html>"
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
    z.writestr("META-INF/container.xml", "<container><rootfiles><rootfile full-path='b.opf'/></rootfiles></container>")
    z.writestr("b.opf", "<package xmlns:dc='x'><metadata><dc:title>Demo</dc:title></metadata><manifest><item id='a' href='a.xhtml'/>"
               "<item id='n' href='t.ncx'/></manifest><spine><itemref idref='a'/></spine></package>")
    z.writestr("t.ncx", "<ncx><navMap><navPoint><navLabel><text>The Light</text></navLabel><content src='a.xhtml'/></navPoint></navMap></ncx>")
    z.writestr("a.xhtml", page % "".join("<p>%s</p>" % l for l in lines))
