<?php

$trustedDomain = getenv('NEXTCLOUD_TRUSTED_DOMAIN') ?: 'kosmos.local';
$overwriteCliUrl = getenv('NEXTCLOUD_OVERWRITE_CLI_URL') ?: sprintf('https://%s', $trustedDomain);
$trustedProxiesRaw = getenv('NEXTCLOUD_TRUSTED_PROXIES') ?: 'web,traefik';
$trustedProxies = array_values(array_filter(array_map('trim', explode(',', $trustedProxiesRaw))));

$mailFromAddress = getenv('NEXTCLOUD_MAIL_FROM_ADDRESS') ?: 'nextcloud';
$mailDomain = getenv('NEXTCLOUD_MAIL_DOMAIN') ?: 'kosmos.local';
$smtpUser = getenv('MAILPIT_SMTP_USER') ?: '';
$smtpPassword = getenv('MAILPIT_SMTP_PASSWORD') ?: '';

$CONFIG = [
    // Reverse proxy setup for Traefik -> nginx -> php-fpm.
    'overwrite.cli.url' => $overwriteCliUrl,
    'overwriteprotocol' => 'https',
    'trusted_proxies' => $trustedProxies,
    'forwarded_for_headers' => ['HTTP_X_FORWARDED_FOR'],

    // Cache and file locking (Redis + APCu).
    'memcache.local' => '\\OC\\Memcache\\APCu',
    'memcache.locking' => '\\OC\\Memcache\\Redis',
    'filelocking.enabled' => true,
    'redis' => [
        'host' => getenv('REDIS_HOST') ?: 'cache',
        'port' => (int) (getenv('REDIS_PORT') ?: 6379),
        'password' => getenv('REDIS_HOST_PASSWORD') ?: '',
    ],

    // SMTP defaults through Mailpit.
    'mail_from_address' => $mailFromAddress,
    'mail_domain' => $mailDomain,
    'mail_smtpmode' => 'smtp',
    'mail_sendmailmode' => 'smtp',
    'mail_smtphost' => getenv('NEXTCLOUD_MAIL_SMTP_HOST') ?: 'mailpit',
    'mail_smtpport' => (int) (getenv('NEXTCLOUD_MAIL_SMTP_PORT') ?: 1025),
    'mail_smtpsecure' => '',
    'mail_smtpauth' => ($smtpUser !== '' && $smtpPassword !== '') ? 1 : 0,
    'mail_smtpname' => $smtpUser,
    'mail_smtppassword' => $smtpPassword,
];
