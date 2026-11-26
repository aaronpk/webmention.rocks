Webmention Rocks!
=================

Webmention Rocks! is a validator to help you test your Webmention implementation. Several kinds of tests are available on the site.


## Developing

* Clone the source code
 * `git clone https://github.com/aaronpk/webmention.rocks.git`
* Install dependencies
 * `composer install`
* Copy the config file and fill in your settings
 * `cp config.template.php config.php`
* Make sure the web server can write to the `data` folder
 * `sudo chown www-data: data`

This software uses Redis to cache responses, so make sure you have Redis installed locally, or point it to a remote Redis server in the config file.

Requires PHP 8.4 or later.


## Testing

`tests/run.sh` starts the site with PHP's built-in server next to a fixture server that plays the part of the sites sending webmentions, then requests every page and sends webmentions through every test. It records each response with its headers, the requests the site made, and the data it stored. `tests/compare.sh` compares two recordings, which is how to check a PHP or dependency upgrade:

    tests/run.sh php8.5 /tmp/wmrocks-before
    # upgrade
    tests/run.sh php8.6 /tmp/wmrocks-after
    tests/compare.sh /tmp/wmrocks-before /tmp/wmrocks-after

The run uses `config.test.php`. It empties Redis database 7 and the `data/response` and `data/source` folders of the checkout, and refuses to start if either holds anything it didn't create.


## License

Copyright 2016-2020 by Aaron Parecki

Available under the Apache 2.0 license. See [LICENSE](LICENSE).
