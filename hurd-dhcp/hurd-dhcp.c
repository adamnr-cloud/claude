/* hurd-dhcp: a small DHCPv4 client for GNU/Hurd.

   The Hurd's TCP/IP server, pfinet, takes its address when it starts, and
   the usual DHCP clients don't support the Hurd.  This one asks for an
   address by exchanging Ethernet frames with the network device directly,
   then starts pfinet with the answer.  It stays running to renew the lease,
   by UDP through pfinet, and starts again if the lease is lost.

   Copyright (C) 2026 the contributors of this repository.
   This program is free software; you can redistribute it and/or modify it
   under the terms of the GNU General Public License as published by the Free
   Software Foundation; either version 2, or (at your option) any later
   version.  */

#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <error.h>
#include <fcntl.h>
#include <getopt.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include <hurd.h>
#include <mach.h>
#include <device/bpf.h>
#include <device/device.h>
#include <device/net_status.h>

#define ETHER_HEADER 14
#define IP_HEADER 20
#define UDP_HEADER 8
#define BOOTP_FIXED 240         /* up to and including the magic cookie */
#define BOOTP_MIN 300
#define MAX_FRAME 1514
#define MAX_DNS 3

enum { DISCOVER = 1, OFFER, REQUEST, DECLINE, ACK, NAK };

struct lease
{
  /* Addresses are in network byte order.  */
  uint32_t address, netmask, router, server;
  uint32_t dns[MAX_DNS];
  int ndns;
  char domain[256];
  uint32_t seconds, renew, rebind;
};

static const char *interface = "/dev/wm0";
static const char *settrans = "/bin/settrans";
static const char *pfinet = "/hurd/pfinet";
static const char *node = "/servers/socket/2";
static const char *resolv_conf = "/etc/resolv.conf";

static device_t device = MACH_PORT_NULL;
static mach_port_t receive_port = MACH_PORT_NULL;
static uint8_t mac[6];

static void
say (const char *format, ...)
{
  va_list args;
  va_start (args, format);
  printf ("hurd-dhcp: ");
  vprintf (format, args);
  putchar ('\n');
  va_end (args);
}

