<?php

declare(strict_types=1);

// Prints the member's Mail IMAP accounts as JSON.
// The account secret is decrypted here, never stored.

ini_set('display_errors', 'stderr');

if ($argc < 2) {
    fwrite(STDERR, "usage: mail_config.php <user>\n");
    exit(2);
}

require '/var/www/html/lib/base.php';

$user = $argv[1];
$db = \OC::$server->get(\OCP\IDBConnection::class);
$config = \OC::$server->get(\OCP\IConfig::class);
$crypto = \OC::$server->get(\OCP\Security\ICrypto::class);
$prefix = $config->getSystemValueString('dbtableprefix', 'oc_');

$sql = "SELECT email, name, protocol, inbound_host, inbound_port, inbound_ssl_mode,"
    . " inbound_user, inbound_password, auth_method, oauth_access_token"
    . " FROM {$prefix}mail_accounts WHERE user_id = ?";
$accounts = [];
foreach ($db->executeQuery($sql, [$user])->fetchAll() as $row) {
    if (($row['protocol'] ?? 'imap') !== 'imap') {
        continue;
    }
    $auth = $row['auth_method'] ?? 'password';
    $password = null;
    $token = null;
    if ($auth === 'password') {
        if (empty($row['inbound_password'])) {
            fwrite(STDERR, "mail_config: skipping an account without a password\n");
            continue;
        }
        try {
            $password = $crypto->decrypt($row['inbound_password']);
        } catch (Throwable $error) {
            fwrite(STDERR, "mail_config: cannot decrypt the mail password\n");
            continue;
        }
    } elseif ($auth === 'xoauth2') {
        if (empty($row['oauth_access_token'])) {
            fwrite(STDERR, "mail_config: skipping an OAuth account without a token\n");
            continue;
        }
        try {
            $token = $crypto->decrypt($row['oauth_access_token']);
        } catch (Throwable $error) {
            fwrite(STDERR, "mail_config: cannot decrypt the OAuth token\n");
            continue;
        }
    } else {
        fwrite(STDERR, "mail_config: skipping an unsupported auth method\n");
        continue;
    }
    $host = strtolower(rtrim(trim((string)($row['inbound_host'] ?? '')), '.'));
    $host = preg_replace('/:\d+$/', '', $host);
    $shared = $host === 'smtp4dev' || str_starts_with($host, 'smtp4dev.');
    $accounts[] = [
        'email' => $row['email'],
        'name' => $row['name'],
        'host' => $row['inbound_host'],
        'port' => (int)$row['inbound_port'],
        'sslMode' => (string)($row['inbound_ssl_mode'] ?? ''),
        'user' => $row['inbound_user'] ?: $row['email'],
        'authMode' => $auth,
        'password' => $password,
        'token' => $token,
        'sharedInbox' => $shared,
    ];
}

echo json_encode($accounts), "\n";
