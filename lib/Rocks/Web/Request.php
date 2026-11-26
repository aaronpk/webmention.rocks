<?php
namespace Rocks\Web;

// The parts of a PSR-7 server request that this site uses, built from the PHP
// globals the same way Zend\Diactoros\ServerRequestFactory::fromGlobals() did.
class Request {

  private $method;
  private $uri;
  private $headers;
  private $query;
  private $parsedBody;

  // $headers is keyed by lowercase header name
  public function __construct($method, $path, array $headers=[], array $query=[], array $parsedBody=[]) {
    $this->method = $method;
    $this->uri = new Uri($path);
    $this->headers = $headers;
    $this->query = $query;
    $this->parsedBody = $parsedBody;
  }

  public static function fromGlobals() {
    // The path is left percent-encoded, as it appears in the request line
    $path = explode('?', $_SERVER['REQUEST_URI'] ?? '/', 2)[0];
    if(preg_match('#^https?://[^/]+(/.*)?$#i', $path, $match))
      $path = $match[1] ?? '/';

    $headers = [];
    foreach($_SERVER as $key => $value) {
      if($value && strpos($key, 'HTTP_') === 0)
        $headers[strtr(strtolower(substr($key, 5)), '_', '-')] = $value;
      elseif($value && strpos($key, 'CONTENT_') === 0)
        $headers['content-'.strtolower(substr($key, 8))] = $value;
    }

    return new self($_SERVER['REQUEST_METHOD'] ?? 'GET', $path, $headers, $_GET, $_POST);
  }

  public function getMethod() {
    return $this->method;
  }

  public function getUri() {
    return $this->uri;
  }

  // The header's value, or an empty string if the request didn't have it
  public function getHeaderLine($name) {
    return $this->headers[strtolower($name)] ?? '';
  }

  public function getQueryParams() {
    return $this->query;
  }

  public function getParsedBody() {
    return $this->parsedBody;
  }

}
