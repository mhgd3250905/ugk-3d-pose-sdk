"""Place existing voice recordings at exact one-second intervals."""

from argparse import ArgumentParser
from array import array
from pathlib import Path
from subprocess import check_output
from wave import open as open_wave


RATE = 24000
ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / 'packages/ugk_trainer_runtime/assets/countdown'


def spoken_samples(path):
    data = check_output([
        'ffmpeg', '-v', 'error', '-i', str(path), '-ar', str(RATE), '-ac', '1',
        '-f', 's16le', '-',
    ])
    pcm = array('h', data)
    # Find the first audible 5 ms window and retain its complete samples.
    window = RATE // 200
    for start in range(0, len(pcm) - window, window):
        if sum(sample * sample for sample in pcm[start:start + window]) >= window * 180 ** 2:
            return pcm[start:]
    raise ValueError(f'No speech found in {path}')


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('voice_assets', type=Path, help='Directory containing zh/en/n.[123].m4a')
    args = parser.parse_args()
    OUTPUT.mkdir(parents=True, exist_ok=True)
    for lang in ('zh', 'en'):
        track = array('h', [0]) * (RATE * 5 // 2 + RATE // 10)
        for second, number in enumerate((3, 2, 1)):
            voice = spoken_samples(args.voice_assets / lang / f'n.{number}.m4a')
            position = second * RATE
            if len(voice) >= RATE or position + len(voice) > len(track):
                raise ValueError(f'{lang} digit {number} exceeds its slot')
            track[position:position + len(voice)] = voice
        with open_wave(str(OUTPUT / f'{lang}.wav'), 'wb') as output:
            output.setparams((1, 2, RATE, len(track), 'NONE', 'not compressed'))
            output.writeframes(track.tobytes())


if __name__ == '__main__':
    main()
