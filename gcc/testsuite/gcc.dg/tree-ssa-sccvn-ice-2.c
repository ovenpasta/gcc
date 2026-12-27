/* The value inserted over a predicated expression must survive the
   unwinding of the predicated entry.  */
/* { dg-do compile } */
/* { dg-options "-O2" } */

int g;
union U { _Bool b; struct { signed s : 1; } f; };
int
f (int v, int n)
{
  int r = 0;
  union U u = { 0 };
  for (int k = 0; k < n; k++)
    {
      if (v == 0) g += 5;
      r += u.b ? 5 : g;
      u.f.s = v == 0 ? 0 : -1;
      if (v == 0) g += 5;
      for (int j = 0; j < n; j++)
	{
	  u.f.s = v == 0 ? 0 : -1;
	  if (v == 0) g += 4;
	  r += u.b;
	}
      r = r * 3 + u.b;
    }
  return r;
}
