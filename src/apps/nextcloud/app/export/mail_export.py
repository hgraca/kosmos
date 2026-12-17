#!/usr/bin/env python3
"""Exports the configured IMAP mailboxes to raw RFC 822 .eml files."""

import base64
import email
import email.utils
import imaplib
import json
import os
import re
import ssl
import sys

LIST_LINE = re.compile(r'^(?:\* LIST\s+)?\(([^)]*)\)\s+(NIL|"(?:[^"\\]|\\.)*")\s+(.+)$', re.IGNORECASE)


def decode_modified_utf7(text):
    out = []
    i = 0
    while i < len(text):
        if text[i] != '&':
            out.append(text[i])
            i += 1
            continue
        end = text.find('-', i + 1)
        if end == -1:
            out.append(text[i:])
            break
        chunk = text[i + 1:end]
        if not chunk:
            out.append('&')
        else:
            padded = chunk.replace(',', '/')
            padded += '=' * (-len(padded) % 4)
            try:
                out.append(base64.b64decode(padded).decode('utf-16-be'))
            except Exception:
                out.append(text[i:end + 1])
        i = end + 1
    return ''.join(out)


def encode_modified_utf7(text):
    out = []
    pending = []

    def flush():
        if not pending:
            return
        raw = ''.join(pending).encode('utf-16-be')
        encoded = base64.b64encode(raw).decode('ascii').rstrip('=').replace('/', ',')
        out.append('&' + encoded + '-')
        pending.clear()

    for ch in text:
        if 0x20 <= ord(ch) <= 0x7E:
            flush()
            out.append('&-' if ch == '&' else ch)
        else:
            pending.append(ch)
    flush()
    return ''.join(out)


def unquote(token):
    token = token.strip()
    if len(token) >= 2 and token[0] == '"' and token[-1] == '"':
        body = token[1:-1]
        result = []
        i = 0
        while i < len(body):
            if body[i] == '\\' and i + 1 < len(body):
                result.append(body[i + 1])
                i += 2
            else:
                result.append(body[i])
                i += 1
        return ''.join(result)
    return token


def parse_list_line(line):
    match = LIST_LINE.match(line.strip())
    if not match:
        return None
    flags = [flag for flag in match.group(1).split() if flag]
    token = match.group(3).strip()
    return {
        'flags': flags,
        'raw': token,
        'name': decode_modified_utf7(unquote(token)),
    }


def parse_list_response(response):
    folders = []
    for item in response or []:
        if isinstance(item, tuple):
            header, literal = item[0], item[1]
            text = header.decode('ascii', 'replace') if isinstance(header, bytes) else str(header)
            name = literal.decode('utf-8', 'replace') if isinstance(literal, bytes) else str(literal)
            match = LIST_LINE.match(text.strip())
            flags = [flag for flag in match.group(1).split() if flag] if match else []
            escaped = name.replace('\\', '\\\\').replace('"', '\\"')
            folders.append({
                'flags': flags,
                'raw': f'"{escaped}"',
                'name': decode_modified_utf7(name),
            })
            continue
        text = item.decode('ascii', 'replace') if isinstance(item, bytes) else str(item)
        for line in text.splitlines():
            parsed = parse_list_line(line)
            if parsed:
                folders.append(parsed)
    return folders


def usable_folder(folder):
    flags = {flag.lower() for flag in folder.get('flags', [])}
    return '\\noselect' not in flags and '\\nonexistent' not in flags


def safe_segment(value):
    cleaned = re.sub(r'[^A-Za-z0-9._@+-]+', '_', value.strip())
    cleaned = cleaned.strip('.')
    return cleaned or '_'


def folder_path(name):
    segments = []
    for part in name.split('/'):
        if part in ('', '.', '..'):
            continue
        segments.append(safe_segment(part))
    return '/'.join(segments) or 'mailbox'


def unique_path(candidate, used):
    path = candidate
    counter = 2
    while path in used:
        path = f'{candidate}-{counter}'
        counter += 1
    used.add(path)
    return path


def extract_literals(response):
    items = response or []
    for index, item in enumerate(items):
        if isinstance(item, tuple) and len(item) >= 2:
            yield item[1]
            continue
        if not isinstance(item, bytes):
            continue
        match = re.search(rb'\{(\d+)\}\r?\n', item)
        if match:
            start = match.end()
            count = int(match.group(1))
            chunk = item[start:start + count]
            if len(chunk) == count:
                yield chunk
                continue
        ending = re.search(rb'\{(\d+)\}\r?\n?$', item)
        if ending and index + 1 < len(items) and isinstance(items[index + 1], bytes):
            count = int(ending.group(1))
            if len(items[index + 1]) >= count:
                yield items[index + 1][:count]


def belongs_to(raw, addresses):
    wanted = {str(address or '').lower() for address in addresses if address}
    if not wanted:
        return False
    message = email.message_from_bytes(raw)
    found = set()
    for header in ('Delivered-To', 'X-Original-To', 'To', 'Cc', 'Bcc', 'From'):
        values = message.get_all(header, [])
        for _, address in email.utils.getaddresses(values):
            if address:
                found.add(address.lower())
    return bool(found & wanted)


