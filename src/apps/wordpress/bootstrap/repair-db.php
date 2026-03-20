<?php

declare(strict_types=1);

mysqli_report(MYSQLI_REPORT_OFF);

$dbHostRaw = getenv('WORDPRESS_DB_HOST');
$dbName = getenv('WORDPRESS_DB_NAME');
$dbUser = getenv('WORDPRESS_DB_USER');
$dbPassword = getenv('WORDPRESS_DB_PASSWORD');

if (!is_string($dbHostRaw) || trim($dbHostRaw) === '' || !is_string($dbName) || trim($dbName) === '' || !is_string($dbUser) || trim($dbUser) === '') {
    exit(0);
}

$dbHost = trim($dbHostRaw);
$dbPort = 3306;
if (str_contains($dbHost, ':') && substr_count($dbHost, ':') === 1) {
    [$parsedHost, $parsedPort] = explode(':', $dbHost, 2);
    if ($parsedHost !== '' && ctype_digit($parsedPort)) {
        $dbHost = $parsedHost;
        $dbPort = (int) $parsedPort;
    }
}

$mysqli = null;
$maxAttempts = 60;
for ($attempt = 1; $attempt <= $maxAttempts; $attempt++) {
    $mysqli = @new mysqli($dbHost, trim($dbUser), is_string($dbPassword) ? $dbPassword : '', trim($dbName), $dbPort);
    if ($mysqli->connect_errno === 0) {
        break;
    }

    if ($attempt < $maxAttempts) {
        sleep(2);
    }
}

if (!$mysqli || $mysqli->connect_errno !== 0) {
    fwrite(STDERR, "WORDPRESS_REPAIR_DB_STATUS=FAILED reason=db_unreachable\n");
    exit(1);
}

$tablePrefixRaw = getenv('WORDPRESS_TABLE_PREFIX');
$tablePrefix = is_string($tablePrefixRaw) && trim($tablePrefixRaw) !== '' ? trim($tablePrefixRaw) : 'wp_';

$like = $mysqli->real_escape_string($tablePrefix) . '%';
$result = $mysqli->query("SHOW TABLES LIKE '{$like}'");
if (!$result) {
    $mysqli->close();
    exit(0);
}

$tables = [];
while ($row = $result->fetch_row()) {
    if (isset($row[0]) && is_string($row[0])) {
        $tables[] = $row[0];
    }
}
$result->free();

foreach ($tables as $tableName) {
    $tableNameEscaped = str_replace('`', '``', $tableName);
    $mysqli->query("DROP TABLE IF EXISTS `{$tableNameEscaped}`");
}

$mysqli->close();
