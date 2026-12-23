#!/bin/sh
# Runs on /dev/tty1 (the Hurd console) as init.
e=$(printf '\033')
echo "HURD-CONSOLE-UP $(uname -srm)"
echo "${e}[31mred ${e}[32mgreen ${e}[34mblue ${e}[1;33mbold yellow${e}[0m plain"
printf 'wide: \344\275\240\345\245\275|end\n'
fsysopts /dev/vcs # HEAD
printf '\356\274\200\356\274\201\356\274\202\356\274\203\356\274\204\356\274\205\n'
printf '\356\274\206\356\274\207\356\274\210\356\274\211\356\274\212\356\274\213\n'
printf '\356\274\214\356\274\215\356\274\216\356\274\217\356\274\220\356\274\221\n'
echo "HURD-CONSOLE-UP" > /dev/console 2>/dev/null
[ -x /extra.sh ] && /extra.sh
echo "TEST-DONE"
while true; do sleep 60; done
