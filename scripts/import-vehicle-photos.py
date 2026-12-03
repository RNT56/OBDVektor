#!/usr/bin/env python3
"""Import attributed model-family photographs from Wikidata and Commons.

Wikidata resolves an exact family label/alias and supplies non-deprecated P18
statements. Commons supplies the file, creator, source and reuse license.
Queries contain curated public make and model names.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
import hashlib
from html import unescape
from html.parser import HTMLParser
import json
from pathlib import Path
import re
import subprocess
import threading
import time
import unicodedata
from urllib.parse import urlencode, urlparse

ROOT = Path(__file__).resolve().parents[1]
WIKIDATA = 'https://www.wikidata.org/w/api.php'
COMMONS = 'https://commons.wikimedia.org/w/api.php'
ALLOWED_HOSTS = {'www.wikidata.org', 'commons.wikimedia.org', 'upload.wikimedia.org', 'thumb.wikimedia.org'}
ALLOWED_LICENSES = {
    'https://creativecommons.org/publicdomain/zero/1.0/': 'CC0 1.0',
    **{f'https://creativecommons.org/licenses/{kind}/{version}/': f'CC {label} {version}'
       for kind, label in [('by', 'BY'), ('by-sa', 'BY-SA')]
       for version in ['2.0', '2.5', '3.0', '4.0']},
}
PUBLIC_DOMAIN = 'https://creativecommons.org/publicdomain/mark/1.0/'
REJECTED_MEDIA = re.compile(r'\b(render|rendering|illustration|drawing|sketch|blueprint|logo|diagram|scale model|toy car|computer.generated)\b', re.I)


def normalized(value):
    return ''.join(character for character in unicodedata.normalize('NFKD', value).casefold()
                   if character.isalnum() and not unicodedata.combining(character))


class PlainText(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.parts = []
        self.links = []

    def handle_data(self, data):
        self.parts.append(data)

    def handle_starttag(self, tag, attrs):
        if tag in {'p', 'br', 'div', 'li'}:
            self.parts.append(' ')
        if tag == 'a':
            for name, value in attrs:
                if name == 'href' and value:
                    if value.startswith('//'):
                        value = 'https:' + value
                    if value.startswith(('https://', 'http://')):
                        self.links.append(value.replace('http://', 'https://', 1))


def plaintext(value):
    parser = PlainText()
    parser.feed(value or '')
    return re.sub(r'\s+', ' ', unescape(''.join(parser.parts))).strip(), parser.links


class Fetcher:
    def __init__(self, cache, contact):
        self.cache = cache
        cache.mkdir(parents=True, exist_ok=True)
        self.user_agent = 'VectorVehicleCatalog/1.0 (macOS vehicle library; Wikimedia Commons attribution)'
        if contact:
            self.user_agent += ' (' + contact + ')'
        self.lock = threading.Lock()
        self.last_request = {}
        self.blocked_until = 0.0

    def fetch(self, url, suffix='.json'):
        parsed = urlparse(url)
        if parsed.scheme != 'https' or parsed.hostname not in ALLOWED_HOSTS:
            raise ValueError(f'Untrusted source URL: {url}')
        path = self.cache / (hashlib.sha256(url.encode()).hexdigest() + suffix)
        if path.is_file() and path.stat().st_size:
            return path
        # Stay below the anonymous API allowance. Media thumbnails have a
        # separate, conservative one-per-second download queue.
        bucket = 'api' if parsed.path.endswith('/api.php') else 'media'
        interval = 7.6 if bucket == 'api' else 1.1
        with self.lock:
            delay = max(self.blocked_until - time.monotonic(),
                        interval - (time.monotonic() - self.last_request.get(bucket, 0)))
            if delay > 0:
                time.sleep(delay)
            self.last_request[bucket] = time.monotonic()
        temporary = path.with_suffix(path.suffix + '.partial')
        headers = temporary.with_suffix('.headers')
        for attempt in range(5):
            result = subprocess.run([
                'curl', '--silent', '--show-error', '--location',
                '--proto', '=https', '--proto-redir', '=https', '--max-redirs', '3',
                '--max-time', '80', '--max-filesize', '12000000',
                '--user-agent', self.user_agent, '--dump-header', str(headers),
                '--write-out', '%{http_code}', '--output', str(temporary), url,
            ], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            status = int(result.stdout.decode().strip())
            if status == 200:
                temporary.replace(path)
                return path
            if status not in {429, 500, 502, 503, 504}:
                raise ValueError(f'HTTP {status} from {parsed.hostname}')
            retry_after = re.findall(r'(?im)^retry-after:\s*(.+)', headers.read_text())
            server_delay = 0
            if retry_after:
                token = retry_after[-1].strip()
                if token.isdigit():
                    server_delay = int(token)
                else:
                    try:
                        server_delay = max(0, int((parsedate_to_datetime(token) - datetime.now(timezone.utc)).total_seconds()) + 1)
                    except (ValueError, TypeError):
                        pass
            delay = max(server_delay, 60 if status == 429 else 5 * (2 ** attempt))
            print(f'HTTP {status}: respecting {delay}s server cooldown', flush=True)
            with self.lock:
                self.blocked_until = max(self.blocked_until, time.monotonic() + delay)
            time.sleep(delay)
        raise ValueError(f'HTTP {status} remained unavailable')

    def api(self, endpoint, parameters):
        url = endpoint + '?' + urlencode({'format': 'json', 'maxlag': '5', **parameters})
        for attempt in range(4):
            path = self.fetch(url)
            data = json.loads(path.read_text())
            if 'error' not in data:
                return data
            if data['error'].get('code') in {'maxlag', 'ratelimited', 'readonly'}:
                path.unlink(missing_ok=True)
                time.sleep(5 * (attempt + 1))
            else:
                raise ValueError(data['error'])
        raise ValueError('Wikimedia API remained unavailable')


def image_statements(entity):
    statements = [statement for statement in entity.get('claims', {}).get('P18', [])
                  if statement.get('rank') != 'deprecated'
                  and statement.get('mainsnak', {}).get('snaktype') == 'value']
    statements.sort(key=lambda statement: statement.get('rank') != 'preferred')
    result = []
    for statement in statements:
        filename = statement['mainsnak']['datavalue']['value']
        if not filename.lower().endswith(('.jpg', '.jpeg', '.png')) or REJECTED_MEDIA.search(filename):
            continue
        result.append({'filename': filename, 'statementID': statement['id'], 'rank': statement['rank'],
                       'qualifiers': statement.get('qualifiers', {})})
    return result


def licensed_file(page):
    if page.get('imagerepository') != 'local':
        return None
    info = next(iter(page.get('imageinfo', [])), {})
    if info.get('mime') not in {'image/jpeg', 'image/png'}:
        return None
    if not (info.get('width', 0) >= 500 and info.get('height', 0) >= 220):
        return None
    metadata = info.get('extmetadata', {})
    def value(key):
        return metadata.get(key, {}).get('value', '')
    license_url = value('LicenseUrl').replace('http://', 'https://', 1)
    if license_url and not license_url.endswith('/'):
        license_url += '/'
    short_license = plaintext(value('LicenseShortName'))[0]
    license_parts = urlparse(license_url)
    creative_commons = re.fullmatch(r'/licenses/(by|by-sa)/(1\.0|2\.0|2\.5|3\.0|4\.0)/(?:([a-z]{2})/)?(?:deed(?:\.[a-z-]+)?/?)?', license_parts.path)
    public_domain = re.fullmatch(r'/publicdomain/(zero|mark)/1\.0/(?:deed(?:\.[a-z-]+)?/?)?', license_parts.path)
    if license_parts.hostname == 'creativecommons.org' and public_domain and public_domain[1] == 'zero':
        license_name, license_url = 'CC0 1.0', 'https://creativecommons.org/publicdomain/zero/1.0/'
    elif license_parts.hostname == 'creativecommons.org' and public_domain and public_domain[1] == 'mark' and value('Copyrighted') == 'False':
        license_name, license_url = 'Public domain', PUBLIC_DOMAIN
    elif license_parts.hostname == 'creativecommons.org' and creative_commons:
        kind, version, jurisdiction = creative_commons.groups()
        license_name = 'CC ' + ('BY-SA' if kind == 'by-sa' else 'BY') + ' ' + version
        if jurisdiction:
            license_name += ' ' + jurisdiction.upper()
        license_url = 'https://creativecommons.org/licenses/' + kind + '/' + version + '/' + (jurisdiction + '/' if jurisdiction else '')
    elif license_url in ALLOWED_LICENSES:
        license_name = ALLOWED_LICENSES[license_url]
    elif short_license == 'CC0' and value('Copyrighted') == 'False':
        license_name, license_url = 'CC0 1.0', 'https://creativecommons.org/publicdomain/zero/1.0/'
    elif short_license == 'Public domain' and value('Copyrighted') == 'False':
        license_name, license_url = 'Public domain', PUBLIC_DOMAIN
    else:
        return None
    artist, artist_links = plaintext(value('Artist'))
    attribution, attribution_links = plaintext(value('Attribution'))
    credit, _ = plaintext(value('Credit'))
    description, _ = plaintext(value('ImageDescription'))
    restrictions, _ = plaintext(value('Restrictions'))
    categories = value('Categories')
    if not artist or REJECTED_MEDIA.search(description) or 'noncommercial' in restrictions.lower() or re.search(r'scale models|die-cast|toy cars', categories, re.I):
        return None
    download = info.get('thumburl', '')
    if urlparse(download).hostname not in {'upload.wikimedia.org', 'thumb.wikimedia.org'} or not download.startswith('https://'):
        return None
    source_url = info.get('descriptionurl', '')
    if urlparse(source_url).hostname != 'commons.wikimedia.org':
        return None
    return {
        'commonsTitle': page['title'], 'commonsPageID': page['pageid'],
        'sourceURL': source_url, 'downloadURL': download,
        'originalURL': info['url'], 'license': license_name, 'licenseURL': license_url,
        'artist': artist, 'artistURLs': artist_links, 'attribution': attribution,
        'attributionURLs': attribution_links, 'credit': credit,
        'description': description, 'restrictions': restrictions,
        'sourceWidth': info['width'], 'sourceHeight': info['height'],
        'sourceSHA1': info.get('sha1', ''), 'sourceTimestamp': info.get('timestamp', ''),
        'attributionRequired': value('AttributionRequired') == 'true',
        'copyrighted': value('Copyrighted'),
    }


def write_photo(fetcher, record, resource_dir):
    source = fetcher.fetch(record['downloadURL'], '.image')
    resource = 'vehicle-family-' + record['entityID'].lower()
    destination = resource_dir / (resource + '.jpg')
    subprocess.run(['sips', '-s', 'format', 'jpeg', '-s', 'formatOptions', '72', '-Z', '640',
                    str(source), '--out', str(destination)], check=True, capture_output=True)
    record['resource'] = resource
    record['sha256'] = hashlib.sha256(destination.read_bytes()).hexdigest()
    record['modifications'] = 'Resized to fit 640 pixels and recompressed as JPEG.'
    return record


def batches(values, size):
    for start in range(0, len(values), size):
        yield values[start:start + size]


def resolve_batched_families(fetcher, seeds):
    resolved, excluded, entities = [], [], {}
    for group in batches(seeds, 40):
        titles = [seed.get('query', seed['make'] + ' ' + seed['model']) for seed in group]
        data = fetcher.api(WIKIDATA, {
            'action': 'wbgetentities', 'sites': 'enwiki', 'titles': '|'.join(titles),
            'props': 'claims|labels|descriptions|sitelinks', 'languages': 'en|de',
            'sitefilter': 'enwiki', 'redirects': 'yes'
        })
        by_title = {}
        for entity in data.get('entities', {}).values():
            title = entity.get('sitelinks', {}).get('enwiki', {}).get('title', '')
            if title and entity.get('claims'):
                by_title[normalized(title)] = entity
        for seed, title in zip(group, titles):
            entity = by_title.get(normalized(title))
            if entity:
                entities[entity['id']] = entity
                resolved.append({**seed, 'entityID': entity['id']})
            else:
                excluded.append({'make': seed['make'], 'model': seed['model'],
                                 'reason': 'No exact canonical enwiki family sitelink'})
        print(f'Bulk Wikidata: {len(resolved)} canonical families resolved, {len(excluded)} excluded', flush=True)
    return resolved, excluded, entities


def cached_commons_pages(cache):
    pages = {}
    for path in cache.glob('*.json'):
        try:
            data = json.loads(path.read_text())
            if not isinstance(data, dict):
                continue
            for page in data.get('query', {}).get('pages', {}).values():
                if page.get('title', '').startswith('File:'):
                    pages[page['title'].removeprefix('File:').replace('_', ' ')] = page
        except (ValueError, OSError):
            continue
    return pages


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--contact', default='', help='Optional public project URL or responsible contact for User-Agent')
    parser.add_argument('--seeds', type=Path, default=ROOT / 'Sources/ApexApp/Resources/VehicleModelFamilies.json')
    parser.add_argument('--cache', type=Path, default=ROOT / '.build/vehicle-photo-cache')
    parser.add_argument('--resources', type=Path, default=ROOT / '.build/vehicle-photo-originals',
                        help='Staging directory for untreated source photographs')
    parser.add_argument('--limit', type=int, default=0)
    args = parser.parse_args()
    if args.resources.resolve() == (ROOT / "Sources/ApexApp/Resources").resolve():
        parser.error("Import to staging, then prepare and review the studio cutouts before shipping.")
    fetcher = Fetcher(args.cache, args.contact)
    seeds = [row for row in json.loads(args.seeds.read_text()) if row.get("importPhoto", True)]
    if args.limit:
        seeds = seeds[:args.limit]
    resolved, skipped, entities = resolve_batched_families(fetcher, seeds)
    statements = {identifier: image_statements(entity) for identifier, entity in entities.items()}
    filenames = sorted({statement['filename'] for options in statements.values() for statement in options})
    pages = cached_commons_pages(args.cache)
    licensed = {name: record for name, page in pages.items() if (record := licensed_file(page))}
    pending = [name for name in filenames if name.replace('_', ' ') not in pages]
    for names in batches(pending, 20):
        data = fetcher.api(COMMONS, {'action': 'query', 'prop': 'imageinfo',
                                   'iiprop': 'url|extmetadata|mime|size|sha1|timestamp', 'iiurlwidth': '640',
                                   'titles': '|'.join('File:' + name for name in names)})
        for page in data.get('query', {}).get('pages', {}).values():
            record = licensed_file(page)
            if record:
                licensed[page['title'].removeprefix('File:').replace('_', ' ')] = record
        print(f'Checked Commons metadata; {len(licensed)} licensed photographs accepted', flush=True)

    chosen = {}
    for family in resolved:
        identifier = family['entityID']
        for statement in statements.get(identifier, []):
            metadata = licensed.get(statement['filename'].replace('_', ' '))
            if metadata:
                entity = entities[identifier]
                labels = {language: entity.get('labels', {}).get(language, {}).get('value', '') for language in ('en', 'de')}
                if identifier not in chosen:
                    chosen[identifier] = {**metadata, 'entityID': identifier,
                                          'entityURL': 'https://www.wikidata.org/wiki/' + identifier,
                                          'labels': labels, 'wikidataDescription': entity.get('descriptions', {}).get('en', {}).get('value', ''),
                                          'statement': statement, 'matches': []}
                chosen[identifier]['matches'].append({key: family[key] for key in ('make', 'model', 'aliases', 'aliasesSource') if key in family})
                break
        else:
            skipped.append({'make': family['make'], 'model': family['model'], 'reason': 'No acceptable licensed P18 photograph'})

    args.resources.mkdir(parents=True, exist_ok=True)
    photographs = []
    with ThreadPoolExecutor(max_workers=3) as pool:
        futures = {pool.submit(write_photo, fetcher, record, args.resources): record for record in chosen.values()}
        for future in as_completed(futures):
            try:
                photographs.append(future.result())
            except Exception as error:
                skipped.append({'entityID': futures[future]['entityID'], 'reason': str(error)})
            if len(photographs) % 25 == 0:
                print(f'Imported {len(photographs)} photographs', flush=True)

    photographs.sort(key=lambda record: (record['matches'][0]['make'], record['matches'][0]['model']))
    output = {'schemaVersion': 1, 'retrievedAt': datetime.now(timezone.utc).isoformat(),
              'source': 'Wikidata non-deprecated P18 statements and Wikimedia Commons imageinfo extmetadata',
              'scope': 'Representative photographs of canonical model families, with source identity and reuse attribution.',
              'photographs': photographs}
    target = args.resources / 'VehicleFamilyPhotos.json'
    staged_index = target.with_name('.' + target.name + '.tmp')
    staged_index.write_text(json.dumps(output, ensure_ascii=False, indent=2) + '\n')
    staged_index.replace(target)
    retained = {record['resource'] + '.jpg' for record in photographs}
    for existing in args.resources.glob('vehicle-family-q*.jpg'):
        if existing.name not in retained:
            existing.unlink()
    (args.cache / 'exclusions.json').write_text(json.dumps(skipped, ensure_ascii=False, indent=2) + '\n')
    matches = sum(len(item['matches']) for item in photographs)
    print(f'Imported {len(photographs)} distinct model families, {matches} make/model matches.')
    print(f'Index: {target}; exclusions: {args.cache / "exclusions.json"}')


if __name__ == '__main__':
    main()
