#!/usr/bin/env python3
"""macOS · Affiche le port à passer dans TEST_RUNNER_SQ_COMMUNITY_QA_PORT.
Sans argument, dix aplats distincts remplacent les images de démonstration.
"""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from struct import pack
import subprocess
from tempfile import TemporaryDirectory
import zlib


def color_sheet(path, colors):
    """Planche PNG RVB de deux rangées aux mêmes dimensions que les photos."""
    def chunk(tag, data):
        return pack('>I', len(data)) + tag + data + pack('>I', zlib.crc32(tag + data))

    columns = len(colors) // 2
    cells = [bytes.fromhex(color) * (1536 // columns) for color in colors]
    pixels = b''.join((b'\0' + b''.join(cells[i:i + columns])) * 512 for i in (0, columns))
    header = pack('>2I5B', 1536, 1024, 8, 2, 0, 0, 0)
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header)
                     + chunk(b'IDAT', zlib.compress(pixels)) + chunk(b'IEND', b''))


def images(directory):
    """Découpe les deux planches en mémoire de service. Aucun répertoire n'est exposé."""
    result = {}
    with TemporaryDirectory() as cache:
        if directory is None:
            directory = Path(cache)
            color_sheet(directory / 'photos.png', ['D46640', '835ABC', '2065BD', '15917E'])
            color_sheet(directory / 'faces.png', ['A8123A', '247980', '5353A3', 'A66916', '548851', '825674'])
        for name, columns, width in [('photos', 2, 768), ('faces', 3, 512)]:
            source = directory / (name + '.png')
            for n in range(2 * columns):
                row, column = divmod(n, columns)
                target = Path(cache) / f'{name}-{n}.jpg'
                # Bord de 1 px retiré de chaque côté. sips interprète un décalage
                # horizontal nul comme un recadrage centré sur certaines versions.
                subprocess.run([
                    'sips', '--cropToHeightWidth', '510', str(width - 2), '--cropOffset',
                    str(row * 512 + 1), str(column * width + 1), '--setProperty', 'format', 'jpeg',
                    '--setProperty', 'formatOptions', '91', str(source), '--out', str(target)
                ], check=True, stdout=subprocess.DEVNULL)
                result['/' + target.name] = target.read_bytes()
    if len(set(result.values())) != 10:
        raise ValueError('Découpe incorrecte des planches')
    return result


class Pictures(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        image = self.server.images.get(self.path)
        if image is None:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'image/jpeg')
        self.send_header('Content-Length', str(len(image)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(image)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path, nargs='?',
                        help='Dossier de photos.png (2 × 2) et faces.png (3 × 2), 1536 × 1024 px')
    files = images(parser.parse_args().folder)
    with ThreadingHTTPServer(('127.0.0.1', 0), Pictures) as server:
        server.images = files
        print(server.server_port, flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