def connect(config):
    host = str(config.get('host') or '')
    if not host:
        raise ValueError('the mail account has no IMAP host')
    port = int(config.get('port') or 143)
    mode = str(config.get('sslMode') or '').strip().lower()
    context = ssl.create_default_context()
    if mode == 'none':
        client = imaplib.IMAP4(host, port, timeout=30)
    elif mode == 'tls':
        client = imaplib.IMAP4(host, port, timeout=30)
        typ, data = client.starttls(ssl_context=context)
        if typ != 'OK':
            raise RuntimeError(f'IMAP STARTTLS failed: {data!r}')
    else:
        client = imaplib.IMAP4_SSL(host, port, timeout=30, ssl_context=context)
    user = str(config.get('user') or config.get('email') or '')
    auth_mode = str(config.get('authMode') or ('xoauth2' if config.get('token') else 'password')).lower()
    if not user:
        raise ValueError('the mail account has no user')
    if auth_mode == 'xoauth2':
        token = config.get('token')
        if not token:
            raise ValueError('the mail account has no OAuth token')
        payload = f'user={user}\x01auth=Bearer {token}\x01\x01'.encode()

        def oauth2(_challenge):
            return payload

        typ, data = client.authenticate('XOAUTH2', oauth2)
        if typ != 'OK':
            raise RuntimeError(f'IMAP XOAUTH2 failed: {data!r}')
    else:
        password = config.get('password')
        if password is None:
            raise ValueError('the mail account has no password credentials')
        typ, data = client.login(user, str(password))
        if typ != 'OK':
            raise RuntimeError(f'IMAP login failed: {data!r}')
    return client


def export_account(config, account_dir):
    os.makedirs(account_dir, exist_ok=True)
    shared_inbox = bool(config.get('sharedInbox'))
    account_addresses = {config.get('email') or '', config.get('user') or ''}
    client = connect(config)
    try:
        typ, data = client.list('""', '*')
        if typ != 'OK':
            raise RuntimeError(f'IMAP LIST failed: {data!r}')
        folders = [folder for folder in parse_list_response(data) if usable_folder(folder)]
        used = set()
        exported = []
        for folder in folders:
            typ, data = client.select(folder['raw'], readonly=True)
            if typ != 'OK':
                raise RuntimeError(f"IMAP cannot open {folder['name']}: {data!r}")
            typ, data = client.uid('search', None, 'ALL')
            if typ != 'OK':
                raise RuntimeError(f"IMAP SEARCH failed in {folder['name']}: {data!r}")
            uids = data[0].split() if data and data[0] else []
            rel = folder_path(folder['name'])
            rel = unique_path(rel, used)
            directory = os.path.join(account_dir, *rel.split('/'))
            os.makedirs(directory, exist_ok=True)
            count = 0
            for raw_uid in uids:
                uid = raw_uid.decode('ascii', 'replace') if isinstance(raw_uid, bytes) else str(raw_uid)
                if not uid.isdigit():
                    continue
                typ, response = client.uid('fetch', uid, '(BODY.PEEK[])')
                if typ != 'OK':
                    raise RuntimeError(f"IMAP FETCH failed for {folder['name']}/{uid}: {response!r}")
                messages = list(extract_literals(response))
                if not messages:
                    raise RuntimeError(f"IMAP returned no message body for {folder['name']}/{uid}")
                raw = messages[0]
                if shared_inbox and not belongs_to(raw, account_addresses):
                    continue
                with open(os.path.join(directory, f'msg-{uid}.eml'), 'wb') as handle:
                    handle.write(raw)
                count += 1
            exported.append({'name': folder['name'], 'path': rel, 'messages': count})
        return {
            'email': config.get('email') or config.get('user') or '',
            'name': config.get('name') or '',
            'folders': exported,
        }
    finally:
        try:
            client.logout()
        except Exception:
            pass


def main(argv):
    if len(argv) < 2:
        print('usage: mail_export.py <target-dir>', file=sys.stderr)
        return 2
    target = argv[1]
    accounts = json.load(sys.stdin)
    if not isinstance(accounts, list):
        raise ValueError('the mail configuration must be a list')
    os.makedirs(target, exist_ok=True)
    records = []
    used_dirs = set()
    for config in accounts:
        label = safe_segment(str(config.get('email') or config.get('user') or 'account'))
        directory = unique_path(label, used_dirs)
        records.append(export_account(config, os.path.join(target, *directory.split('/'))))
    with open(os.path.join(target, 'index.json'), 'w', encoding='utf-8') as handle:
        json.dump({'accounts': records}, handle, indent=2)
        handle.write('\n')
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv))
    except Exception as error:
        print(f'mail_export: {error}', file=sys.stderr)
        sys.exit(1)
