<?php
// Writes a logged-in session file so the harness can request pages that need
// a login without going through IndieLogin.
//   php tests/seed-session.php <session-save-path> <session-id> <me-url>
list(, $path, $id, $me) = $argv;
if(!is_dir($path) || !preg_match('/^[a-z0-9]+$/', $id)) {
  fwrite(STDERR, "usage: seed-session.php <session-save-path> <session-id> <me-url>\n");
  exit(1);
}
file_put_contents($path.'/sess_'.$id, 'me|'.serialize($me));
