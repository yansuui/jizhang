"""Portable WCAG checks of literal iOS palette tokens (no Apple SDK required).

This checks the shipped sRGB values, not SwiftUI rendering or XCTest execution.
Run: python clients/ios/scripts/verify_palette.py
"""
from pathlib import Path
import re
import unittest

SOURCE = Path(__file__).resolve().parents[1] / "Shared" / "AppTheme.swift"
COLOR = re.compile(r"Color\(red: ([\d.]+), green: ([\d.]+), blue: ([\d.]+)\)|Color\.(white|black)")


def colors(expression):
    return [tuple(map(float, match[:3])) if match[0] else ((1, 1, 1) if match[3] == "white" else (0, 0, 0))
            for match in COLOR.findall(expression)]


def token(block, name, dark):
    declaration = re.search(r"let " + re.escape(name) + r" = (.*?)(?=\n\s*(?:let|switch|return)|$)", block, re.S)
    if not declaration:
        raise ValueError(f"Missing palette token {name}")
    values = colors(declaration[1])
    return values[0 if dark or len(values) == 1 else 1]


def luminance(color):
    linear = [value / 12.92 if value <= 0.04045 else ((value + 0.055) / 1.055) ** 2.4 for value in color]
    return sum(value * weight for value, weight in zip(linear, (0.2126, 0.7152, 0.0722)))


def contrast(foreground, background):
    low, high = sorted((luminance(foreground), luminance(background)))
    return (high + 0.05) / (low + 0.05)


class PaletteContrastTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = SOURCE.read_text(encoding="utf-8")
        body = source[source.index("static func make("):]
        cls.common = body[:body.index("switch preset")]
        cls.presets = dict(re.findall(r"case \.(\w+):(.*?)(?=\n        case|\n        }\n    })", body, re.S))
        if len(cls.presets) != 6:
            raise ValueError("Expected all six palette definitions")

    def test_semantic_text_remains_readable_on_cards_and_elevated_rows(self):
        for dark in (False, True):
            for foreground in ("incomeTint", "expenseTint", "warningTint"):
                for background in ("cardSurface", "elevatedRow"):
                    with self.subTest(dark=dark, foreground=foreground, background=background):
                        self.assertGreaterEqual(contrast(token(self.common, foreground, dark), token(self.common, background, dark)), 4.5)

    def test_highlight_indicators_do_not_disappear_into_tracks(self):
        for preset, block in self.presets.items():
            for dark in (False, True):
                for background in ("canvas", "elevatedRow"):
                    with self.subTest(preset=preset, dark=dark, background=background):
                        self.assertGreaterEqual(contrast(token(block, "highlight", dark), token(self.common, background, dark)), 3.0)

    def test_action_text_remains_readable_in_every_theme(self):
        for preset, block in self.presets.items():
            for dark in (False, True):
                with self.subTest(preset=preset, dark=dark):
                    self.assertGreaterEqual(contrast(token(self.common, "onAccent", dark), token(block, "accent", dark)), 4.5)
                    self.assertGreaterEqual(contrast(token(self.common, "onDestructive", dark), token(self.common, "destructiveFill", dark)), 4.5)
                    self.assertGreaterEqual(contrast(token(self.common, "pillActiveForeground", dark), token(self.common, "pillActiveBackground", dark)), 4.5)

    def test_accent_text_on_translucent_chips(self):
        for preset, block in self.presets.items():
            opacity = re.search(r"accentSoft: accent\.opacity\(dark \? ([\d.]+) : ([\d.]+)\)", block)
            self.assertIsNotNone(opacity, f"Missing accentSoft opacity for {preset}")
            for dark in (False, True):
                alpha = float(opacity[1 if dark else 2])
                ink = token(block, "accent", dark)
                for surface in ("cardSurface", "canvas", "elevatedRow"):
                    base = token(self.common, surface, dark)
                    fill = tuple(a * alpha + b * (1 - alpha) for a, b in zip(ink, base))
                    with self.subTest(preset=preset, dark=dark, surface=surface):
                        self.assertGreaterEqual(contrast(ink, fill), 4.5)

    def test_graphite_primary_chart_tone_is_visible_in_dark_mode(self):
        chart = re.search(r"chartPalette: \[(.*?)\]", self.presets["graphite"], re.S)[1]
        self.assertGreaterEqual(contrast(colors(chart)[0], token(self.common, "cardSurface", True)), 3.0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
