# Kosmos
Self-hosted cloud backed by nextcloud

## Contributing

To test the project while developing, run `make test`

### TODO Custom config:
```php
// /var/www/html/config/config.php

'memcache.local' => '\\OC\\Memcache\\APCu',
'memcache.locking' => '\\OC\\Memcache\\Redis',
'redis' => [
  'host' => 'cache',
  'port' => 6379,
  'password' => 'YOUR_PASSWORD',
],

'trusted_domains' =>
  array (
    0 => 'kosmos.com',
  ),
'overwrite.cli.url' => 'https://kosmos.com',
'overwriteprotocol' => 'https',

# Nextcloud-Specific Tuning
# prevents Login redirect loops, Incorrect IP detection, Security warnings
'overwriteprotocol' => 'https',
'trusted_proxies' => ['web'],
'forwarded_for_headers' => ['HTTP_X_FORWARDED_FOR'],

// MinIO configuration
'objectstore' => [
    'class' => '\\OC\\Files\\ObjectStore\\S3',
    'arguments' => [
        'bucket' => 'nextcloud',
        'autocreate' => false,
        'key' => getenv('MINIO_ROOT_USER'),
        'secret' => getenv('MINIO_ROOT_PASSWORD'),
        'hostname' => 'minio',
        'port' => 9000,
        'use_ssl' => false,
        'region' => 'us-east-1',
        'use_path_style' => true,
    ],
],
```
