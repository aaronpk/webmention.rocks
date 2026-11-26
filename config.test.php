<?php
// Configuration for the characterization harness in tests/run.sh
class Config {
  public static $base = 'http://127.0.0.1:18181/';
  // A redis database of its own. tests/run.sh empties it before every run.
  public static $redis = 'tcp://127.0.0.1:6379?database=7';
  public static $hostnames = ['127.0.0.1'];
  public static $indieLoginServer = 'http://localhost:18180/indielogin/';
  // The fixture server that serves the source pages is on localhost
  public static $allowLocalhostSource = true;
  public static $secret = 'test-secret';
  public static $oneTimeEndpoints = true;
}
