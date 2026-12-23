import json
import os
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import mail_export  # noqa: E402

MESSAGES = {
    '1': b'From: ada@example.com\r\nSubject: hello\r\n\r\nbody one\r\n',
    '2': b'From: bob@example.com\r\nSubject: attachments\r\n\r\nbody two\r\n',
}


class FakeIMAP(socketserver.StreamRequestHandler):
    def send(self, line):
        self.wfile.write(line if isinstance(line, bytes) else line.encode('utf-8'))

    def handle(self):
        self.send(b'* OK fake IMAP ready\r\n')
        while True:
            line = self.rfile.readline()
            if not line:
                break
            parts = line.decode('utf-8', 'replace').strip().split(' ', 2)
            tag = parts[0]
            command = parts[1].upper() if len(parts) > 1 else ''
            args = parts[2] if len(parts) > 2 else ''
            if command == 'CAPABILITY':
                self.send('* CAPABILITY IMAP4rev1\r\n' + tag + ' OK done\r\n')
            elif command == 'LOGIN':
                if 'secret' in args:
                    self.send(tag + ' OK logged in\r\n')
                else:
                    self.send(tag + ' NO bad credentials\r\n')
            elif command == 'LIST':
                self.send('* LIST (\\HasNoChildren) "/" "INBOX"\r\n')
                self.send('* LIST (\\HasNoChildren) "/" "Sent Items"\r\n')
                self.send('* LIST (\\Noselect) "/" "Archive"\r\n')
                self.send(tag + ' OK LIST completed\r\n')
            elif command in ('SELECT', 'EXAMINE'):
                self.send('* 2 EXISTS\r\n')
                self.send(tag + ' OK [READ-ONLY] selected\r\n')
            elif command == 'UID':
                sub = args.split(' ', 1)
                verb = sub[0].upper()
                if verb == 'SEARCH':
                    self.send('* SEARCH 1 2\r\n')
                    self.send(tag + ' OK SEARCH completed\r\n')
                elif verb == 'FETCH':
                    uid = sub[1].split()[0]
                    raw = MESSAGES.get(uid, b'Subject: empty\r\n\r\n')
                    self.send(f'* 1 FETCH (UID {uid} BODY[] {{{len(raw)}}}\r\n'.encode())
                    self.send(raw)
                    self.send(')\r\n')
                    self.send(tag + ' OK FETCH completed\r\n')
                else:
                    self.send(tag + ' BAD unknown UID\r\n')
            elif command == 'LOGOUT':
                self.send('* BYE goodbye\r\n')
                self.send(tag + ' OK LOGOUT completed\r\n')
                break
            else:
                self.send(tag + ' BAD unknown\r\n')


