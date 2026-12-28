#!/usr/bin/env perl

# "ratelimit_pass" and "proxy_pass" in one location each drive their own
# upstream: the limiter's Redis round-trip in PREACCESS, then the proxied
# request in the content phase. Both must work on the same request.
#
# The rate headers and the 429 prove the limiter actually ran: a location
# answering with "return" would succeed without ever reaching PREACCESS.

use Test::Nginx::Socket 'no_plan';

repeat_each(1);

$ENV{TEST_NGINX_REDIS_PORT} ||= 6379;

our $HttpConfig = qq{
    upstream redis {
       server 127.0.0.1:$ENV{TEST_NGINX_REDIS_PORT};
       keepalive 1024;
    }

    upstream backend {
       server 127.0.0.1:1985;
    }

    server {
        listen 127.0.0.1:1985;

        location / {
            return 200 "backend\n";
        }
    }

    ratelimit_zone proxied key=\$remote_addr requests=2 period=1m;

    error_log logs/error.log debug;
};

no_long_string();

run_tests();

__DATA__

=== TEST 1: the limiter and proxy_pass both run in the same location
--- http_config eval: $::HttpConfig
--- config
    location /t {
        ratelimit zone=proxied;
        ratelimit_prefix pp;
        ratelimit_pass redis;
        ratelimit_headers on;

        proxy_pass http://backend;
    }
--- request eval
["GET /t", "GET /t", "GET /t"]
--- error_code eval
[200, 200, 429]
--- response_headers eval
["X-RateLimit-Remaining: 1", "X-RateLimit-Remaining: 0", "X-RateLimit-Remaining: 0"]
--- response_body_like eval
['^backend$', '^backend$', '429 Too Many Requests']
