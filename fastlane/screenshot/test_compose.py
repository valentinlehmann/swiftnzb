import tempfile
import unittest
from pathlib import Path

from PIL import Image, ImageDraw

from compose import compose


class FramingTests(unittest.TestCase):
    def test_only_screen_is_filled(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "result.png"
            # An off-centre screen and a separate transparent cutout above it.
            bezel = Image.new("RGBA", (100, 200))
            draw = ImageDraw.Draw(bezel)
            draw.rectangle((4, 4, 96, 196), "black")
            draw.rectangle((30, 8, 70, 10), (0, 0, 0, 0))
            draw.rounded_rectangle((12, 16, 91, 175), 12, (0, 0, 0, 0))
            shot = Image.new("RGB", (160, 320), "red")
            bg = Image.new("RGB", (180, 240), "white")
            for name, image in [("bezel", bezel), ("shot", shot), ("bg", bg)]:
                image.save(Path(tmp) / f"{name}.png")
            compose(Path(tmp)/"shot.png", Path(tmp)/"bezel.png", Path(tmp)/"bg.png", out, 1, -1,
                    output_size=(100, 200))
            with Image.open(out) as result:
                self.assertEqual(result.mode, "RGB")
                self.assertEqual(result.size, (100, 200))
                self.assertEqual(result.getpixel((50, 80)), (255, 0, 0))
                self.assertEqual(result.getpixel((12, 16)), (0, 0, 0))
                self.assertEqual(result.getpixel((50, 9)), (255, 255, 255))
                self.assertEqual(result.getpixel((0, 0)), (255, 255, 255))