class MailExportTest(unittest.TestCase):
    def test_modified_utf7_round_trips_unicode_and_ampersand(self):
        self.assertEqual(mail_export.decode_modified_utf7('Entw&APw-rfe'), 'Entwürfe')
        self.assertEqual(mail_export.decode_modified_utf7('A&-B'), 'A&B')
        self.assertEqual(mail_export.encode_modified_utf7('Entwürfe'), 'Entw&APw-rfe')
        self.assertEqual(mail_export.encode_modified_utf7('A&B'), 'A&-B')

    def test_list_line_keeps_the_server_token_and_decodes_the_name(self):
        folder = mail_export.parse_list_line('(\\HasNoChildren) "/" "Sent Items"')
        self.assertEqual(folder['name'], 'Sent Items')
        self.assertEqual(folder['raw'], '"Sent Items"')
        self.assertEqual(folder['flags'], ['\\HasNoChildren'])

    def test_noselect_folders_are_skipped(self):
        folders = mail_export.parse_list_response([
            b'* LIST (\\Noselect) "/" "Archive"\r\n* LIST () "/" "INBOX"\r\n',
        ])
        usable = [folder['name'] for folder in folders if mail_export.usable_folder(folder)]
        self.assertEqual(usable, ['INBOX'])

    def test_folder_paths_never_escape_the_export_directory(self):
        self.assertEqual(mail_export.folder_path('INBOX'), 'INBOX')
        self.assertEqual(mail_export.folder_path('INBOX/../Evil Name'), 'INBOX/Evil_Name')
        self.assertEqual(mail_export.folder_path('../../x'), 'x')

    def test_extract_literals_reads_both_response_shapes(self):
        tuple_shape = [(b'1 (UID 1 BODY[] {4}', b'body'), b')']
        self.assertEqual(list(mail_export.extract_literals(tuple_shape)), [b'body'])
        sequence = [b'1 (UID 1 BODY[] {4}\r\n', b'body', b')\r\n']
        self.assertEqual(list(mail_export.extract_literals(sequence)), [b'body'])

    def test_exports_folders_and_raw_messages_over_imap(self):
        server = socketserver.ThreadingTCPServer(('127.0.0.1', 0), FakeIMAP)
        server.daemon_threads = True
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with tempfile.TemporaryDirectory() as target:
                config = [{
                    'email': 'ada@talos-cloud.local',
                    'name': 'Ada',
                    'host': '127.0.0.1',
                    'port': server.server_address[1],
                    'sslMode': 'none',
                    'user': 'ada@talos-cloud.local',
                    'password': 'secret',
                }]
                result = subprocess.run(
                    [sys.executable, os.path.join(HERE, 'mail_export.py'), target],
                    input=json.dumps(config).encode(),
                    capture_output=True,
                )
                self.assertEqual(result.returncode, 0, result.stderr.decode())
                inbox = os.path.join(target, 'ada@talos-cloud.local', 'INBOX')
                sent = os.path.join(target, 'ada@talos-cloud.local', 'Sent_Items')
                self.assertEqual(
                    sorted(os.listdir(inbox)),
                    ['msg-1.eml', 'msg-2.eml'],
                )
                self.assertEqual(
                    sorted(os.listdir(sent)),
                    ['msg-1.eml', 'msg-2.eml'],
                )
                with open(os.path.join(inbox, 'msg-1.eml'), 'rb') as handle:
                    self.assertEqual(handle.read(), MESSAGES['1'])
                with open(os.path.join(target, 'index.json'), encoding='utf-8') as handle:
                    index = json.load(handle)
                self.assertEqual(index['accounts'][0]['email'], 'ada@talos-cloud.local')
                self.assertEqual(index['accounts'][0]['folders'][0]['messages'], 2)
        finally:
            server.shutdown()
            server.server_close()

    def test_tls_connections_pass_a_verifying_context(self):
        context = mail_export.ssl.create_default_context()
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        self.assertTrue(context.check_hostname)

        with mock.patch('mail_export.ssl.create_default_context', return_value=context) as make:
            with mock.patch('mail_export.imaplib.IMAP4_SSL') as secure:
                secure.return_value.login.return_value = ('OK', [b''])
                mail_export.connect({
                    'email': 'ada@talos-cloud.local',
                    'host': 'mail.example',
                    'port': 993,
                    'sslMode': 'ssl',
                    'user': 'ada',
                    'password': 'secret',
                })
                make.assert_called_once_with()
                secure.assert_called_once_with('mail.example', 993, timeout=30, ssl_context=context)
            with mock.patch('mail_export.imaplib.IMAP4') as plain:
                plain.return_value.login.return_value = ('OK', [b''])
                plain.return_value.starttls.return_value = ('OK', [b''])
                mail_export.connect({
                    'email': 'ada@talos-cloud.local',
                    'host': 'mail.example',
                    'port': 143,
                    'sslMode': 'tls',
                    'user': 'ada',
                    'password': 'secret',
                })
                plain.return_value.starttls.assert_called_once_with(ssl_context=context)
            with mock.patch('mail_export.imaplib.IMAP4') as plain:
                plain.return_value.starttls.return_value = ('NO', [b'no starttls'])
                with self.assertRaises(RuntimeError):
                    mail_export.connect({
                        'email': 'ada@talos-cloud.local',
                        'host': 'mail.example',
                        'port': 143,
                        'sslMode': 'tls',
                        'user': 'ada',
                        'password': 'secret',
                    })
                plain.return_value.login.assert_not_called()

    def test_empty_ssl_mode_is_secure(self):
        context = mail_export.ssl.create_default_context()
        with mock.patch('mail_export.ssl.create_default_context', return_value=context):
            with mock.patch('mail_export.imaplib.IMAP4_SSL') as secure:
                secure.return_value.login.return_value = ('OK', [b''])
                mail_export.connect({
                    'email': 'ada@talos-cloud.local',
                    'host': 'mail.example',
                    'port': 993,
                    'sslMode': '',
                    'user': 'ada',
                    'password': 'secret',
                })
                secure.assert_called_once_with('mail.example', 993, timeout=30, ssl_context=context)
            with mock.patch('mail_export.imaplib.IMAP4') as plain:
                plain.return_value.login.return_value = ('OK', [b''])
                mail_export.connect({
                    'email': 'ada@talos-cloud.local',
                    'host': 'mail.example',
                    'port': 143,
                    'sslMode': 'none',
                    'user': 'ada',
                    'password': 'secret',
                })
                plain.assert_called_once_with('mail.example', 143, timeout=30)
                plain.return_value.starttls.assert_not_called()

    def test_shared_inbox_mail_is_filtered_to_the_member(self):
        member = {'ada@talos-cloud.local'}
        self.assertTrue(
            mail_export.belongs_to(b'From: a@x\r\nTo: ada@talos-cloud.local\r\n\r\nbody', member),
        )
        self.assertTrue(
            mail_export.belongs_to(b'From: ada@talos-cloud.local\r\nTo: bob@x\r\n\r\nbody', member),
        )
        self.assertFalse(
            mail_export.belongs_to(b'From: a@x\r\nTo: bob@talos-cloud.local\r\n\r\nbody', member),
        )

    def test_xoauth2_accounts_authenticate_with_the_bearer_token(self):
        with mock.patch('mail_export.ssl.create_default_context') as make:
            make.return_value = ssl.create_default_context()
            with mock.patch('mail_export.imaplib.IMAP4_SSL') as secure:
                secure.return_value.authenticate.return_value = ('OK', [b''])
                mail_export.connect({
                    'email': 'ada@talos-cloud.local',
                    'host': 'mail.example',
                    'port': 993,
                    'sslMode': 'ssl',
                    'user': 'ada',
                    'authMode': 'xoauth2',
                    'token': 'tok',
                    'password': None,
                })
                method, callback = secure.return_value.authenticate.call_args.args
                self.assertEqual(method, 'XOAUTH2')
                self.assertEqual(callback(None), b'user=ada\x01auth=Bearer tok\x01\x01')

    def test_a_rejected_login_fails_the_export(self):
        server = socketserver.ThreadingTCPServer(('127.0.0.1', 0), FakeIMAP)
        server.daemon_threads = True
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with tempfile.TemporaryDirectory() as target:
                config = [{
                    'email': 'ada@talos-cloud.local',
                    'host': '127.0.0.1',
                    'port': server.server_address[1],
                    'sslMode': 'none',
                    'user': 'ada@talos-cloud.local',
                    'password': 'wrong',
                }]
                result = subprocess.run(
                    [sys.executable, os.path.join(HERE, 'mail_export.py'), target],
                    input=json.dumps(config).encode(),
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(b'bad credentials', result.stderr)
        finally:
            server.shutdown()
            server.server_close()


if __name__ == '__main__':
    unittest.main()
