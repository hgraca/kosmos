<?php

$AUTOCONFIG = [
    'dbtype' => 'pgsql',
    'dbhost' => getenv('POSTGRES_HOST') ?: 'db',
    'dbname' => getenv('POSTGRES_DB') ?: 'nextcloud',
    'dbuser' => getenv('POSTGRES_USER') ?: 'nextcloud',
    'dbpass' => getenv('POSTGRES_PASSWORD') ?: '',
    'dbtableprefix' => 'oc_',
    'directory' => getenv('NEXTCLOUD_DATA_DIR') ?: '/var/www/html/data',
    'adminlogin' => getenv('NEXTCLOUD_ADMIN_USER') ?: '',
    'adminpass' => getenv('NEXTCLOUD_ADMIN_PASSWORD') ?: '',
    'trusted_domains' => [
        0 => getenv('NEXTCLOUD_TRUSTED_DOMAIN') ?: 'kosmos.local',
    ],
];
