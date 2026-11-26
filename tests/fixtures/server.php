<?php
// Router script for `php -S 127.0.0.1:18180 tests/fixtures/server.php`.
// Stands in for everything webmention.rocks talks to over HTTP: the source
// pages people send webmentions from, their author pages and photos, an
// IndieLogin server, and the webmention endpoints the receiver tests send to.
// Every request is appended to $FIXTURE_LOG as JSON.
//
// The app refuses source URLs whose host is an IP address, so it is given
// http://localhost:18180/ URLs.

$fix = 'http://localhost:18180';
$app = getenv('APP_BASE') ?: 'http://127.0.0.1:18181/';
$path = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);
$method = $_SERVER['REQUEST_METHOD'];
$body = file_get_contents('php://input');

if($log = getenv('FIXTURE_LOG')) {
  $headers = [];
  foreach(['CONTENT_TYPE' => 'Content-Type', 'HTTP_ACCEPT' => 'Accept', 'HTTP_USER_AGENT' => 'User-Agent'] as $k => $name) {
    if(isset($_SERVER[$k])) $headers[$name] = $_SERVER[$k];
  }
  file_put_contents($log, json_encode([
    'method' => $method,
    'uri' => $_SERVER['REQUEST_URI'],
    'headers' => $headers,
    'body' => $body,
  ], JSON_UNESCAPED_SLASHES)."\n", FILE_APPEND);
}

function fill($html) {
  global $fix, $app;
  // ?t=test/1 chooses which page of the app the source links to
  $target = $app.($_GET['t'] ?? 'test/1');
  return str_replace(['{{TARGET}}', '{{APP}}', '{{FIX}}'], [$target, $app, $fix], $html);
}

function json($data, $code=200, $headers=[]) {
  http_response_code($code);
  header('Content-Type: application/json');
  foreach($headers as $h) header($h);
  echo is_string($data) ? $data : json_encode($data, JSON_UNESCAPED_SLASHES);
  exit;
}

// Source pages: tests/fixtures/sources/<name>.html
if(preg_match('#^/s/([a-z0-9-]+)\.html$#', $path, $m)) {
  $file = __DIR__.'/sources/'.$m[1].'.html';
  if(!is_file($file)) { http_response_code(404); echo "Not found\n"; exit; }
  if($m[1] == 'latin1')
    header('Content-Type: text/html; charset=iso-8859-1');
  elseif($m[1] == 'nocharset')
    header('Content-Type: text/html');
  else
    header('Content-Type: text/html; charset=utf-8');
  if($m[1] == 'notfound-with-link') http_response_code(404);
  echo fill(file_get_contents($file));
  exit;
}

// Source pages that change between steps of a test. The harness writes
// $FIXTURE_STATE/<name>: the status code on the first line, then the body.
if(preg_match('#^/state/([a-z0-9-]+)\.html$#', $path, $m)) {
  $file = getenv('FIXTURE_STATE').'/'.$m[1];
  if(!is_file($file)) { http_response_code(404); echo "Not found\n"; exit; }
  list($status, $html) = explode("\n", file_get_contents($file), 2);
  http_response_code((int)$status);
  header('Content-Type: text/html; charset=utf-8');
  echo fill($html);
  exit;
}

// A source URL that redirects to the page with the link
if($path == '/redirect/reply') {
  header('Location: '.$fix.'/s/reply.html?t='.urlencode($_GET['t'] ?? 'test/1'), true, 302);
  exit;
}
if($path == '/redirect/loop') {
  header('Location: '.$fix.'/redirect/loop', true, 302);
  exit;
}

// A 2x1 PNG for author photos and the image proxy
if($path == '/img/photo.png') {
  header('Content-Type: image/png');
  echo base64_decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAACXBIWXMAAA7EAAAOxAGVKw4bAAAAD0lEQVQImWP4z8DAwPAfAAcAAf/89wURAAAAAElFTkSuQmCC');
  exit;
}
if($path == '/img/error.png') {
  http_response_code(500);
  echo "Server error\n";
  exit;
}

// Profile URLs for signing in. /me.html has no authorization endpoint, so the
// app sends the user to the IndieLogin server; /me-auth.html has its own.
if($path == '/me.html') {
  header('Content-Type: text/html; charset=utf-8');
  echo '<!doctype html><html><head><title>Me</title></head><body class="h-card"><a class="u-url p-name" href="'.$fix.'/me.html">Fixture User</a></body></html>';
  exit;
}
if($path == '/me-auth.html') {
  header('Content-Type: text/html; charset=utf-8');
  echo '<!doctype html><html><head><title>Me</title><link rel="authorization_endpoint" href="'.$fix.'/auth"></head><body></body></html>';
  exit;
}
// The authorization endpoints: IndieLogin's (the app's server setting ends in
// a slash and it appends /auth) and the one /me-auth.html advertises
if($path == '/indielogin//auth' || $path == '/indielogin/auth' || $path == '/auth') {
  if($method != 'POST') { echo "Authorization prompt\n"; exit; }
  parse_str($body, $post);
  switch($post['code'] ?? '') {
    case 'ok': json(['me' => $fix.'/me.html']);
    case 'ok-auth': json(['me' => $fix.'/me-auth.html']);
    case 'other-me': json(['me' => 'http://other.example/']);
    case 'not-json': header('Content-Type: text/plain'); echo 'nope'; exit;
    default: json(['error' => 'invalid_grant', 'error_description' => 'The code was not valid'], 400);
  }
}

// Target pages and webmention endpoints for the receiver tests
if(preg_match('#^/target/([a-z0-9]+)\.html$#', $path, $m)) {
  header('Content-Type: text/html; charset=utf-8');
  switch($m[1]) {
    case 'none':
      echo '<!doctype html><html><body><p>No endpoint here</p></body></html>'; exit;
    case 'tag':
      echo '<!doctype html><html><head><link rel="webmention" href="/endpoint/202"></head><body><p>Target</p></body></html>'; exit;
    default:
      header('Link: <'.$fix.'/endpoint/'.$m[1].'>; rel="webmention"');
      echo '<!doctype html><html><body><p>Target</p></body></html>'; exit;
  }
}
if(preg_match('#^/endpoint/([a-z0-9]+)$#', $path, $m)) {
  switch($m[1]) {
    case '201':
      http_response_code(201);
      header('Location: '.$fix.'/endpoint/status/1');
      echo "Created\n"; exit;
    case '202':
      http_response_code(202);
      header('Content-Type: text/plain');
      echo "Accepted\n"; exit;
    case '200json':
      json(['status' => 'queued', 'summary' => "It's \"fine\" <b>really</b>"]);
    case '400':
      json(['error' => 'invalid_target', 'error_description' => 'Nope'], 400);
    case '500':
      http_response_code(500);
      echo "<h1>Broken</h1>\n"; exit;
  }
}

http_response_code(404);
header('Content-Type: text/plain');
echo "Not found\n";
