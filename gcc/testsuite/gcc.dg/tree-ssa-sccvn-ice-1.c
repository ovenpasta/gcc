/* { dg-do run } */
/* { dg-options "-O2" } */

int g;
union U { _Bool b; struct { signed s : 1; } f; };

int
f (int v)
{
  union U u[3] = { 0 };
  int e = v == 0;
  for (int i = 0; i < 3; i++)
    {
      if (v == 0)
	g += i;
      u[i].f.s = e ? 0 : -1;
    }
  return u[1].b ? 5 : g;
}

int
main (void)
{
  if (f (0) != 3)
    __builtin_abort ();
  if (f (1) != 5)
    __builtin_abort ();
  return 0;
}
