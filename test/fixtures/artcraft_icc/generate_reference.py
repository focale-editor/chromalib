"""Regenerate color oracles with Pillow==13.0.0 and its Little CMS backend."""

import json
from pathlib import Path

from PIL import Image, ImageCms, __version__

ROOT = Path(__file__).resolve().parent
SAMPLES = {
    'RGB': [(0, 0, 0), (128, 64, 32), (255, 255, 255)],
    'L': [0, 128, 255],
    'CMYK': [(0, 0, 0, 255), (64, 128, 192, 32), (0, 0, 0, 0)],
}


def main():
    assert __version__ == '13.0.0'
    manifest = json.loads((ROOT / 'manifest.json').read_text())
    entries = {}
    for entry in manifest['files']:
        path = ROOT / entry['path']
        mode = {'RGB': 'RGB', 'GRAY': 'L', 'CMYK': 'CMYK'}[entry['colorSpace']]
        source = Image.new(mode, (3, 1))
        source.putdata(SAMPLES[mode])
        result = ImageCms.profileToProfile(source, str(path), ImageCms.createProfile('sRGB'),
                    outputMode='RGB', renderingIntent=ImageCms.Intent.RELATIVE_COLORIMETRIC)
        entries[entry['path']] = dict(description=ImageCms.getProfileDescription(str(path)).strip(),
            input=list(source.tobytes()), rgb=list(result.tobytes()))
    (ROOT / 'reference.json').write_text(json.dumps(dict(
        generator=f'Pillow=={__version__}; Little CMS {ImageCms.core.littlecms_version}',
        intent='relativeColorimetric', blackPointCompensation=False, files=entries), indent=2)+'\n')


if __name__ == '__main__':
    main()
