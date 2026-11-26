<?php
namespace Rocks\Web;

// An immutable response with the PSR-7 methods this site uses, and an emit()
// that sends it the same way Zend\Diactoros\Response\SapiEmitter did. The
// discovery tests depend on the details: header names keep the case they were
// set with apart from the first letter of each word ("LinK" stays "LinK"),
// and a header with several values is sent as several header lines.
class Response {

  private static $phrases = [
    200 => 'OK', 201 => 'Created', 202 => 'Accepted', 204 => 'No Content',
    301 => 'Moved Permanently', 302 => 'Found', 303 => 'See Other', 304 => 'Not Modified',
    307 => 'Temporary Redirect', 308 => 'Permanent Redirect',
    400 => 'Bad Request', 401 => 'Unauthorized', 403 => 'Forbidden', 404 => 'Not Found',
    405 => 'Method Not Allowed', 410 => 'Gone', 429 => 'Too Many Requests',
    500 => 'Internal Server Error', 502 => 'Bad Gateway', 503 => 'Service Unavailable',
  ];

  private $status = 200;
  private $reasonPhrase = 'OK';
  private $headers = [];
  private $body;

  public function __construct() {
    $this->body = new Body();
  }

  public function getBody() {
    return $this->body;
  }

  public function withBody(Body $body) {
    $new = clone $this;
    $new->body = $body;
    return $new;
  }

  public function getStatusCode() {
    return $this->status;
  }

  public function getHeaders() {
    return $this->headers;
  }

  // Replaces any header with the same name, whatever its case. The header
  // moves to the end of the list.
  public function withHeader($name, $value) {
    $new = clone $this;
    $existing = $new->existingName($name);
    if($existing !== null)
      unset($new->headers[$existing]);
    $new->headers[$name] = is_array($value) ? array_values($value) : [$value];
    return $new;
  }

  // Adds another value to a header, under the name it was first set with
  public function withAddedHeader($name, $value) {
    $existing = $this->existingName($name);
    if($existing === null)
      return $this->withHeader($name, $value);
    $new = clone $this;
    $new->headers[$existing] = array_merge($this->headers[$existing], is_array($value) ? array_values($value) : [$value]);
    return $new;
  }

  public function withStatus($code, $reasonPhrase='') {
    $new = clone $this;
    $new->status = (int)$code;
    $new->reasonPhrase = $reasonPhrase ?: (self::$phrases[$new->status] ?? '');
    return $new;
  }

  public function emit() {
    foreach($this->headers as $name => $values) {
      $name = str_replace(' ', '-', ucwords(str_replace('-', ' ', $name)));
      $replace = $name !== 'Set-Cookie';
      foreach($values as $value) {
        header($name.': '.$value, $replace, $this->status);
        $replace = false;
      }
    }
    header('HTTP/1.1 '.$this->status.($this->reasonPhrase ? ' '.$this->reasonPhrase : ''), true, $this->status);
    echo $this->body;
  }

  private function existingName($name) {
    foreach(array_keys($this->headers) as $existing) {
      if(strtolower($existing) == strtolower($name))
        return $existing;
    }
    return null;
  }

}
