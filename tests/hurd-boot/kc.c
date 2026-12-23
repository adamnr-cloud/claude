#include <hurd.h>
#include <device/device.h>
#include <error.h>
#include <stdio.h>
#include <string.h>
int main (void)
{
  mach_port_t m, d; int n; char b[100];
  error_t e = get_privileged_ports (0, &m); if (e) error (1, e, "ports");
  e = device_open (m, D_WRITE | D_READ, "console", &d); if (e) error (1, e, "open");
  for (int i = 1; i <= 4; i++)
    { sprintf (b, "KERNEL-CONSOLE line %d\r\n", i);
      e = device_write_inband (d, 0, 0, b, strlen (b), &n); if (e) error (1, e, "write"); }
  printf ("wrote 4 lines to the kernel console\n"); return 0;
}