static uint64_t
now_ms (void)
{
  struct timespec t;
  clock_gettime (CLOCK_MONOTONIC, &t);
  return (uint64_t) t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static const char *
ip (uint32_t address)
{
  static char buffers[4][INET_ADDRSTRLEN];
  static int next;
  char *b = buffers[next++ % 4];
  return inet_ntop (AF_INET, &address, b, INET_ADDRSTRLEN);
}

static void
random_bytes (void *buffer, size_t size)
{
  int fd = open ("/dev/urandom", O_RDONLY);
  if (fd < 0 || read (fd, buffer, size) != (ssize_t) size)
    {
      uint64_t t = now_ms () ^ ((uint64_t) getpid () << 32);
      memcpy (buffer, &t, size < sizeof t ? size : sizeof t);
    }
  if (fd >= 0)
    close (fd);
}

/* The device.  */

static struct bpf_insn filter[] = {
  {NETF_IN | NETF_BPF, 0, 0, 0},
  {BPF_LD | BPF_H | BPF_ABS, 0, 0, 12},
  {BPF_JMP | BPF_JEQ | BPF_K, 0, 1, 0x0800},    /* IPv4 only */
  {BPF_RET | BPF_K, 0, 0, 1500},
  {BPF_RET | BPF_K, 0, 0, 0},
};

static error_t
open_device (void)
{
  error_t err;

  if (device == MACH_PORT_NULL)
    {
      int address[2];
      mach_msg_type_number_t count = 2;
      file_t file = file_name_lookup (interface, O_READ | O_WRITE, 0);
      if (file == MACH_PORT_NULL)
        return errno;
      err = device_open (file, D_READ | D_WRITE, "eth", &device);
      mach_port_deallocate (mach_task_self (), file);
      if (err)
        {
          device = MACH_PORT_NULL;
          return err;
        }
      err = device_get_status (device, NET_ADDRESS, address, &count);
      if (err)
        {
          mach_port_deallocate (mach_task_self (), device);
          device = MACH_PORT_NULL;
          return err;
        }
      address[0] = ntohl (address[0]);
      address[1] = ntohl (address[1]);
      memcpy (mac, address, sizeof mac);
    }

  err = mach_port_allocate (mach_task_self (), MACH_PORT_RIGHT_RECEIVE,
                            &receive_port);
  if (err)
    return err;
  err = device_set_filter (device, receive_port, MACH_MSG_TYPE_MAKE_SEND, 0,
                           (filter_array_t) filter,
                           sizeof filter / (sizeof (short)));
  if (err)
    {
      mach_port_mod_refs (mach_task_self (), receive_port,
                          MACH_PORT_RIGHT_RECEIVE, -1);
      receive_port = MACH_PORT_NULL;
    }
  return err;
}

/* Stop listening.  The device itself stays open: pfinet uses it next.  */
static void
stop_listening (void)
{
  if (receive_port != MACH_PORT_NULL)
    mach_port_mod_refs (mach_task_self (), receive_port,
                        MACH_PORT_RIGHT_RECEIVE, -1);
  receive_port = MACH_PORT_NULL;
}

/* Copy the next frame into FRAME and return its length, or 0 at DEADLINE.  */
static size_t
receive_frame (uint8_t frame[MAX_FRAME], uint64_t deadline)
{
  static union
  {
    struct net_rcv_msg net;
    char space[sizeof (struct net_rcv_msg) + 512];
  } msg;

  for (;;)
    {
      uint64_t now = now_ms ();
      if (now >= deadline)
        return 0;
      mach_msg_return_t err
        = mach_msg (&msg.net.msg_hdr, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
                    sizeof msg, receive_port, deadline - now, MACH_PORT_NULL);
      if (err == MACH_RCV_TIMED_OUT)
        return 0;
      if (err || msg.net.msg_hdr.msgh_id != NET_RCV_MSG_ID)
        {
          if (err && err != MACH_RCV_INTERRUPTED && err != MACH_RCV_TOO_LARGE)
            sleep (1);          /* don't spin */
          continue;
        }

      size_t size = msg.net.packet_type.msgt_number;
      if (size < sizeof (struct packet_header)
          || offsetof (struct net_rcv_msg, packet) + size
             > msg.net.msg_hdr.msgh_size)
        continue;
      size -= sizeof (struct packet_header);
      if (size > MAX_FRAME - ETHER_HEADER)
        continue;
      memcpy (frame, msg.net.header, ETHER_HEADER);
      memcpy (frame + ETHER_HEADER,
              msg.net.packet + sizeof (struct packet_header), size);
      return ETHER_HEADER + size;
    }
}

/* DHCP messages.  */

static uint32_t
sum (uint32_t total, const uint8_t *data, size_t size)
{
  for (; size > 1; data += 2, size -= 2)
    total += data[0] << 8 | data[1];
  return size ? total + (data[0] << 8) : total;
}

static uint16_t
finish_sum (uint32_t total)
{
  while (total >> 16)
    total = (total & 0xffff) + (total >> 16);
  return ~total;
}

static void
put16 (uint8_t *p, uint16_t value)
{
  p[0] = value >> 8;
  p[1] = value;
}

static uint8_t *
option (uint8_t *p, uint8_t code, const void *data, uint8_t size)
{
  *p++ = code;
  *p++ = size;
  memcpy (p, data, size);
  return p + size;
}

/* Write a request of TYPE to BUFFER, which has room for 576 bytes.  CIADDR is
   our present address when renewing.  WANTED and SERVER are for choosing an
   offer.  Return the length.  */
static size_t
make_message (uint8_t *buffer, uint8_t type, uint32_t xid, uint32_t ciaddr,
              uint32_t wanted, uint32_t server)
{
  static const uint8_t cookie[] = { 99, 130, 83, 99 };
  static const uint8_t parameters[] = { 1, 3, 6, 15, 51, 54, 58, 59 };
  uint8_t id[7] = { 1 }, max_size[2] = { 1500 >> 8, 1500 & 0xff };
  uint8_t *p;

  memset (buffer, 0, 576);
  buffer[0] = 1;                /* request */
  buffer[1] = 1;                /* Ethernet */
  buffer[2] = 6;
  memcpy (buffer + 4, &xid, 4);
  memcpy (buffer + 12, &ciaddr, 4);
  memcpy (buffer + 28, mac, 6);
  memcpy (buffer + 236, cookie, 4);

  p = option (buffer + BOOTP_FIXED, 53, &type, 1);
  memcpy (id + 1, mac, 6);
  p = option (p, 61, id, 7);
  p = option (p, 57, max_size, 2);
  if (wanted)
    p = option (p, 50, &wanted, 4);
  if (server)
    p = option (p, 54, &server, 4);

  char name[64];
  if (gethostname (name, sizeof name) == 0)
    {
      name[sizeof name - 1] = 0;
      name[strcspn (name, ".")] = 0;
      if (*name)
        p = option (p, 12, name, strlen (name));
    }
  p = option (p, 55, parameters, sizeof parameters);
  *p++ = 255;

  size_t size = p - buffer;
  return size < BOOTP_MIN ? BOOTP_MIN : size;
}

/* Parse the SIZE bytes at DATA, the answer to request XID.  Return its type
   and fill in LEASE, or return 0 if it isn't a usable answer.  */
static int
parse_message (const uint8_t *data, size_t size, uint32_t xid,
               struct lease *lease)
{
  static const uint8_t cookie[] = { 99, 130, 83, 99 };
  int type = 0;

  if (size < BOOTP_FIXED || data[0] != 2 || memcmp (data + 4, &xid, 4)
      || memcmp (data + 28, mac, 6) || memcmp (data + 236, cookie, 4))
    return 0;

  memset (lease, 0, sizeof *lease);
  memcpy (&lease->address, data + 16, 4);
  for (size_t i = BOOTP_FIXED; i < size && data[i] != 255;)
    {
      if (data[i] == 0)
        {
          i++;
          continue;
        }
      if (i + 2 > size || i + 2 + data[i + 1] > size)
        break;
      uint8_t code = data[i], length = data[i + 1];
      const uint8_t *value = data + i + 2;
      uint32_t word = 0;
      if (length >= 4)
        memcpy (&word, value, 4);
      i += 2 + length;

      if (code == 53 && length == 1)
        type = value[0];
      else if (code == 15)
        {
          /* This ends up in resolv.conf, so take only a plain name.  */
          size_t n = length;
          while (n && value[n - 1] == 0)
            n--;
          bool plain = n > 0;
          for (size_t j = 0; j < n; j++)
            if (!((value[j] >= 'a' && value[j] <= 'z')
                  || (value[j] >= 'A' && value[j] <= 'Z')
                  || (value[j] >= '0' && value[j] <= '9')
                  || value[j] == '-' || value[j] == '.'))
              plain = false;
          if (plain)
            {
              memcpy (lease->domain, value, n);
              lease->domain[n] = 0;
            }
        }
      else if (length < 4)
        continue;
      else if (code == 1)
        lease->netmask = word;
      else if (code == 3)
        lease->router = word;
      else if (code == 6)
        for (size_t j = 0; j + 4 <= length && lease->ndns < MAX_DNS; j += 4)
          memcpy (&lease->dns[lease->ndns++], value + j, 4);
      else if (code == 51)
        lease->seconds = ntohl (word);
      else if (code == 54)
        lease->server = word;
      else if (code == 58)
        lease->renew = ntohl (word);
      else if (code == 59)
        lease->rebind = ntohl (word);
    }

  if (type == NAK)
    return type;
  if (type != OFFER && type != ACK)
    return 0;
  uint8_t first = ntohl (lease->address) >> 24;
  if (first == 0 || first == 127 || first >= 224)
    return 0;
  if (!lease->netmask)
    lease->netmask = htonl (0xffffff00);
  if (!lease->seconds)
    lease->seconds = 3600;
  if (lease->seconds < 60)
    lease->seconds = 60;
  /* Ignore timers that make no sense or would have us ask all the time.  */
  if (lease->rebind < 45 || lease->rebind >= lease->seconds)
    lease->rebind = lease->seconds / 8 * 7;
  if (lease->renew < 25 || lease->renew >= lease->rebind)
    lease->renew = lease->rebind / 7 * 4;
  return type;
}

/* Broadcast a DHCP message in a raw Ethernet frame.  */
static error_t
broadcast (const uint8_t *message, size_t size)
{
  uint8_t frame[MAX_FRAME] = { 0 };
  uint8_t *header = frame + ETHER_HEADER, *udp = header + IP_HEADER;
  size_t length = ETHER_HEADER + IP_HEADER + UDP_HEADER + size;
  int written = 0;

  memset (frame, 0xff, 6);
  memcpy (frame + 6, mac, 6);
  put16 (frame + 12, 0x0800);

  header[0] = 0x45;
  put16 (header + 2, IP_HEADER + UDP_HEADER + size);
  header[8] = 64;
  header[9] = IPPROTO_UDP;
  memset (header + 16, 0xff, 4);
  put16 (header + 10, finish_sum (sum (0, header, IP_HEADER)));

  put16 (udp, 68);
  put16 (udp + 2, 67);
  put16 (udp + 4, UDP_HEADER + size);
  memcpy (udp + UDP_HEADER, message, size);
  uint16_t check = finish_sum (sum (sum (IPPROTO_UDP + UDP_HEADER + size,
                                         header + 12, 8),
                                    udp, UDP_HEADER + size));
  put16 (udp + 6, check ? check : 0xffff);

  return device_write (device, D_NOWAIT, 0, (io_buf_ptr_t) frame, length,
                       &written);
}

/* Return the DHCP message inside FRAME and set *SIZE, or return NULL.  */
static const uint8_t *
unwrap (const uint8_t *frame, size_t length, size_t *size)
{
  if (length < ETHER_HEADER + IP_HEADER + UDP_HEADER
      || frame[12] != 0x08 || frame[13] != 0x00)
    return NULL;
  const uint8_t *header = frame + ETHER_HEADER;
  size_t header_size = (header[0] & 15) * 4;
  size_t total = header[2] << 8 | header[3];
  if (header[0] >> 4 != 4 || header_size < IP_HEADER
      || header[9] != IPPROTO_UDP
      || total > length - ETHER_HEADER || total < header_size + UDP_HEADER
      || ((header[6] << 8 | header[7]) & 0x3fff)        /* a fragment */
      || finish_sum (sum (0, header, header_size)))
    return NULL;
  const uint8_t *udp = header + header_size;
  size_t udp_size = udp[4] << 8 | udp[5];
  if (udp[0] != 0 || udp[1] != 67 || udp[2] != 0 || udp[3] != 68
      || udp_size < UDP_HEADER || udp_size > total - header_size)
    return NULL;
  *size = udp_size - UDP_HEADER;
  return udp + UDP_HEADER;
}

/* Send MESSAGE and wait until DEADLINE for an answer of type A or B.  */
static int
exchange (const uint8_t *message, size_t size, uint32_t xid, int a, int b,
          struct lease *lease, uint64_t deadline)
{
  uint8_t frame[MAX_FRAME];
  size_t length;
  error_t err = broadcast (message, size);

  if (err)
    say ("can't send: %s", strerror (err));
  while ((length = receive_frame (frame, deadline)))
    {
      size_t answer_size;
      const uint8_t *answer = unwrap (frame, length, &answer_size);
      int type = answer ? parse_message (answer, answer_size, xid, lease) : 0;
      if (type && (type == a || type == b))
        return type;
    }
  return 0;
}

/* Get a lease with raw frames, trying for as long as it takes: the cable may
   be plugged in later.  */
static void
acquire (struct lease *lease)
{
  uint8_t message[576];
  int wait = 4;
  bool quiet = false;

  for (;;)
    {
      uint32_t xid;
      struct lease offer;
      random_bytes (&xid, sizeof xid);

      size_t size = make_message (message, DISCOVER, xid, 0, 0, 0);
      if (exchange (message, size, xid, OFFER, OFFER, &offer,
                    now_ms () + wait * 1000)
          && offer.server)
        {
          for (int i = 0; i < 3; i++)
            {
              size = make_message (message, REQUEST, xid, 0, offer.address,
                                   offer.server);
              int type = exchange (message, size, xid, ACK, NAK, lease,
                                   now_ms () + 4000);
              if (type == ACK)
                {
                  if (!lease->server)
                    lease->server = offer.server;
                  return;
                }
              if (type == NAK)
                break;
            }
          say ("%s offered %s but didn't confirm it", ip (offer.server),
               ip (offer.address));
          sleep (2);            /* don't flood a server that keeps refusing */
        }
      else if (!quiet)
        {
          say ("no answer yet; still trying (is the cable plugged in?)");
          quiet = true;
        }
      if (wait < 32)
        wait *= 2;
    }
}

/* Ask for LEASE again, through pfinet.  Return ACK, NAK or 0.  */
static int
renew (struct lease *lease, bool any_server)
{
  uint8_t message[576], answer[1500];
  uint32_t xid;
  int on = 1, type = 0;
  struct sockaddr_in local = { .sin_family = AF_INET, .sin_port = htons (68) };
  struct sockaddr_in server = { .sin_family = AF_INET, .sin_port = htons (67) };
  int fd = socket (AF_INET, SOCK_DGRAM, 0);

  if (fd < 0)
    return 0;
  random_bytes (&xid, sizeof xid);
  server.sin_addr.s_addr = any_server ? INADDR_BROADCAST : lease->server;
  size_t size = make_message (message, REQUEST, xid, lease->address, 0, 0);
  setsockopt (fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
  setsockopt (fd, SOL_SOCKET, SO_BROADCAST, &on, sizeof on);

  if (bind (fd, (struct sockaddr *) &local, sizeof local) == 0
      && sendto (fd, message, size, 0, (struct sockaddr *) &server,
                 sizeof server) == (ssize_t) size)
    {
      uint64_t deadline = now_ms () + 5000, now;
      while (!type && (now = now_ms ()) < deadline)
        {
          struct pollfd p = { .fd = fd, .events = POLLIN };
          struct lease new;
          if (poll (&p, 1, deadline - now) <= 0)
            continue;
          ssize_t n = recv (fd, answer, sizeof answer, 0);
          if (n <= 0)
            break;
          type = parse_message (answer, n, xid, &new);
          if (type == ACK)
            {
              if (!new.server)
                new.server = lease->server;
              *lease = new;
            }
          else if (type != NAK)
            type = 0;
        }
    }
  else
    say ("can't ask for a renewal: %s", strerror (errno));
  close (fd);
  return type;
}

/* Setting things up.  */

static int
run (char *const argv[])
{
  int status;
  pid_t pid = fork ();
  if (pid == 0)
    {
      execv (argv[0], argv);
      _exit (127);
    }
  if (pid < 0 || waitpid (pid, &status, 0) != pid)
    return -1;
  return WIFEXITED (status) ? WEXITSTATUS (status) : -1;
}

static void
write_resolv_conf (const struct lease *lease)
{
  char temporary[4096];
  FILE *f;

  if (!lease->ndns)
    return;
  snprintf (temporary, sizeof temporary, "%s.new", resolv_conf);
  unlink (temporary);
  int fd = open (temporary, O_WRONLY | O_CREAT | O_EXCL, 0644);
  if (fd < 0 || !(f = fdopen (fd, "w")))
    {
      say ("can't write %s: %s", temporary, strerror (errno));
      if (fd >= 0)
        close (fd);
      return;
    }
  fprintf (f, "# Written by hurd-dhcp.\n");
  if (*lease->domain)
    fprintf (f, "search %s\n", lease->domain);
  for (int i = 0; i < lease->ndns; i++)
    fprintf (f, "nameserver %s\n", ip (lease->dns[i]));
  bool failed = ferror (f);
  if (fclose (f) || failed || rename (temporary, resolv_conf))
    say ("can't write %s: %s", resolv_conf, strerror (errno));
}

static bool
start_pfinet (const struct lease *lease)
{
  char address[32], netmask[32], gateway[32];
  char *argv[16];
  int n = 0;

  snprintf (address, sizeof address, "--address=%s", ip (lease->address));
  snprintf (netmask, sizeof netmask, "--netmask=%s", ip (lease->netmask));
  snprintf (gateway, sizeof gateway, "--gateway=%s", ip (lease->router));
  argv[n++] = (char *) settrans;
  argv[n++] = "--create";
  argv[n++] = "--active";
  argv[n++] = "--goaway";
  argv[n++] = "--force";
  argv[n++] = (char *) node;
  argv[n++] = (char *) pfinet;
  argv[n++] = "--interface";
  argv[n++] = (char *) interface;
  argv[n++] = address;
  argv[n++] = netmask;
  if (lease->router)
    argv[n++] = gateway;
  argv[n] = NULL;
  return run (argv) == 0;
}

static void
stop_pfinet (void)
{
  char *argv[] = { (char *) settrans, "--active", "--goaway", "--force",
                   (char *) node, NULL };
  run (argv);
}

/* Keep LEASE for as long as the server lets us.  */
static void
keep (struct lease *lease)
{
  for (;;)
    {
      uint64_t start = now_ms ();
      uint64_t end = start + (uint64_t) lease->seconds * 1000;
      uint64_t rebind = start + (uint64_t) lease->rebind * 1000;
      uint64_t next = start + (uint64_t) lease->renew * 1000;
      struct lease old = *lease;
      int type = 0;

      while (!type)
        {
          uint64_t now = now_ms ();
          if (now >= end)
            {
              say ("the lease on %s ran out", ip (old.address));
              return;
            }
          if (now < next)
            {
              uint64_t left = (next < end ? next : end) - now;
              sleep (left / 1000 + 1);
              continue;
            }
          type = renew (lease, now >= rebind);
          /* Next try: after half of what is left, but at least a minute.  */
          now = now_ms ();
          uint64_t left = now < end ? (end - now) / 2 : 0;
          next = now + (left > 60000 ? left : 60000);
        }

      if (type == NAK)
        {
          say ("the server withdrew %s", ip (old.address));
          return;
        }
      say ("renewed %s for %u seconds", ip (lease->address), lease->seconds);
      if (lease->address != old.address || lease->netmask != old.netmask
          || lease->router != old.router)
        start_pfinet (lease);
      write_resolv_conf (lease);
    }
}

int
main (int argc, char **argv)
{
  static const struct option options[] = {
    {"interface", required_argument, NULL, 'i'},
    {"settrans", required_argument, NULL, 's'},
    {"pfinet", required_argument, NULL, 'p'},
    {"node", required_argument, NULL, 'n'},
    {"resolv-conf", required_argument, NULL, 'r'},
    {NULL, 0, NULL, 0}
  };
  int c;

  while ((c = getopt_long (argc, argv, "i:s:p:n:r:", options, NULL)) != -1)
    switch (c)
      {
      case 'i': interface = optarg; break;
      case 's': settrans = optarg; break;
      case 'p': pfinet = optarg; break;
      case 'n': node = optarg; break;
      case 'r': resolv_conf = optarg; break;
      default:
        fprintf (stderr, "Usage: %s [--interface=DEVICE] [--settrans=FILE]"
                 " [--pfinet=FILE] [--node=FILE] [--resolv-conf=FILE]\n",
                 argv[0]);
        return 2;
      }
  setvbuf (stdout, NULL, _IOLBF, 0);

  for (;;)
    {
      struct lease lease;
      error_t err = open_device ();
      if (err)
        error (1, err, "%s", interface);
      say ("asking for an address on %s (%02x:%02x:%02x:%02x:%02x:%02x)",
           interface, mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
      acquire (&lease);
      stop_listening ();
      say ("got %s, netmask %s, router %s, from %s for %u seconds",
           ip (lease.address), ip (lease.netmask), ip (lease.router),
           ip (lease.server), lease.seconds);
      write_resolv_conf (&lease);
      if (start_pfinet (&lease))
        keep (&lease);
      else
        {
          say ("%s didn't start; trying again in a minute", pfinet);
          sleep (60);
        }
      stop_pfinet ();
    }
}
