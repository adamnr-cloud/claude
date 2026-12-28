#!/bin/sh
# Check hurd-dhcp's packet parser on GNU/Linux, with stand-ins for the Hurd's
# headers: known answers first, then damaged packets under AddressSanitizer.
set -e
src=$(cd "$(dirname "$0")/../hurd-dhcp" && pwd)
dir=$(mktemp -d)
trap 'rm -r "$dir"' EXIT
mkdir "$dir/device"
cat > "$dir/mach.h" <<'X'
#include <stdint.h>
typedef unsigned mach_port_t, device_t, file_t, mach_msg_type_number_t;
typedef int mach_msg_return_t;
typedef struct { unsigned msgh_size; int msgh_id; } mach_msg_header_t;
typedef struct { unsigned msgt_number; } mach_msg_type_t;
#define MACH_PORT_NULL 0
enum { MACH_PORT_RIGHT_RECEIVE, MACH_MSG_TYPE_MAKE_SEND, MACH_RCV_MSG,
       MACH_RCV_TIMEOUT, MACH_RCV_TIMED_OUT = 9, MACH_RCV_INTERRUPTED,
       MACH_RCV_TOO_LARGE };
int mach_task_self (void), mach_port_allocate (), mach_port_mod_refs (),
  mach_port_deallocate (), mach_msg ();
X
echo '#define file_name_lookup(a, b, c) 0' > "$dir/hurd.h"
cat > "$dir/device/bpf.h" <<'X'
struct bpf_insn { unsigned short code; unsigned char jt, jf; int k; };
enum { NETF_IN, NETF_BPF, BPF_LD, BPF_H, BPF_ABS, BPF_JMP, BPF_JEQ, BPF_K,
       BPF_RET };
X
cat > "$dir/device/device.h" <<'X'
typedef short *filter_array_t; typedef char *io_buf_ptr_t;
enum { D_READ, D_WRITE, D_NOWAIT };
int device_open (), device_get_status (), device_set_filter (),
  device_write ();
X
cat > "$dir/device/net_status.h" <<'X'
struct packet_header { unsigned short length, type; };
struct net_rcv_msg { mach_msg_header_t msg_hdr; char header[64];
  mach_msg_type_t packet_type; char packet[4096]; };
enum { NET_ADDRESS, NET_RCV_MSG_ID };
X
cat > "$dir/test.c" <<'X'
#define main client_main
#include "hurd-dhcp.c"
#undef main
#include <assert.h>
static int fail (void) { abort (); }
int mach_task_self (void) { return 0; }
int mach_port_allocate () { return fail (); }
int mach_port_mod_refs () { return fail (); }
int mach_port_deallocate () { return fail (); }
int mach_msg () { return fail (); }
int device_open () { return fail (); }
int device_get_status () { return fail (); }
int device_set_filter () { return fail (); }
static uint8_t sent[MAX_FRAME]; static size_t sent_size;
int device_write (device_t d, int m, int r, io_buf_ptr_t p, unsigned n, int *w)
{ (void) d; (void) m; (void) r; memcpy (sent, p, n); sent_size = *w = n;
  return 0; }

static size_t offer (uint8_t *m, uint32_t xid, const char *domain)
{
  static const uint8_t cookie[] = { 99, 130, 83, 99 };
  uint8_t type = OFFER, *p = m + BOOTP_FIXED;
  uint32_t a;
  memset (m, 0, 576);
  m[0] = 2; memcpy (m + 4, &xid, 4); memcpy (m + 28, mac, 6);
  memcpy (m + 236, cookie, 4);
  a = inet_addr ("192.168.1.50"); memcpy (m + 16, &a, 4);
  p = option (p, 53, &type, 1);
  a = inet_addr ("255.255.255.0"); p = option (p, 1, &a, 4);
  a = inet_addr ("192.168.1.1"); p = option (p, 3, &a, 4);
  p = option (p, 54, &a, 4);
  uint32_t d[5] = { a, a, a, a, a }; p = option (p, 6, d, 20);
  a = htonl (7200); p = option (p, 51, &a, 4);
  p = option (p, 15, domain, strlen (domain));
  *p++ = 255;
  return p - m;
}

int main (void)
{
  uint8_t m[576]; struct lease l; size_t n, size;
  memcpy (mac, "\2\0\0\1\2\3", 6);

  n = offer (m, 7, "home.lan");
  assert (parse_message (m, n, 7, &l) == OFFER);
  assert (l.address == inet_addr ("192.168.1.50"));
  assert (l.router == inet_addr ("192.168.1.1") && l.server == l.router);
  assert (l.ndns == MAX_DNS && l.seconds == 7200 && l.renew == 3600);
  assert (l.rebind == 6300 && !strcmp (l.domain, "home.lan"));
  assert (parse_message (m, n, 8, &l) == 0);            /* not ours */
  n = offer (m, 7, "a\nnameserver 6.6.6.6");            /* no injection */
  assert (parse_message (m, n, 7, &l) == OFFER && !*l.domain);

  /* What we send must be a valid IP and UDP packet.  */
  n = make_message (m, DISCOVER, 7, 0, 0, 0);
  assert (n >= BOOTP_MIN && broadcast (m, n) == 0);
  assert (finish_sum (sum (0, sent + 14, 20)) == 0);
  assert (finish_sum (sum (sum (17 + 8 + n, sent + 26, 8), sent + 34, 8 + n))
          == 0);
  assert (sent_size == 42 + n && !memcmp (sent + 42, m, n));
  sent[35] = 67; sent[37] = 68;                         /* as a reply */
  assert (unwrap (sent, sent_size, &size) == sent + 42 && size == n);

  srand (1);
  long good = 0;
  for (long i = 0; i < 2000000; i++)
    {
      uint8_t f[600] = { 0 };
      n = offer (m, 7, "home.lan");
      for (int k = rand () % 6; k > 0; k--)
        m[(rand () % 3) ? BOOTP_FIXED + rand () % 60 : rand () % n] = rand ();
      size = rand () % 4 ? n : rand () % (n + 1);
      uint8_t *exact = malloc (size ? size : 1);        /* ASan guards it */
      memcpy (exact, m, size);
      good += parse_message (exact, size, 7, &l) != 0;
      if (parse_message (exact, size, 7, &l) == OFFER)
        assert (l.ndns <= MAX_DNS && l.renew >= 25 && l.renew < l.rebind
                && l.rebind < l.seconds);
      free (exact);

      f[12] = 8; f[14] = 0x45; f[23] = 17; f[35] = 67; f[37] = 68;
      put16 (f + 16, rand () % 640); put16 (f + 38, rand () % 640);
      if (rand () % 2) f[14] = rand ();
      size = rand () % sizeof f;
      size_t h = (f[14] & 15) * 4;
      put16 (f + 24, 0);
      put16 (f + 24, finish_sum (sum (0, f + 14, h)));
      exact = malloc (size ? size : 1);
      memcpy (exact, f, size);
      size_t got = 0;
      const uint8_t *q = unwrap (exact, size, &got);
      if (q) assert (q >= exact && q + got <= exact + size);
      free (exact);
    }
  printf ("PASS (%ld of 2000000 damaged offers still parsed)\n", good);
}
X
${CC:-gcc} -g -O1 -fsanitize=address,undefined -fno-sanitize-recover=all \
  -Wno-implicit-function-declaration -I"$dir" -I"$src" "$dir/test.c" \
  -o "$dir/test"
"$dir/test"
