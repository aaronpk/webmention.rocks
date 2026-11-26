<?php
use Monolog\Logger;
use Monolog\Handler\StreamHandler;

date_default_timezone_set('UTC');

if(getenv('ENV')) {
  require(dirname(__FILE__).'/../config.'.getenv('ENV').'.php');
} else {
  require(dirname(__FILE__).'/../config.php');
}

function view($template, $data=[]) {
  global $templates;
  return $templates->render($template, $data);
}

function redis() {
  static $client = false;
  if(!$client)
    $client = new Predis\Client(Config::$redis);
  return $client;
}

function random_string($len) {
  $charset='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  $str = '';
  $c = strlen($charset)-1;
  for($i=0; $i<$len; $i++) {
    $str .= $charset[mt_rand(0, $c)];
  }
  return $str;
}

// Sets up the session.
// If create is true, the session will be created even if there is no cookie yet.
// If create is false, the session will only be set up in PHP if they already have a session cookie.
function session_setup($create=false) {
  if($create || isset($_COOKIE[session_name()])) {
    session_set_cookie_params(86400*30);
    session_start();
  }
}

function is_logged_in() {
  return isset($_SESSION) && array_key_exists('me', $_SESSION);
}

function domains_are_equal($a, $b) {
  return parse_url((string)$a, PHP_URL_HOST) == parse_url((string)$b, PHP_URL_HOST);
}

function is_subdomain_of($check, $against) {
  $checkhost = parse_url((string)$check, PHP_URL_HOST);
  $againsthost = parse_url((string)$against, PHP_URL_HOST);

  if($checkhost == $againsthost) return true;
  return strpos((string)$checkhost, '.'.$againsthost);
}

function display_url($url) {
  # remove scheme
  $url = preg_replace('/^https?:\/\//', '', $url);
  # if the remaining string has no path components but has a trailing slash, remove the trailing slash
  $url = preg_replace('/^([^\/]+)\/$/', '$1', $url);
  return $url;
}

// Parse HTML into a DOMDocument, reading the text as UTF-8.
//
// DOMDocument::loadHTML() assumes ISO-8859-1 unless the document says
// otherwise, so every non-ASCII character is turned into a numeric entity
// first. Bytes that aren't valid in the detected encoding are dropped. This is
// what mb_convert_encoding($html, 'HTML-ENTITIES', ...) did before PHP
// deprecated it. The mf2 parser is given the document rather than the HTML
// string, because its own conversion (as of mf2/mf2 0.5.1) turns characters
// above U+FFFF, which includes most emoji, into the wrong characters.
function html_to_dom($html) {
  $doc = new DOMDocument();
  libxml_use_internal_errors(true); # suppress parse errors and warnings
  // loadHTML() refuses an empty string, e.g. the body of a 410 Gone response
  if($html !== '' && $html !== null && $html !== false) {
    $previous = mb_substitute_character();
    mb_substitute_character('none');
    $html = mb_convert_encoding($html, 'UTF-8', mb_detect_encoding($html) ?: 'UTF-8');
    mb_substitute_character($previous);
    $html = mb_encode_numericentity($html, [0x80, 0x10FFFF, 0, 0x1FFFFF], 'UTF-8');
    @$doc->loadHTML($html, LIBXML_NOWARNING|LIBXML_NOERROR);
  }
  libxml_clear_errors();
  return $doc;
}

function isPublicAddress($ip) {
  // http://stackoverflow.com/a/30143143

  //Private ranges...
  //http://www.iana.org/assignments/iana-ipv4-special-registry/
  $networks = array('10.0.0.0'        =>  '255.0.0.0',        //LAN.
                    '172.16.0.0'      =>  '255.240.0.0',      //LAN.
                    '192.168.0.0'     =>  '255.255.0.0',      //LAN.
                    '127.0.0.0'       =>  '255.0.0.0',        //Loopback.
                    '169.254.0.0'     =>  '255.255.0.0',      //Link-local.
                    '100.64.0.0'      =>  '255.192.0.0',      //Carrier.
                    '192.0.2.0'       =>  '255.255.255.0',    //Testing.
                    '198.18.0.0'      =>  '255.254.0.0',      //Testing.
                    '198.51.100.0'    =>  '255.255.255.0',    //Testing.
                    '203.0.113.0'     =>  '255.255.255.0',    //Testing.
                    '192.0.0.0'       =>  '255.255.255.0',    //Reserved.
                    '224.0.0.0'       =>  '224.0.0.0',        //Reserved.
                    '0.0.0.0'         =>  '255.0.0.0');       //Reserved.

  $ip = @inet_pton($ip);
  if (strlen($ip) !== 4) { return false; }

  //Is the IP in a private range?
  foreach($networks as $network_address => $network_mask) {
    $network_address   = inet_pton($network_address);
    $network_mask      = inet_pton($network_mask);
    assert(strlen($network_address)    === 4);
    assert(strlen($network_mask)       === 4);
    if (($ip & $network_mask) === $network_address)
      return false;
  }

  return true;
}
