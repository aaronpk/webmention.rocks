<?php
// Router for `php -S ... tests/router.php`: serve real files from public/
// directly, and send everything else through public/index.php like nginx does.
// APP_ROOT points at the checkout being tested (default: this one).
$root = getenv('APP_ROOT') ?: dirname(__DIR__);
$path = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);

// In production nginx's push stream module listens here. Log what the app
// publishes so runs can be compared.
if($path == '/streaming/pub') {
  if($log = getenv('STREAM_LOG')) {
    file_put_contents($log, json_encode([
      'id' => $_GET['id'] ?? null,
      'body' => json_decode(file_get_contents('php://input'), true),
    ], JSON_UNESCAPED_SLASHES|JSON_UNESCAPED_UNICODE)."\n", FILE_APPEND);
  }
  return;
}

if($path != '/' && is_file($root.'/public'.$path)) {
  return false;
}
chdir($root.'/public');
require $root.'/public/index.php';
