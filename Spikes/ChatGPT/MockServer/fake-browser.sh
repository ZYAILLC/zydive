#!/bin/sh
# Stand-in for the system browser in mock mode: GET the authorize URL and
# follow its redirect to the app's loopback callback. Never used for real logins.
exec /usr/bin/curl -s -L --max-redirs 2 --max-time 20 -o /dev/null "$1"
